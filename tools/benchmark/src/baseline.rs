//! The window and median/MAD baseline command core.
//!
//! One command takes the downloaded `main` records plus the current run and
//! owns every statistical decision, so the workflow only downloads, calls,
//! and reports. The baseline center is the median of the window's run
//! medians. The mean is never the center statistic. p95 is recorded in the
//! baseline and is never gated.
//!
//! The gated statistic is one aggregate across the series rows: the
//! geometric mean of the four fixture journey medians when the current
//! record carries four journey totals, and the geometric mean of the gated
//! row medians otherwise. The fallback keeps the command usable on the
//! stage and launch suites before the journey harness lands.

use std::collections::{BTreeMap, BTreeSet};

use serde::{Deserialize, Serialize};

use crate::gate::{Finding, Kind, median};
use crate::model::{
    AggregateBaseline, MedianBaseline, Record, Row, RowBaseline, Samples, Threshold,
};

/// Most recent runs kept in the window.
pub const WINDOW_MAX: usize = 20;
/// Below this many runs the verdict is inconclusive and nothing is gated.
pub const WINDOW_MIN: usize = 10;
/// Consistency constant that turns a MAD into a standard-deviation scale.
pub const MAD_CONSISTENCY: f64 = 1.4826;
pub const EFFECT_FLOOR_FRACTION: f64 = 0.05;
/// Practical floor, in seconds (samples are stored in seconds).
pub const EFFECT_FLOOR_SECONDS: f64 = 0.005;
/// A run whose within-run scale exceeds this multiple of the baseline
/// within-run scale is variance, whatever its center did.
pub const VARIANCE_WITHIN_FACTOR: f64 = 1.5;
/// Journey arms. The journey harness (#153) writes the total under one of
/// these names; segment rows use the segment arm names instead.
const JOURNEY_ARMS: [&str; 2] = ["total", "journey"];

/// Effectively unbounded limits for the rendered XCTest baseline. XCTest
/// loads the baseline but cannot fail on a metric comparison; this command's
/// classification owns the verdict.
const UNBOUNDED: Threshold = Threshold {
    max_percent_regression: 1_000_000_000.0,
    max_regression_seconds: 1_000_000_000.0,
    max_percent_relative_standard_deviation: 1_000_000_000.0,
};

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct FixtureMove {
    pub fixture: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub baseline_center: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current_median: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub delta: Option<f64>,
    /// This fixture's own move exceeded its own threshold.
    pub over_threshold: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Provenance {
    pub suite: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current_head_sha: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current_run_id: Option<String>,
    /// Window record keys, newest first.
    pub window_keys: Vec<String>,
}

/// The verdict for one current run against the window baseline.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct JourneyClassification {
    pub kind: Kind,
    pub retry: bool,
    pub summary: String,
    pub window_count: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub regime_version: Option<String>,
    /// Current aggregate minus the baseline center, in seconds.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub delta: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub threshold: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub effect_floor: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub multiplier: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub between_scale: Option<f64>,
    /// Baseline within-run scale (`s_w`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub within_scale: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current_within_scale: Option<f64>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub fixtures: Vec<FixtureMove>,
    pub provenance: Provenance,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub findings: Vec<Finding>,
}

impl JourneyClassification {
    pub fn kind_label(&self) -> &'static str {
        match self.kind {
            Kind::Pass => "pass",
            Kind::Variance => "variance",
            Kind::Regression => "regression",
            Kind::Inconclusive => "inconclusive",
        }
    }
}

#[derive(Debug)]
pub struct BaselineOutput {
    pub record: Record,
    pub classification: JourneyClassification,
}

type RowKey = (String, String, String, String);

fn row_key(row: &Row) -> RowKey {
    (
        row.test.clone(),
        row.metric.clone(),
        row.arm.clone(),
        row.fixture.clone(),
    )
}

/// Median of one row's samples. A row with no samples, or a non-finite or
/// negative sample, is malformed input, not a run to skip silently.
fn run_median(row: &Row, context: &str) -> Result<f64, String> {
    if row.samples.values.is_empty() {
        return Err(format!("{context}: row {} has no samples", row.test));
    }
    if row
        .samples
        .values
        .iter()
        .any(|value| !value.is_finite() || *value < 0.0)
    {
        return Err(format!(
            "{context}: row {} has a non-finite or negative sample",
            row.test
        ));
    }
    median(&row.samples.values).ok_or_else(|| format!("{context}: row {} has no median", row.test))
}

fn scaled_mad(values: &[f64], center: f64) -> f64 {
    let deviations: Vec<f64> = values.iter().map(|value| (value - center).abs()).collect();
    MAD_CONSISTENCY * median(&deviations).unwrap_or(0.0)
}

/// `k(N) = 3 * sqrt(1 + 2 / (N - 1))`. No value below two runs.
fn multiplier(window_count: usize) -> Option<f64> {
    if window_count < 2 {
        return None;
    }
    Some(3.0 * (1.0 + 2.0 / (window_count - 1) as f64).sqrt())
}

fn effect_floor(center: f64) -> f64 {
    (EFFECT_FLOOR_FRACTION * center).max(EFFECT_FLOOR_SECONDS)
}

fn threshold(center: f64, between_scale: f64, window_count: usize) -> f64 {
    let from_scale = multiplier(window_count).map_or(0.0, |k| k * between_scale);
    from_scale.max(effect_floor(center))
}

#[derive(Clone)]
struct Stats {
    center: f64,
    within_scale: f64,
    between_scale: f64,
    multiplier: Option<f64>,
    effect_floor: f64,
    threshold: f64,
}

/// Statistics for a series of per-run values. `within_deviations` are the
/// pooled absolute deviations in the series' own units (raw seconds for a
/// single row, log ratios times the center for the aggregate).
fn stats(run_values: &[f64], within_deviations: &[f64]) -> Option<Stats> {
    if run_values.is_empty() {
        return None;
    }
    let center = median(run_values)?;
    let between_scale = scaled_mad(run_values, center);
    let within_scale = MAD_CONSISTENCY * median(within_deviations).unwrap_or(0.0);
    Some(Stats {
        center,
        within_scale,
        between_scale,
        multiplier: multiplier(run_values.len()),
        effect_floor: effect_floor(center),
        threshold: threshold(center, between_scale, run_values.len()),
    })
}

fn record_label(record: &Record) -> String {
    if let Some(key) = &record.key {
        return key.clone();
    }
    match (&record.head_sha, &record.run_id) {
        (Some(sha), Some(run)) => format!("{sha}-{run}"),
        (Some(sha), None) => sha.clone(),
        _ => "unknown-record".to_string(),
    }
}

fn validate(record: &Record, context: &str) -> Result<(), String> {
    if record.schema != 2 {
        return Err(format!(
            "{context}: record schema {} is not readable by this command",
            record.schema
        ));
    }
    Ok(())
}

/// Newest first: recording time, then run ID, then head SHA.
fn sort_newest_first(records: &mut [&Record]) {
    records.sort_by(|left, right| {
        right
            .recorded_at
            .cmp(&left.recorded_at)
            .then_with(|| match (left.run_id.as_deref(), right.run_id.as_deref()) {
                (Some(a), Some(b)) => match (a.parse::<u64>(), b.parse::<u64>()) {
                    (Ok(a), Ok(b)) => b.cmp(&a),
                    _ => b.cmp(a),
                },
                (Some(_), None) => std::cmp::Ordering::Less,
                (None, Some(_)) => std::cmp::Ordering::Greater,
                (None, None) => std::cmp::Ordering::Equal,
            })
            .then_with(|| right.head_sha.cmp(&left.head_sha))
    });
}

/// The regime-matched window: at most the most recent [`WINDOW_MAX`] runs,
/// newest first. The current run itself never pools into its own baseline.
fn select_window<'a>(records: &'a [Record], current: &Record) -> Vec<&'a Record> {
    let mut matching: Vec<&Record> = records
        .iter()
        .filter(|record| {
            record.regime_version.is_some() && record.regime_version == current.regime_version
        })
        .filter(|record| !(record.key.is_some() && record.key == current.key))
        .collect();
    sort_newest_first(&mut matching);
    let mut seen: BTreeSet<String> = BTreeSet::new();
    matching.retain(|record| seen.insert(record_label(record)));
    matching.truncate(WINDOW_MAX);
    matching
}

fn is_journey_total(row: &Row) -> bool {
    JOURNEY_ARMS
        .iter()
        .any(|arm| row.arm.eq_ignore_ascii_case(arm))
        && row.fixture != "aggregate"
        && !row.test.starts_with("derived/")
}

/// The gated series: the four journey totals when the current record carries
/// exactly four of them, otherwise every gated row.
fn series_rows(current: &Record) -> Vec<RowKey> {
    let journey: Vec<&Row> = current
        .rows
        .iter()
        .filter(|row| is_journey_total(row))
        .collect();
    let fixtures: BTreeSet<&str> = journey.iter().map(|row| row.fixture.as_str()).collect();
    if fixtures.len() == 4 {
        return journey.iter().map(|row| row_key(row)).collect();
    }
    current.gated_rows().map(row_key).collect()
}

fn find_row<'a>(record: &'a Record, key: &RowKey) -> Option<&'a Row> {
    record.rows.iter().find(|row| &row_key(row) == key)
}

/// Geometric mean of the series rows' medians in one record. `None` when the
/// record did not measure every series row.
fn series_value(
    record: &Record,
    series: &[RowKey],
    context: &str,
) -> Result<Option<(f64, Vec<f64>)>, String> {
    let mut medians = Vec::with_capacity(series.len());
    for key in series {
        let Some(row) = find_row(record, key) else {
            return Ok(None);
        };
        let value = run_median(row, context)?;
        if value <= 0.0 {
            return Err(format!(
                "{context}: row {} has a non-positive median; no geometric mean",
                row.test
            ));
        }
        medians.push(value);
    }
    let log_mean = medians.iter().map(|value| value.ln()).sum::<f64>() / medians.len() as f64;
    Ok(Some((log_mean.exp(), medians)))
}

/// Pooled within-run deviations for a series, in log space scaled by the
/// series center: `|ln(sample / run median)| * center` per sample. The
/// geometric mean's own within-run scale, without pretending the fixture
/// samples align by iteration.
fn series_within_deviations(
    record: &Record,
    series: &[RowKey],
    center: f64,
    context: &str,
) -> Result<Vec<f64>, String> {
    let mut deviations = Vec::new();
    for key in series {
        let Some(row) = find_row(record, key) else {
            continue;
        };
        let run = run_median(row, context)?;
        if run <= 0.0 {
            continue;
        }
        for sample in &row.samples.values {
            if *sample > 0.0 {
                deviations.push((sample / run).ln().abs() * center);
            }
        }
    }
    Ok(deviations)
}

/// Per-row baselines for every gated row in the current record.
fn row_baselines(
    window: &[&Record],
    current: &Record,
) -> Result<(Vec<RowBaseline>, BTreeMap<RowKey, Stats>), String> {
    let mut baselines = Vec::new();
    let mut by_key: BTreeMap<RowKey, Stats> = BTreeMap::new();
    for row in current.gated_rows() {
        let key = row_key(row);
        let mut run_medians = Vec::new();
        let mut deviations = Vec::new();
        let mut p95s = Vec::new();
        for record in window {
            let Some(measured) = find_row(record, &key) else {
                continue;
            };
            let context = record_label(record);
            let value = run_median(measured, &context)?;
            run_medians.push(value);
            deviations.extend(
                measured
                    .samples
                    .values
                    .iter()
                    .map(|sample| (sample - value).abs()),
            );
            if let Some(p95) = measured.samples.p95() {
                p95s.push(p95);
            }
        }
        let Some(row_stats) = stats(&run_medians, &deviations) else {
            continue;
        };
        by_key.insert(key.clone(), row_stats.clone());
        baselines.push(RowBaseline {
            test: row.test.clone(),
            metric: row.metric.clone(),
            arm: row.arm.clone(),
            fixture: row.fixture.clone(),
            window_count: run_medians.len(),
            center: row_stats.center,
            within_scale: row_stats.within_scale,
            between_scale: row_stats.between_scale,
            multiplier: row_stats.multiplier,
            effect_floor: row_stats.effect_floor,
            threshold: row_stats.threshold,
            p95: median(&p95s),
        });
    }
    Ok((baselines, by_key))
}

struct AggregateData {
    stats: Option<Stats>,
    window_count: usize,
    current_value: f64,
    current_within_scale: f64,
    p95: Option<f64>,
    fixtures: Vec<String>,
    moves: Vec<FixtureMove>,
    fixtures_over: usize,
    series_fixture_count: usize,
}

fn aggregate_data(
    window: &[&Record],
    current: &Record,
    series: &[RowKey],
) -> Result<AggregateData, String> {
    let (current_value, _) = series_value(current, series, "current record")?
        .ok_or_else(|| "current record does not carry every series row".to_string())?;

    let mut values = Vec::new();
    let mut pooled_deviations = Vec::new();
    let mut p95s = Vec::new();
    for record in window {
        let context = record_label(record);
        let Some((value, _)) = series_value(record, series, &context)? else {
            continue;
        };
        values.push(value);
        // Deviations are scaled by the aggregate center below, once known;
        // collect the log ratios now and scale after the center exists.
        pooled_deviations.extend(series_within_deviations(record, series, 1.0, &context)?);
    }
    let center = median(&values);
    let aggregate_stats = values.first().map(|_| {
        let center = center.unwrap_or(0.0);
        let scaled: Vec<f64> = pooled_deviations
            .iter()
            .map(|deviation| deviation * center)
            .collect();
        stats(&values, &scaled).expect("a non-empty value list has stats")
    });

    for record in window {
        let mut row_p95s = Vec::new();
        let mut complete = true;
        for key in series {
            match find_row(record, key) {
                Some(row) => {
                    if let Some(p95) = row.samples.p95() {
                        row_p95s.push(p95);
                    }
                }
                None => complete = false,
            }
        }
        if complete && !row_p95s.is_empty() && row_p95s.iter().all(|value| *value > 0.0) {
            let log_mean =
                row_p95s.iter().map(|value| value.ln()).sum::<f64>() / row_p95s.len() as f64;
            p95s.push(log_mean.exp());
        }
    }

    let current_within_scale = match &aggregate_stats {
        Some(stats) => {
            let deviations =
                series_within_deviations(current, series, stats.center, "current record")?;
            MAD_CONSISTENCY * median(&deviations).unwrap_or(0.0)
        }
        None => 0.0,
    };

    // Fixture moves name the fixture that moved. Each fixture's value is the
    // geometric mean of its series rows in one run.
    let mut fixture_keys: BTreeMap<String, Vec<RowKey>> = BTreeMap::new();
    for key in series {
        fixture_keys
            .entry(key.3.clone())
            .or_default()
            .push(key.clone());
    }
    let mut moves = Vec::new();
    let mut fixtures_over = 0;
    for (fixture, keys) in &fixture_keys {
        let (current_fixture, _) =
            series_value(current, keys, "current record")?.unwrap_or((0.0, Vec::new()));
        let mut fixture_values = Vec::new();
        for record in window {
            let context = record_label(record);
            if let Some((value, _)) = series_value(record, keys, &context)? {
                fixture_values.push(value);
            }
        }
        let fixture_stats = stats(&fixture_values, &[]);
        let baseline_center = fixture_stats.as_ref().map(|value| value.center);
        let delta = baseline_center.map(|center| current_fixture - center);
        let over_threshold = matches!((&fixture_stats, delta), (Some(value), Some(delta)) if delta > value.threshold);
        if over_threshold {
            fixtures_over += 1;
        }
        moves.push(FixtureMove {
            fixture: fixture.clone(),
            baseline_center,
            current_median: Some(current_fixture),
            delta,
            over_threshold,
        });
    }

    Ok(AggregateData {
        stats: aggregate_stats,
        window_count: values.len(),
        current_value,
        current_within_scale,
        p95: median(&p95s),
        fixtures: fixture_keys.keys().cloned().collect(),
        moves,
        fixtures_over,
        series_fixture_count: fixture_keys.len(),
    })
}

/// Build the portable baseline record and the classification for `current`
/// from the downloaded `main` records. Malformed input is a hard error.
pub fn build(records: &[Record], current: &Record) -> Result<BaselineOutput, String> {
    validate(current, "current record")?;
    for record in records {
        validate(record, &record_label(record))?;
        if record.suite != current.suite {
            return Err(format!(
                "cannot baseline suite {} from a {} record ({})",
                current.suite,
                record.suite,
                record_label(record)
            ));
        }
    }
    // The current record must itself be measurable.
    for row in current.gated_rows() {
        run_median(row, "current record")?;
    }

    let window = select_window(records, current);
    let window_count = window.len();
    let series = series_rows(current);
    let (rows, _row_stats) = row_baselines(&window, current)?;

    let aggregate = if series.is_empty() {
        None
    } else {
        Some(aggregate_data(&window, current, &series)?)
    };

    let provenance = Provenance {
        suite: current.suite.clone(),
        current_head_sha: current.head_sha.clone(),
        current_run_id: current.run_id.clone(),
        window_keys: window.iter().map(|record| record_label(record)).collect(),
    };

    let classification = classify(
        &aggregate,
        window_count,
        current.regime_version.clone(),
        &provenance,
    );
    let median_baseline = MedianBaseline {
        window_count,
        regime_version: current.regime_version.clone(),
        rows: rows.clone(),
        aggregate: aggregate.as_ref().and_then(|data| {
            data.stats.as_ref().map(|stats| AggregateBaseline {
                fixtures: data.fixtures.clone(),
                window_count: data.window_count,
                center: stats.center,
                within_scale: stats.within_scale,
                between_scale: stats.between_scale,
                multiplier: stats.multiplier,
                effect_floor: stats.effect_floor,
                threshold: stats.threshold,
                p95: data.p95,
            })
        }),
    };

    let rows_by_key: BTreeMap<RowKey, &RowBaseline> = rows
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
        .collect();
    let record_rows: Vec<Row> = current
        .rows
        .iter()
        .map(|row| {
            let mut row = row.clone();
            if row.gated {
                match rows_by_key.get(&row_key(&row)) {
                    // The portable baseline carries the center where the old
                    // aggregate carried a mean, so `render` reads it directly.
                    Some(baseline) => {
                        row.samples = Samples::derived(
                            baseline.window_count,
                            baseline.center,
                            baseline.between_scale,
                        );
                    }
                    None => {
                        let current_median = run_median(&row, "current record").unwrap_or(0.0);
                        row.samples = Samples::derived(
                            row.samples.count,
                            current_median,
                            row.samples.standard_deviation,
                        );
                    }
                }
            }
            row
        })
        .collect();

    let mut record = current.clone();
    record.rows = record_rows;
    record.run_id = None;
    record.key = None;
    record.head_sha = None;
    record.recorded_at = None;
    record.threshold = Some(UNBOUNDED.clone());
    record.baseline_records = Some(window_count);
    record.median_baseline = Some(median_baseline);

    Ok(BaselineOutput {
        record,
        classification,
    })
}

fn classify(
    aggregate: &Option<AggregateData>,
    window_count: usize,
    regime_version: Option<String>,
    provenance: &Provenance,
) -> JourneyClassification {
    let base = JourneyClassification {
        kind: Kind::Inconclusive,
        retry: false,
        summary: String::new(),
        window_count,
        regime_version,
        delta: None,
        threshold: None,
        effect_floor: None,
        multiplier: None,
        between_scale: None,
        within_scale: None,
        current_within_scale: None,
        fixtures: Vec::new(),
        provenance: provenance.clone(),
        findings: Vec::new(),
    };
    let Some(data) = aggregate else {
        return JourneyClassification {
            summary: "no gated series in the current record".to_string(),
            ..base
        };
    };
    let mut result = JourneyClassification {
        fixtures: data.moves.clone(),
        ..base
    };
    let Some(stats) = &data.stats else {
        result.summary = "no regime-matching main runs in the window".to_string();
        result.findings = vec![Finding {
            test: "journey-aggregate".to_string(),
            kind: "no-baseline".to_string(),
            detail: "the window holds no run for the gated series".to_string(),
        }];
        return result;
    };

    let delta = data.current_value - stats.center;
    result.delta = Some(delta);
    result.threshold = Some(stats.threshold);
    result.effect_floor = Some(stats.effect_floor);
    result.multiplier = stats.multiplier;
    result.between_scale = Some(stats.between_scale);
    result.within_scale = Some(stats.within_scale);
    result.current_within_scale = Some(data.current_within_scale);

    if data.window_count < WINDOW_MIN {
        result.summary = format!(
            "inconclusive: {} run(s) in the regime window, {WINDOW_MIN} required",
            data.window_count
        );
        result.findings = vec![Finding {
            test: "journey-aggregate".to_string(),
            kind: "window-too-small".to_string(),
            detail: format!(
                "{} run(s) in window; {WINDOW_MIN} required to classify",
                data.window_count
            ),
        }];
        return result;
    }

    let within_breach = data.current_within_scale > VARIANCE_WITHIN_FACTOR * stats.within_scale
        && data.current_within_scale > 0.0;
    if within_breach {
        result.kind = Kind::Variance;
        result.retry = true;
        result.summary =
            "variance: the run's within-run scale exceeds 1.5x the baseline; one retry allowed"
                .to_string();
        result.findings = vec![Finding {
            test: "journey-aggregate".to_string(),
            kind: "within-run-variance".to_string(),
            detail: format!(
                "within-run scale {:.6}s is over 1.5x the baseline {:.6}s",
                data.current_within_scale, stats.within_scale
            ),
        }];
        return result;
    }

    if delta > stats.threshold {
        let single_driver = data.series_fixture_count >= 2 && data.fixtures_over == 1;
        if single_driver {
            let driver = data
                .moves
                .iter()
                .find(|fixture| fixture.over_threshold)
                .map(|fixture| fixture.fixture.clone())
                .unwrap_or_else(|| "one fixture".to_string());
            result.kind = Kind::Variance;
            result.retry = true;
            result.summary = format!(
                "variance: the move above the threshold is driven by {driver}; one retry allowed"
            );
            result.findings = vec![Finding {
                test: "journey-aggregate".to_string(),
                kind: "single-fixture-driver".to_string(),
                detail: format!(
                    "delta {delta:.6}s is over the {:.6}s threshold from fixture {driver} alone",
                    stats.threshold
                ),
            }];
        } else {
            result.kind = Kind::Regression;
            result.summary =
                "regression: a broad move above the threshold; not retried".to_string();
            result.findings = vec![Finding {
                test: "journey-aggregate".to_string(),
                kind: "median-regression".to_string(),
                detail: format!(
                    "delta {delta:.6}s is over the {:.6}s threshold across fixtures",
                    stats.threshold
                ),
            }];
        }
        return result;
    }

    result.kind = Kind::Pass;
    result.summary = "pass: the move is inside the threshold".to_string();
    result
}

/// Human-readable report printed by the `baseline` command. One line per
/// field a reviewer needs to audit the verdict.
pub fn report(output: &BaselineOutput) -> String {
    let classification = &output.classification;
    let baseline = output.record.median_baseline.as_ref();
    let aggregate = baseline.and_then(|value| value.aggregate.as_ref());
    let fmt = |value: Option<f64>| match value {
        Some(value) => format!("{value:.6}"),
        None => "none".to_string(),
    };
    let mut text = String::new();
    text.push_str(&format!(
        "verdict={} retry={}\n",
        classification.kind_label(),
        classification.retry
    ));
    text.push_str(&format!(
        "window_count={} regime_version={}\n",
        classification.window_count,
        classification.regime_version.as_deref().unwrap_or("none")
    ));
    if let Some(aggregate) = aggregate {
        text.push_str(&format!(
            "center={} within_scale={} between_scale={} multiplier={} effect_floor={} threshold={} delta={} current_within_scale={} p95={}\n",
            fmt(Some(aggregate.center)),
            fmt(Some(aggregate.within_scale)),
            fmt(Some(aggregate.between_scale)),
            fmt(aggregate.multiplier),
            fmt(Some(aggregate.effect_floor)),
            fmt(Some(aggregate.threshold)),
            fmt(classification.delta),
            fmt(classification.current_within_scale),
            fmt(aggregate.p95),
        ));
    }
    for fixture in &classification.fixtures {
        text.push_str(&format!(
            "fixture={} baseline_center={} current={} delta={}\n",
            fixture.fixture,
            fmt(fixture.baseline_center),
            fmt(fixture.current_median),
            fmt(fixture.delta),
        ));
    }
    for finding in &classification.findings {
        text.push_str(&format!(
            "- {} ({}): {}\n",
            finding.test, finding.kind, finding.detail
        ));
    }
    text.push_str(&format!("{}\n", classification.summary));
    let _ = baseline;
    text
}

#[cfg(test)]
mod tests {
    use super::{EFFECT_FLOOR_SECONDS, WINDOW_MIN, build, multiplier, report, scaled_mad};
    use crate::model::{
        Destination, LocalComputer, Record, Row, Runner, Samples, TargetDevice, Threshold,
    };

    const REGIME: &str = "sha256:regime-a";
    const OTHER_REGIME: &str = "sha256:regime-b";
    const FIXTURES: [&str; 4] = [
        "027-hn",
        "095-sciencedaily",
        "004-averages",
        "005-great-work",
    ];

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

    fn symmetric(center: f64, spread: f64) -> Vec<f64> {
        vec![
            center - spread,
            center - spread / 2.0,
            center,
            center + spread / 2.0,
            center + spread,
        ]
    }

    /// One journey record: one `total` row per fixture around each center.
    fn journey_record(
        run_id: u64,
        minute: u64,
        regime: &str,
        centers: &[f64; 4],
        spread: f64,
    ) -> Record {
        let rows = FIXTURES
            .iter()
            .zip(centers.iter())
            .map(|(fixture, center)| Row {
                test: format!("JourneyPerformanceTests/testJourney{fixture}()"),
                metric: "clock".to_string(),
                arm: "total".to_string(),
                fixture: fixture.to_string(),
                gated: true,
                samples: Samples::from_values(symmetric(*center, spread)).unwrap(),
            })
            .collect();
        Record {
            schema: 2,
            suite: "journey".to_string(),
            configuration: "release".to_string(),
            rows,
            destination: destination(),
            runner: Runner {
                image: "macos-15".to_string(),
                xcode: "Xcode 27.2".to_string(),
                os: "macos".to_string(),
                architecture: "arm64".to_string(),
            },
            head_sha: Some(format!("{run_id:040x}")),
            run_id: Some(run_id.to_string()),
            recorded_at: Some(format!("2026-12-01T00:{minute:02}:00Z")),
            regime_version: Some(regime.to_string()),
            key: Some(format!("records/main/{run_id:040x}-{run_id}.json")),
            threshold: Some(Threshold {
                max_percent_regression: 25.0,
                max_regression_seconds: 0.01,
                max_percent_relative_standard_deviation: 25.0,
            }),
            baseline_records: None,
            median_baseline: None,
        }
    }

    /// `count` clean runs whose centers cycle 98..102 ms around 100 ms.
    fn window(count: u64, regime: &str) -> Vec<Record> {
        (0..count)
            .map(|index| {
                let offset = ((index % 5) as f64 - 2.0) * 0.001;
                journey_record(1000 + index, index + 1, regime, &[0.100 + offset; 4], 0.002)
            })
            .collect()
    }

    fn current(centers: [f64; 4], spread: f64) -> Record {
        journey_record(9999, 59, REGIME, &centers, spread)
    }

    fn aggregate(output: &super::BaselineOutput) -> crate::model::AggregateBaseline {
        output
            .record
            .median_baseline
            .as_ref()
            .unwrap()
            .aggregate
            .clone()
            .unwrap()
    }

    #[test]
    fn computes_median_mad_statistics_over_the_window() {
        let output = build(&window(20, REGIME), &current([0.100; 4], 0.002)).unwrap();
        let aggregate = aggregate(&output);
        assert_eq!(aggregate.window_count, 20);
        assert!((aggregate.center - 0.100).abs() < 1e-9);
        // Run centers cycle -2..+2 ms; MAD of the medians is 1 ms.
        assert!((aggregate.between_scale - 1.4826 * 0.001).abs() < 1e-9);
        assert!((aggregate.multiplier.unwrap() - multiplier(20).unwrap()).abs() < 1e-12);
        assert!((aggregate.effect_floor - 0.005).abs() < 1e-12);
        // k * s_b is below the floor, so the floor is the threshold.
        assert!((aggregate.threshold - EFFECT_FLOOR_SECONDS).abs() < 1e-12);
        assert!(aggregate.within_scale > 0.0);
        assert!(aggregate.p95.unwrap() > aggregate.center);
        let row = &output.record.median_baseline.as_ref().unwrap().rows[0];
        assert!((row.center - 0.100).abs() < 1e-9);
        assert!((row.within_scale - 1.4826 * 0.001).abs() < 1e-9);
        assert_eq!(output.record.baseline_records, Some(20));
        assert_eq!(
            output
                .record
                .threshold
                .as_ref()
                .unwrap()
                .max_percent_regression,
            1_000_000_000.0
        );
    }

    #[test]
    fn scaled_mad_uses_the_consistency_constant() {
        assert!((scaled_mad(&[1.0, 2.0, 3.0, 4.0, 5.0], 3.0) - 1.4826).abs() < 1e-12);
        assert_eq!(scaled_mad(&[3.0], 3.0), 0.0);
    }

    #[test]
    fn the_window_keeps_at_most_twenty_newest_regime_matching_runs() {
        let mut records = window(25, REGIME);
        // Newer runs from another regime must not enter or shorten the window.
        records.push(journey_record(2000, 50, OTHER_REGIME, &[0.5; 4], 0.002));
        records.push(journey_record(2001, 51, OTHER_REGIME, &[0.5; 4], 0.002));
        records.reverse();
        let output = build(&records, &current([0.100; 4], 0.002)).unwrap();
        assert_eq!(output.classification.window_count, 20);
        let keys = &output.classification.provenance.window_keys;
        assert_eq!(keys.len(), 20);
        assert!(keys[0].contains("-1024"), "newest first: {keys:?}");
        assert!(keys.iter().all(|key| !key.contains("-1000")));
        assert!(keys.iter().all(|key| !key.contains("-200")));
    }

    #[test]
    fn fewer_than_ten_runs_is_inconclusive() {
        let output = build(&window(9, REGIME), &current([0.200; 4], 0.002)).unwrap();
        assert_eq!(output.classification.kind_label(), "inconclusive");
        assert!(output.classification.delta.unwrap() > 0.05);
    }

    #[test]
    fn ten_runs_classifies_with_the_small_sample_multiplier() {
        let output = build(&window(10, REGIME), &current([0.100; 4], 0.002)).unwrap();
        assert_eq!(output.classification.kind_label(), "pass");
        let expected = 3.0 * (1.0 + 2.0 / 9.0f64).sqrt();
        assert!((aggregate(&output).multiplier.unwrap() - expected).abs() < 1e-12);
    }

    #[test]
    fn a_move_inside_the_effect_floor_passes_with_a_tiny_between_scale() {
        let mut records = window(20, REGIME);
        // Flatten every run center to exactly 100 ms so s_b is zero.
        for record in &mut records {
            for row in &mut record.rows {
                row.samples = Samples::from_values(symmetric(0.100, 0.002)).unwrap();
            }
        }
        let output = build(&records, &current([0.103; 4], 0.002)).unwrap();
        assert_eq!(output.classification.kind_label(), "pass");
        assert!((output.classification.delta.unwrap() - 0.003).abs() < 1e-9);
        assert!((output.classification.threshold.unwrap() - 0.005).abs() < 1e-12);
    }

    #[test]
    fn a_broad_move_above_the_threshold_is_regression() {
        let output = build(&window(20, REGIME), &current([0.130; 4], 0.002)).unwrap();
        assert_eq!(output.classification.kind_label(), "regression");
        assert!(!output.classification.retry);
        assert_eq!(output.classification.findings[0].kind, "median-regression");
    }

    #[test]
    fn a_move_driven_by_one_fixture_is_variance() {
        let output = build(
            &window(20, REGIME),
            &current([0.160, 0.100, 0.100, 0.100], 0.002),
        )
        .unwrap();
        assert_eq!(output.classification.kind_label(), "variance");
        assert!(output.classification.retry);
        // Geometric mean of 160/100/100/100 ms.
        let expected = 0.100 * 1.6f64.powf(0.25);
        assert!((output.classification.delta.unwrap() - (expected - 0.100)).abs() < 1e-9);
        assert!(output.classification.summary.contains(FIXTURES[0]));
    }

    #[test]
    fn a_noisy_run_is_variance_even_at_the_baseline_center() {
        let output = build(&window(20, REGIME), &current([0.100; 4], 0.040)).unwrap();
        assert_eq!(output.classification.kind_label(), "variance");
        assert!(output.classification.retry);
        assert_eq!(
            output.classification.findings[0].kind,
            "within-run-variance"
        );
    }

    #[test]
    fn the_aggregate_is_the_geometric_mean_of_fixture_medians() {
        let centers = [0.080, 0.090, 0.100, 0.300];
        let records: Vec<Record> = (0..10)
            .map(|index| journey_record(3000 + index, index + 1, REGIME, &centers, 0.001))
            .collect();
        let output = build(&records, &current(centers, 0.001)).unwrap();
        let expected = (0.080 * 0.090 * 0.100 * 0.300f64).powf(0.25);
        assert!((aggregate(&output).center - expected).abs() < 1e-9);
        assert_eq!(output.classification.kind_label(), "pass");
    }

    #[test]
    fn p95_is_recorded_not_gated() {
        let mut noisy_tail = current([0.100; 4], 0.002);
        for row in &mut noisy_tail.rows {
            let mut values = vec![0.100; 9];
            values.push(0.500);
            row.samples = Samples::from_values(values).unwrap();
        }
        let output = build(&window(20, REGIME), &noisy_tail).unwrap();
        assert_eq!(output.classification.kind_label(), "pass");
        let row = &output.record.median_baseline.as_ref().unwrap().rows[0];
        assert!(row.p95.unwrap() > row.center);
    }

    #[test]
    fn a_single_gated_row_series_classifies_without_a_fixture_driver() {
        fn launch_record(run_id: u64, minute: u64, center: f64) -> Record {
            let mut record = journey_record(run_id, minute, REGIME, &[center; 4], 0.002);
            record.suite = "launch".to_string();
            record.rows = vec![Row {
                test: "LaunchPerformanceTests/testLaunchPerformance()".to_string(),
                metric: "signpost".to_string(),
                arm: "launch".to_string(),
                fixture: "aggregate".to_string(),
                gated: true,
                samples: Samples::from_values(symmetric(center, 0.002)).unwrap(),
            }];
            record
        }
        let records: Vec<Record> = (0..20)
            .map(|index| launch_record(4000 + index, index + 1, 0.100))
            .collect();
        let output = build(&records, &launch_record(9998, 58, 0.150)).unwrap();
        assert_eq!(output.classification.kind_label(), "regression");
    }

    #[test]
    fn malformed_records_are_hard_errors_not_skips() {
        // A window row with no samples.
        let mut records = window(12, REGIME);
        records[0].rows[0].samples.values.clear();
        assert!(build(&records, &current([0.100; 4], 0.002)).is_err());

        // A different suite.
        let mut records = window(12, REGIME);
        records[0].suite = "stage".to_string();
        let error = build(&records, &current([0.100; 4], 0.002)).unwrap_err();
        assert!(error.contains("cannot baseline"), "{error}");

        // An unreadable schema.
        let mut records = window(12, REGIME);
        records[0].schema = 3;
        assert!(build(&records, &current([0.100; 4], 0.002)).is_err());
    }

    #[test]
    fn a_regime_mismatch_yields_an_empty_inconclusive_window() {
        let output = build(&window(20, OTHER_REGIME), &current([0.200; 4], 0.002)).unwrap();
        assert_eq!(output.classification.window_count, 0);
        assert_eq!(output.classification.kind_label(), "inconclusive");
        assert!(output.classification.delta.is_none());
    }

    #[test]
    fn the_report_prints_every_field_needed_to_audit_the_verdict() {
        assert_eq!(WINDOW_MIN, 10);
        let output = build(&window(20, REGIME), &current([0.130; 4], 0.002)).unwrap();
        let text = report(&output);
        for field in [
            "window_count=20",
            "regime_version=sha256:regime-a",
            "within_scale=",
            "between_scale=",
            "multiplier=",
            "effect_floor=",
            "threshold=",
            "delta=",
            "verdict=regression",
        ] {
            assert!(text.contains(field), "report missing {field}:\n{text}");
        }
    }
}
