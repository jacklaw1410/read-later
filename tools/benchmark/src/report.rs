use std::collections::{BTreeMap, BTreeSet};

use crate::gate::Classification;
use crate::model::{
    DEFAULT_MAX_PERCENT_REGRESSION, DEFAULT_MAX_PERCENT_RELATIVE_STANDARD_DEVIATION,
    DEFAULT_MAX_REGRESSION_SECONDS, Record, Row, Samples, Threshold,
};

const TOTAL_ARMS: [&str; 5] = ["extract", "plan", "sha256", "save", "seed"];

pub fn markdown_with(
    current: &Record,
    baseline: Option<&Record>,
    classification: Option<&Classification>,
    retry_classification: Option<&Classification>,
    outcome: &str,
) -> String {
    let threshold = current.threshold.clone().unwrap_or(Threshold {
        max_percent_regression: DEFAULT_MAX_PERCENT_REGRESSION,
        max_regression_seconds: DEFAULT_MAX_REGRESSION_SECONDS,
        max_percent_relative_standard_deviation: DEFAULT_MAX_PERCENT_RELATIVE_STANDARD_DEVIATION,
    });
    let current_rows = with_derived_totals(current);
    let baseline_rows = baseline
        .map(with_derived_totals)
        .unwrap_or_default()
        .into_iter()
        .map(|row| (row.test.clone(), row))
        .collect::<BTreeMap<_, _>>();

    let mut text = String::from("## Native benchmark gate\n\n");
    text.push_str(&baseline_provenance(baseline));
    if let Some(classification) = classification {
        text.push_str(&classification_line("Classification", classification));
    }
    if let Some(retry) = retry_classification {
        text.push_str(&classification_line("Retry classification", retry));
    }
    text.push_str(
        "| Scope | Kind | Mean | Std dev | p95 | n | Baseline | Delta | Limit |\n\
         | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |\n",
    );
    for row in current_rows {
        let baseline_row = baseline_rows.get(&row.test);
        let baseline_mean = baseline_row.map(|row| row.samples.mean);
        let limit = baseline_mean.map(|mean| threshold.limit(mean));
        let delta = match baseline_mean {
            Some(mean) if mean > 0.0 => Some((row.samples.mean - mean) / mean * 100.0),
            _ => None,
        };
        let kind = if row.test.starts_with("derived/") {
            "derived"
        } else if row.gated {
            "gated"
        } else {
            "reference"
        };
        text.push_str(&format!(
            "| {} | {} | {:.3} ms | {:.3} ms | {} | {} | {} | {} | {} |\n",
            scope(&row),
            kind,
            row.samples.mean * 1000.0,
            row.samples.standard_deviation * 1000.0,
            row.samples
                .p95()
                .map(|value| format!("{:.3} ms", value * 1000.0))
                .unwrap_or_else(|| "—".to_string()),
            row.samples.count,
            baseline_mean
                .map(|mean| format!("{:.3} ms", mean * 1000.0))
                .unwrap_or_else(|| "—".to_string()),
            delta
                .map(|delta| format!("{delta:+.1}%"))
                .unwrap_or_else(|| "—".to_string()),
            limit
                .map(|limit| format!("{:.3} ms", limit * 1000.0))
                .unwrap_or_else(|| "—".to_string()),
        ));
    }

    text.push_str(&format!(
        "\nSuite: `{}`  \nConfiguration: `{}`  \nRunner: `{}` / `{}` / `{}`  \nDestination: `{}` (`{}`)  \nNative gate: **{}**\n",
        current.suite,
        current.configuration,
        current.runner.image,
        current.runner.xcode,
        current.runner.architecture,
        current.destination.target_device.model_code,
        current.destination.target_architecture,
        outcome.to_uppercase(),
    ));
    text
}

fn scope(row: &Row) -> String {
    if is_journey(row) {
        format!("journey {} / {}", row.arm, row.fixture)
    } else {
        format!("{} / {}", row.arm, row.fixture)
    }
}

fn baseline_provenance(baseline: Option<&Record>) -> String {
    match baseline {
        Some(record) => match record.baseline_records {
            Some(1) => "Baseline: single main record.  \n".to_string(),
            Some(count) => format!("Baseline: median of {count} main record(s).  \n"),
            None => "Baseline: single main record.  \n".to_string(),
        },
        None => String::new(),
    }
}

fn classification_line(label: &str, classification: &Classification) -> String {
    let case = match classification.kind {
        crate::gate::Kind::Pass => "PASS",
        crate::gate::Kind::Variance => "VARIANCE - retry allowed",
        crate::gate::Kind::Regression => "CONSISTENT REGRESSION - no retry",
        crate::gate::Kind::Inconclusive => "INCONCLUSIVE",
    };
    let mut text = format!("{label}: **{case}**. {}.  \n", classification.summary);
    for finding in &classification.findings {
        text.push_str(&format!("- {}: {}\n", finding.test, finding.detail));
    }
    text
}

/// A pre-journey record carries no measured total, so the report derives one
/// from the stage arm rows: component means summed, variances combined, so a
/// change in any component moves the total. A journey record carries the
/// clock-measured `total` rows themselves (#153/#173); deriving a second
/// total beside them would double-count, so those fixtures are left alone.
/// Journey segment rows share arm and fixture names with the stage arm rows,
/// so components are the non-journey rows only.
fn with_derived_totals(record: &Record) -> Vec<Row> {
    let mut rows = record.rows.clone();
    let fixtures: BTreeSet<String> = record
        .rows
        .iter()
        .filter(|row| !is_journey(row) && TOTAL_ARMS.contains(&row.arm.as_str()))
        .map(|row| row.fixture.clone())
        .collect();
    for fixture in fixtures {
        let measured_total = record.rows.iter().any(|row| {
            row.fixture == fixture && row.arm == "total" && !row.test.starts_with("derived/")
        });
        if measured_total {
            continue;
        }
        let components: Vec<&Row> = record
            .rows
            .iter()
            .filter(|row| {
                row.fixture == fixture && !is_journey(row) && TOTAL_ARMS.contains(&row.arm.as_str())
            })
            .collect();
        if components.len() != TOTAL_ARMS.len() {
            continue;
        }
        let count = components
            .iter()
            .map(|row| row.samples.count)
            .min()
            .unwrap_or(0);
        let mean = components.iter().map(|row| row.samples.mean).sum();
        let variance = components
            .iter()
            .map(|row| row.samples.standard_deviation.powi(2))
            .sum::<f64>();
        rows.push(Row {
            test: format!("derived/total-{fixture}"),
            metric: "derived".to_string(),
            arm: "total".to_string(),
            fixture: fixture.clone(),
            gated: false,
            samples: Samples::derived(count, mean, variance.sqrt()),
        });
    }
    rows.sort_by(|left, right| {
        left.arm
            .cmp(&right.arm)
            .then_with(|| fixture_rank(&left.fixture).cmp(&fixture_rank(&right.fixture)))
            .then_with(|| is_journey(left).cmp(&is_journey(right)))
            .then_with(|| left.test.cmp(&right.test))
    });
    rows
}

fn is_journey(row: &Row) -> bool {
    row.test.starts_with("JourneyPerformanceTests/")
}

fn fixture_rank(fixture: &str) -> (u8, &str) {
    match fixture {
        "aggregate" => (0, ""),
        other => (1, other),
    }
}

#[cfg(test)]
mod tests {
    use super::{markdown_with, with_derived_totals};
    use crate::gate::{Classification, Kind};
    use crate::model::{
        Destination, LocalComputer, Record, Row, Runner, Samples, TargetDevice, Threshold,
    };
    use std::collections::BTreeMap;

    fn samples(mean: f64) -> Samples {
        Samples {
            count: 20,
            mean,
            standard_deviation: mean / 100.0,
            values: Vec::new(),
        }
    }

    fn row(arm: &str, fixture: &str, mean: f64, gated: bool) -> Row {
        Row {
            test: format!("StagePerformanceTests/test{arm}{fixture}()"),
            metric: "com.apple.dt.XCTMetric_Clock.time.monotonic".to_string(),
            arm: arm.to_string(),
            fixture: fixture.to_string(),
            gated,
            samples: samples(mean),
        }
    }

    fn record(rows: Vec<Row>) -> Record {
        Record {
            schema: 2,
            suite: "stage".to_string(),
            configuration: "release".to_string(),
            rows,
            destination: destination(),
            runner: Runner {
                image: "macos-15".to_string(),
                xcode: "Xcode 16.4".to_string(),
                os: "macos".to_string(),
                architecture: "arm64".to_string(),
            },
            head_sha: Some("0123456789abcdef".to_string()),
            run_id: None,
            recorded_at: None,
            regime_version: None,
            key: None,
            threshold: None,
            baseline_records: None,
            median_baseline: None,
        }
    }

    fn destination() -> Destination {
        Destination {
            local_computer: LocalComputer {
                bus_speed_mhz: 0,
                cpu_count: 1,
                cpu_kind: "Apple M1".to_string(),
                cpu_speed_mhz: 0,
                logical_cpu_cores_per_package: 3,
                model_code: "Mac14,2".to_string(),
                physical_cpu_cores_per_package: 3,
                platform_identifier: "com.apple.platform.macosx".to_string(),
            },
            target_device: TargetDevice {
                model_code: "Mac14,2".to_string(),
                platform_identifier: "com.apple.platform.macosx".to_string(),
            },
            target_architecture: "arm64".to_string(),
        }
    }

    #[test]
    fn derives_total_from_component_means() {
        let rows = vec![
            row("extract", "aggregate", 0.010, true),
            row("plan", "aggregate", 0.002, true),
            row("sha256", "aggregate", 0.001, true),
            row("save", "aggregate", 0.003, true),
            row("seed", "aggregate", 0.004, true),
            row("read", "aggregate", 0.050, false),
        ];
        let derived = with_derived_totals(&record(rows));
        let total = derived
            .iter()
            .find(|row| row.arm == "total" && row.fixture == "aggregate")
            .unwrap();
        assert!((total.samples.mean - 0.020).abs() < 1e-12);
        assert_eq!(total.samples.count, 20);
        assert!(!total.gated);
    }

    fn journey_row(arm: &str, fixture: &str, mean: f64, gated: bool) -> Row {
        Row {
            test: "JourneyPerformanceTests/testJourney027Hn()".to_string(),
            metric: "com.apple.dt.XCTMetric_Clock.time.monotonic".to_string(),
            arm: arm.to_string(),
            fixture: fixture.to_string(),
            gated,
            samples: samples(mean),
        }
    }

    #[test]
    fn journey_totals_and_segments_are_listed_without_a_derived_duplicate() {
        let mut rows = vec![
            journey_row("total", "027-hn", 0.030, true),
            journey_row("extract", "027-hn", 0.010, false),
            journey_row("library", "027-hn", 0.005, false),
        ];
        // Stage arm rows for the same fixture must not feed a derived total
        // or merge with the journey segment of the same name.
        for (arm, mean) in [
            ("extract", 0.011),
            ("plan", 0.002),
            ("sha256", 0.001),
            ("save", 0.003),
            ("seed", 0.004),
        ] {
            rows.push(row(arm, "027-hn", mean, false));
        }
        let record = record(rows);
        let listed = with_derived_totals(&record);
        assert!(
            listed
                .iter()
                .all(|row| row.arm != "total" || !row.test.starts_with("derived/")),
            "no synthetic total beside the measured one: {listed:?}"
        );
        let text = markdown_with(&record, None, None, None, "pass");
        assert!(
            text.contains("| journey total / 027-hn | gated |"),
            "{text}"
        );
        assert!(
            text.contains("| journey extract / 027-hn | reference |"),
            "{text}"
        );
        assert!(
            text.contains("| journey library / 027-hn | reference |"),
            "{text}"
        );
        assert!(text.contains("| extract / 027-hn | reference |"), "{text}");
    }

    #[test]
    fn report_keeps_reference_rows_and_shows_the_limit() {
        let current = record(vec![
            row("extract", "aggregate", 0.010, true),
            row("read", "aggregate", 0.050, false),
        ]);
        let baseline = record(vec![
            row("extract", "aggregate", 0.008, true),
            row("read", "aggregate", 0.040, false),
        ]);
        let text = markdown_with(&current, Some(&baseline), None, None, "pass");
        assert!(text.contains("| extract / aggregate | gated |"));
        assert!(text.contains("| read / aggregate | reference |"));
        assert!(text.contains("10.000 ms"));
        assert!(text.contains("50.000 ms"));
        assert!(text.contains("+25.0%"));
    }

    #[test]
    fn report_states_the_aggregate_baseline_and_classification() {
        let current = record(vec![row("extract", "aggregate", 0.010, true)]);
        let mut baseline = record(vec![row("extract", "aggregate", 0.008, true)]);
        baseline.baseline_records = Some(3);
        let classification = Classification {
            kind: Kind::Variance,
            retry: true,
            summary: "variance-only failure; one retry allowed".to_string(),
            findings: Vec::new(),
        };

        let text = markdown_with(
            &current,
            Some(&baseline),
            Some(&classification),
            None,
            "failed",
        );

        assert!(text.contains("Baseline: median of 3 main record(s)."));
        assert!(text.contains("Classification: **VARIANCE - retry allowed**"));
    }

    #[test]
    fn limit_uses_the_larger_budget() {
        let threshold = Threshold {
            max_percent_regression: 25.0,
            max_regression_seconds: 0.01,
            max_percent_relative_standard_deviation: 25.0,
        };
        let small = threshold.limit(0.028);
        let large = threshold.limit(0.400);
        assert!((small - 0.038).abs() < 1e-12);
        assert!((large - 0.500).abs() < 1e-12);
    }

    #[test]
    fn baseline_lookup_uses_the_test_identity() {
        let current = record(vec![
            row("extract", "aggregate", 0.010, true),
            row("plan", "aggregate", 0.002, true),
            row("sha256", "aggregate", 0.001, true),
            row("save", "aggregate", 0.003, true),
            row("seed", "aggregate", 0.004, true),
        ]);
        let baseline_map: BTreeMap<_, _> = with_derived_totals(&current)
            .into_iter()
            .map(|row| (row.test.clone(), row))
            .collect();
        assert!(baseline_map.contains_key("derived/total-aggregate"));
    }
}
