use std::collections::{BTreeMap, BTreeSet};

use crate::baseline::JourneyClassification;
use crate::gate::{Classification, median};
use crate::model::{
    DEFAULT_MAX_PERCENT_REGRESSION, DEFAULT_MAX_PERCENT_RELATIVE_STANDARD_DEVIATION,
    DEFAULT_MAX_REGRESSION_SECONDS, Record, Row, RowBaseline, Samples, Threshold,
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

/// Report for the window-baseline gate (#127). The verdict and every
/// statistic come from the `baseline` command's classification; this
/// function only renders them next to the current rows. Per-row baseline,
/// delta, and threshold come from the baseline record's per-row window
/// statistics (the median of run medians), never from a fixed percentage.
pub fn markdown_journey(
    current: &Record,
    baseline: Option<&Record>,
    classification: Option<&JourneyClassification>,
    retry_classification: Option<&JourneyClassification>,
    outcome: &str,
) -> String {
    let baseline_rows: BTreeMap<(String, String, String, String), &RowBaseline> = baseline
        .and_then(|record| record.median_baseline.as_ref())
        .map(|stats| {
            stats
                .rows
                .iter()
                .map(|row| {
                    (
                        (
                            row.test.clone(),
                            row.metric.clone(),
                            row.arm.clone(),
                            row.fixture.clone(),
                        ),
                        row,
                    )
                })
                .collect()
        })
        .unwrap_or_default();
    let aggregate = baseline
        .and_then(|record| record.median_baseline.as_ref())
        .and_then(|stats| stats.aggregate.as_ref());
    let final_classification = retry_classification.or(classification);

    let mut text = String::from("## Native benchmark gate\n\n");
    if let Some(classification) = classification {
        text.push_str(&journey_classification_line(
            "Classification",
            classification,
        ));
    }
    if let Some(retry) = retry_classification {
        text.push_str(&journey_classification_line("Retry classification", retry));
    }
    if let Some(classification) = final_classification {
        text.push_str(&format!(
            "- Window: {} run(s)  \n- Regime: `{}`  \n",
            classification.window_count,
            classification.regime_version.as_deref().unwrap_or("none")
        ));
        if let Some(aggregate) = aggregate {
            text.push_str(&format!(
                "- Aggregate baseline center: {}  \n",
                fmt_ms(Some(aggregate.center))
            ));
        }
        text.push_str(&format!(
            "- Between-run scale: {}  \n- Within-run scale: {}  \n- Current within-run scale: {}  \n- Multiplier: {}  \n- Effect floor: {}  \n- Threshold: {}  \n- Delta: {}  \n",
            fmt_ms(classification.between_scale),
            fmt_ms(classification.within_scale),
            fmt_ms(classification.current_within_scale),
            classification
                .multiplier
                .map(|value| format!("{value:.3}"))
                .unwrap_or_else(|| "—".to_string()),
            fmt_ms(classification.effect_floor),
            fmt_ms(classification.threshold),
            fmt_delta(classification.delta),
        ));
        let mut moved: Vec<_> = classification
            .fixtures
            .iter()
            .filter(|fixture| fixture.delta.is_some_and(|delta| delta > 0.0))
            .collect();
        moved.sort_by(|left, right| {
            right
                .log_delta
                .unwrap_or(f64::MIN)
                .partial_cmp(&left.log_delta.unwrap_or(f64::MIN))
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        if moved.is_empty() {
            text.push_str("- Moved fixture(s): none over baseline  \n");
        } else {
            let names: Vec<String> = moved
                .iter()
                .map(|fixture| {
                    let driver = if fixture.drives_aggregate {
                        ", drives aggregate"
                    } else {
                        ""
                    };
                    format!(
                        "`{}` ({}{driver})",
                        fixture.fixture,
                        fmt_delta(fixture.delta)
                    )
                })
                .collect();
            text.push_str(&format!("- Moved fixture(s): {}  \n", names.join(", ")));
        }
    }
    text.push_str(
        "| Scope | Kind | Mean | Median | n | Baseline | Delta | Threshold | Status |\n\
         | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |\n",
    );
    for row in with_derived_totals(current) {
        let kind = if row.test.starts_with("derived/") {
            "derived"
        } else if row.gated {
            "gated"
        } else {
            "reference"
        };
        let row_median = median(&row.samples.values).unwrap_or(row.samples.mean);
        let key = (
            row.test.clone(),
            row.metric.clone(),
            row.arm.clone(),
            row.fixture.clone(),
        );
        let (baseline_text, delta_text, threshold_text, status) = match kind {
            "gated" => match baseline_rows.get(&key) {
                Some(row_baseline) => {
                    let delta = row_median - row_baseline.center;
                    let status = if delta > row_baseline.threshold {
                        "gated · over threshold"
                    } else {
                        "gated · within threshold"
                    };
                    (
                        fmt_ms(Some(row_baseline.center)),
                        fmt_delta(Some(delta)),
                        fmt_ms(Some(row_baseline.threshold)),
                        status,
                    )
                }
                None => (
                    "—".to_string(),
                    "—".to_string(),
                    "—".to_string(),
                    "gated · no baseline",
                ),
            },
            _ => (
                "—".to_string(),
                "—".to_string(),
                "—".to_string(),
                "reference",
            ),
        };
        text.push_str(&format!(
            "| {} | {} | {:.3} ms | {:.3} ms | {} | {} | {} | {} | {} |\n",
            scope(&row),
            kind,
            row.samples.mean * 1000.0,
            row_median * 1000.0,
            row.samples.count,
            baseline_text,
            delta_text,
            threshold_text,
            status,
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

fn fmt_ms(value: Option<f64>) -> String {
    value
        .map(|value| format!("{:.3} ms", value * 1000.0))
        .unwrap_or_else(|| "—".to_string())
}

fn fmt_delta(value: Option<f64>) -> String {
    value
        .map(|value| format!("{:+.3} ms", value * 1000.0))
        .unwrap_or_else(|| "—".to_string())
}

fn journey_classification_line(label: &str, classification: &JourneyClassification) -> String {
    let case = match classification.kind {
        crate::gate::Kind::Pass => "PASS",
        crate::gate::Kind::Variance => "VARIANCE - retry allowed",
        crate::gate::Kind::Regression => "REGRESSION",
        crate::gate::Kind::Inconclusive => "INCONCLUSIVE",
    };
    let mut text = format!("{label}: **{case}**. {}.  \n", classification.summary);
    for finding in &classification.findings {
        text.push_str(&format!(
            "- {} ({}): {}\n",
            finding.test, finding.kind, finding.detail
        ));
    }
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
    use super::{markdown_journey, markdown_with, with_derived_totals};
    use crate::baseline::{FixtureMove, JourneyClassification, Provenance};
    use crate::gate::{Classification, Kind};
    use crate::model::{
        AggregateBaseline, Destination, LocalComputer, MedianBaseline, Record, Row, RowBaseline,
        Runner, Samples, TargetDevice, Threshold,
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
    fn journey_report_shows_window_statistics_and_per_row_status() {
        let gated = Row {
            test: "JourneyPerformanceTests/testJourney027Hn()".to_string(),
            metric: "clock".to_string(),
            arm: "total".to_string(),
            fixture: "027-hn".to_string(),
            gated: true,
            samples: Samples::from_values(vec![0.100, 0.110, 0.120]).unwrap(),
        };
        let reference = Row {
            test: "StagePerformanceTests/testExtract027Hn()".to_string(),
            metric: "clock".to_string(),
            arm: "extract".to_string(),
            fixture: "027-hn".to_string(),
            gated: false,
            samples: Samples::from_values(vec![0.050, 0.050]).unwrap(),
        };
        let current = record(vec![gated, reference]);
        let mut baseline = record(vec![]);
        baseline.median_baseline = Some(MedianBaseline {
            window_count: 20,
            regime_version: Some("sha256:regime-a".to_string()),
            rows: vec![RowBaseline {
                test: "JourneyPerformanceTests/testJourney027Hn()".to_string(),
                metric: "clock".to_string(),
                arm: "total".to_string(),
                fixture: "027-hn".to_string(),
                window_count: 20,
                center: 0.100,
                within_scale: 0.001,
                between_scale: 0.002,
                multiplier: Some(3.243),
                effect_floor: 0.005,
                threshold: 0.006,
                p95: Some(0.120),
            }],
            aggregate: Some(AggregateBaseline {
                fixtures: vec!["027-hn".to_string()],
                window_count: 20,
                center: 0.100,
                within_scale: 0.001,
                between_scale: 0.002,
                multiplier: Some(3.243),
                effect_floor: 0.005,
                threshold: 0.006,
                p95: Some(0.120),
            }),
        });
        let classification = JourneyClassification {
            kind: Kind::Regression,
            retry: false,
            summary: "regression: a broad move above the threshold; not retried".to_string(),
            window_count: 20,
            regime_version: Some("sha256:regime-a".to_string()),
            delta: Some(0.030),
            threshold: Some(0.006),
            effect_floor: Some(0.005),
            multiplier: Some(3.243),
            between_scale: Some(0.002),
            within_scale: Some(0.001),
            current_within_scale: Some(0.0012),
            fixtures: vec![
                FixtureMove {
                    fixture: "027-hn".to_string(),
                    baseline_center: Some(0.100),
                    current_median: Some(0.130),
                    delta: Some(0.030),
                    log_delta: Some(0.262),
                    drives_aggregate: false,
                },
                FixtureMove {
                    fixture: "095-sciencedaily".to_string(),
                    baseline_center: Some(0.100),
                    current_median: Some(0.090),
                    delta: Some(-0.010),
                    log_delta: Some(-0.105),
                    drives_aggregate: false,
                },
            ],
            provenance: Provenance {
                suite: "stage".to_string(),
                current_head_sha: None,
                current_run_id: None,
                window_keys: vec![],
            },
            findings: vec![],
        };

        let text = markdown_journey(
            &current,
            Some(&baseline),
            Some(&classification),
            None,
            "failed",
        );

        assert!(text.contains("Classification: **REGRESSION**"), "{text}");
        assert!(text.contains("Window: 20 run(s)"), "{text}");
        assert!(text.contains("sha256:regime-a"), "{text}");
        assert!(
            text.contains("Aggregate baseline center: 100.000 ms"),
            "{text}"
        );
        assert!(text.contains("Between-run scale: 2.000 ms"), "{text}");
        assert!(text.contains("Within-run scale: 1.000 ms"), "{text}");
        assert!(text.contains("Multiplier: 3.243"), "{text}");
        assert!(text.contains("Effect floor: 5.000 ms"), "{text}");
        assert!(text.contains("Threshold: 6.000 ms"), "{text}");
        assert!(text.contains("Delta: +30.000 ms"), "{text}");
        assert!(text.contains("Moved fixture(s): `027-hn`"), "{text}");
        assert!(!text.contains("095-sciencedaily` (+"), "{text}");
        // Per-row: mean, median, n, baseline, delta, threshold, status.
        assert!(text.contains("| journey total / 027-hn | gated | 110.000 ms | 110.000 ms | 3 | 100.000 ms | +10.000 ms | 6.000 ms | gated · over threshold |"), "{text}");
        assert!(text.contains("| extract / 027-hn | reference | 50.000 ms | 50.000 ms | 2 | — | — | — | reference |"), "{text}");
    }

    #[test]
    fn journey_report_without_a_baseline_marks_gated_rows_no_baseline() {
        let gated = Row {
            test: "LaunchPerformanceTests/testLaunchPerformance()".to_string(),
            metric: "clock".to_string(),
            arm: "launch".to_string(),
            fixture: "aggregate".to_string(),
            gated: true,
            samples: Samples::from_values(vec![1.400, 1.500]).unwrap(),
        };
        let current = record(vec![gated]);
        let classification = JourneyClassification {
            kind: Kind::Inconclusive,
            retry: false,
            summary: "no regime-matching main runs in the window".to_string(),
            window_count: 0,
            regime_version: Some("sha256:regime-a".to_string()),
            delta: None,
            threshold: None,
            effect_floor: None,
            multiplier: None,
            between_scale: None,
            within_scale: None,
            current_within_scale: None,
            fixtures: vec![],
            provenance: Provenance {
                suite: "launch".to_string(),
                current_head_sha: None,
                current_run_id: None,
                window_keys: vec![],
            },
            findings: vec![],
        };

        let text = markdown_journey(&current, None, Some(&classification), None, "failed");

        assert!(text.contains("**INCONCLUSIVE**"), "{text}");
        assert!(text.contains("Window: 0 run(s)"), "{text}");
        assert!(text.contains("gated · no baseline"), "{text}");
        assert!(text.contains("1450.000 ms"), "{text}");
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
