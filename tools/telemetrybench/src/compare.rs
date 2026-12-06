//! Judge a record against the rolling baseline.
//!
//! `limit = max(baseline * factor, baseline + floor)`. A stage p95 row is
//! warning-only; every other row in the table gates. The Markdown table is
//! written before the process exits, including on failure.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::fs;
use std::path::Path;

use serde_json::Value;

use crate::result::{
    AGGREGATE, BaselineSeries, FRAME_COUNTERS, GATE_ARMS, HistoryRow, INTERACTION_KINDS, Record,
    STAGE_ARMS, geometric_mean,
};
use crate::stats::{change, limit, mad, median};

/// How many history rows a series keeps in `latest.json`.
const HISTORY_CAP: usize = 10;
/// How many recent rows feed the rolling median.
const MEDIAN_RUNS: usize = 5;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Gate,
    Record,
}

impl Mode {
    pub fn parse(raw: &str) -> Result<Self, String> {
        match raw {
            "gate" => Ok(Self::Gate),
            "record" => Ok(Self::Record),
            other => Err(format!("--mode must be gate or record, got {other}")),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Pass,
    Warn,
    Bootstrap,
    Regression,
    Rebaseline,
    Unstable,
    Insufficient,
    Accepted,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pass => "pass",
            Self::Warn => "warn",
            Self::Bootstrap => "bootstrap",
            Self::Regression => "regression",
            Self::Rebaseline => "rebaseline",
            Self::Unstable => "unstable",
            Self::Insufficient => "insufficient",
            Self::Accepted => "accepted",
        }
    }

    pub fn is_clean(self) -> bool {
        !matches!(self, Self::Unstable | Self::Insufficient)
    }

    pub fn exits_non_zero(self, mode: Mode) -> bool {
        match mode {
            Mode::Gate => !matches!(
                self,
                Self::Pass | Self::Warn | Self::Bootstrap | Self::Accepted
            ),
            Mode::Record => matches!(self, Self::Unstable | Self::Insufficient),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum RowStatus {
    Pass,
    Warn,
    Fail,
    Missing,
}

impl RowStatus {
    fn as_str(&self) -> &'static str {
        match self {
            Self::Pass => "pass",
            Self::Warn => "warn",
            Self::Fail => "fail",
            Self::Missing => "missing",
        }
    }
}

#[derive(Debug, Clone)]
struct Row {
    scope: String,
    metric: String,
    stat: String,
    baseline: Option<f64>,
    current: f64,
    delta: Option<f64>,
    limit: Option<f64>,
    gating: bool,
    status: RowStatus,
    /// Present on a frames-over-budget row: (baseline windows, current windows).
    windows: Option<(Option<usize>, usize)>,
}

#[derive(Debug, Clone)]
struct Threshold {
    factor: f64,
    floor: f64,
    gating: bool,
}

fn threshold(factor: f64, floor: f64, gating: bool) -> Threshold {
    Threshold {
        factor,
        floor,
        gating,
    }
}

/// The stage table from the parent issue. `read` has no row: it exists to prove
/// the probe drives the shipped path, not to gate a duplicate total.
fn stage_threshold(arm: &str, gating: bool) -> Option<(Threshold, Threshold)> {
    let ((p50_factor, p50_floor), (p95_factor, p95_floor)) = match arm {
        "extract" => ((1.40, 5.0), (1.60, 10.0)),
        "plan" => ((1.30, 1.0), (1.50, 2.0)),
        "invariant" => ((1.50, 0.1), (1.60, 0.3)),
        "sha256" => ((1.50, 0.05), (1.60, 0.1)),
        "save" => ((1.30, 1.0), (1.50, 2.0)),
        "seed" => ((1.40, 1.0), (1.50, 2.0)),
        "library" => ((1.50, 0.5), (1.50, 1.0)),
        "record" => ((1.25, 0.05), (1.50, 0.1)),
        "total" => ((1.35, 10.0), (1.50, 20.0)),
        _ => return None,
    };
    // Stage p95 is report-only until five clean baselines show a stable tail.
    Some((
        threshold(p50_factor, p50_floor, gating),
        threshold(p95_factor, p95_floor, false),
    ))
}

fn interaction_threshold(key: &str) -> Option<(Option<Threshold>, Option<Threshold>)> {
    let pair = match key {
        "play.tapToState" => (Some((1.25, 5.0)), Some((1.40, 10.0))),
        "pause.tapToState" => (Some((1.25, 5.0)), Some((1.40, 10.0))),
        "tap.tapToState" => (Some((1.20, 2.0)), Some((1.30, 4.0))),
        "tap.longestGap" => (None, Some((1.50, 16.7))),
        "scrub.commit" => (Some((1.25, 2.0)), Some((1.40, 5.0))),
        "scrub.longestGap" => (None, Some((1.50, 16.7))),
        "lookup.resolveHit" => (Some((1.75, 2.0)), Some((2.00, 5.0))),
        "lookup.resolveMiss" => (Some((1.75, 2.0)), Some((2.00, 5.0))),
        "lookup.present" => (Some((1.25, 5.0)), Some((1.40, 10.0))),
        "lookup.resume" => (Some((1.25, 5.0)), Some((1.40, 10.0))),
        _ => return None,
    };
    let gating = key == "lookup.present";
    Some((
        pair.0
            .map(|(factor, floor)| threshold(factor, floor, gating)),
        pair.1
            .map(|(factor, floor)| threshold(factor, floor, false)),
    ))
}

fn launch_threshold(key: &str) -> Option<(Threshold, Threshold)> {
    match key {
        "first_frame" => Some((threshold(1.40, 10.0, true), threshold(1.30, 20.0, false))),
        _ => None,
    }
}

fn optional_frame_series(key: &str) -> bool {
    matches!(
        key,
        "tap.tapToState" | "tap.longestGap" | "scrub.longestGap"
    )
}

const INTERACTION_ORDER: [&str; 10] = [
    "play.tapToState",
    "pause.tapToState",
    "tap.tapToState",
    "tap.longestGap",
    "scrub.commit",
    "scrub.longestGap",
    "lookup.resolveHit",
    "lookup.resolveMiss",
    "lookup.present",
    "lookup.resume",
];

#[derive(Debug, Default)]
pub struct Accepted {
    pub head_sha: String,
    pub status: String,
    pub reason: String,
    pub accepted_by: String,
}

pub fn load_accepted(path: &Path) -> Result<Option<Accepted>, String> {
    if !path.exists() {
        return Ok(None);
    }
    let text =
        fs::read_to_string(path).map_err(|error| format!("read {}: {error}", path.display()))?;
    let value: Value = serde_json::from_str(&text)
        .map_err(|error| format!("parse {}: {error}", path.display()))?;
    let head_sha = value
        .get("head_sha")
        .and_then(Value::as_str)
        .ok_or_else(|| format!("{}: accepted record has no head_sha", path.display()))?
        .to_string();
    Ok(Some(Accepted {
        head_sha,
        status: value
            .get("status")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        reason: value
            .get("reason")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        accepted_by: value
            .get("accepted_by")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
    }))
}

#[derive(Debug)]
pub struct Outcome {
    /// What the Markdown table and the exit code report.
    pub status: Status,
    /// The failure class before an acceptance was applied. `--result-out`
    /// keeps this so an accept verifier still sees `regression`/`rebaseline`.
    pub record_status: Status,
    rows: Vec<Row>,
    pub note: String,
}

impl Outcome {
    fn new(status: Status, rows: Vec<Row>, note: String) -> Self {
        Self {
            status,
            record_status: status,
            rows,
            note,
        }
    }
}

/// Aggregate rows landed after the per-article rows, so a pointer written
/// before a full aggregate window existed can gate on fewer runs than the
/// articles it summarizes. Derive the missing aggregate from the per-article
/// baselines until the next record backfills its history.
fn effective_baseline(baseline: &Record) -> BTreeMap<String, BTreeMap<String, BaselineSeries>> {
    let mut series = baseline.baseline.clone();
    let Some(aggregate) = series.get(AGGREGATE) else {
        return series;
    };
    let short = aggregate.is_empty() || aggregate.values().any(|stat| stat.runs < MEDIAN_RUNS);
    if !short {
        return series;
    }

    let mut history = baseline.history.clone();
    backfill_aggregate_history(&mut history);
    let mut rows: BTreeMap<String, Vec<&HistoryRow>> = BTreeMap::new();
    for row in &history {
        if row.scope == "stage" && row.article.as_deref() == Some(AGGREGATE) {
            rows.entry(row.arm.clone()).or_default().push(row);
        }
    }
    let mut derived = BTreeMap::new();
    for (arm, values) in rows {
        let tail: Vec<&HistoryRow> = values
            .iter()
            .rev()
            .take(MEDIAN_RUNS)
            .rev()
            .copied()
            .collect();
        if tail.len() < MEDIAN_RUNS {
            continue;
        }
        let p50s: Vec<f64> = tail.iter().map(|row| row.p50).collect();
        let p95s: Vec<f64> = tail.iter().map(|row| row.p95).collect();
        derived.insert(
            arm,
            BaselineSeries {
                p50: median(&p50s),
                p95: median(&p95s),
                runs: tail.len(),
                mad_p50: mad(&p50s),
            },
        );
    }

    for arm in STAGE_ARMS.iter().copied().chain(["total"]) {
        if derived.contains_key(arm) {
            continue;
        }
        let stats: Vec<&BaselineSeries> = series
            .iter()
            .filter(|(article, _)| article.as_str() != AGGREGATE)
            .filter_map(|(_, arms)| arms.get(arm))
            .collect();
        if stats.len() < 2 {
            continue;
        }
        let runs = stats.iter().map(|stat| stat.runs).min().unwrap_or(0);
        if runs < MEDIAN_RUNS {
            continue;
        }
        derived.insert(
            arm.to_string(),
            BaselineSeries {
                p50: geometric_mean(stats.iter().map(|stat| stat.p50)),
                p95: geometric_mean(stats.iter().map(|stat| stat.p95)),
                runs,
                mad_p50: 0.0,
            },
        );
    }

    if !derived.is_empty() {
        series
            .entry(AGGREGATE.to_string())
            .or_default()
            .extend(derived);
    }
    series
}

pub fn judge(current: &Record, baseline: Option<&Record>, accepted: Option<&Accepted>) -> Outcome {
    let Some(baseline) = baseline else {
        return Outcome::new(
            Status::Bootstrap,
            Vec::new(),
            "no baseline was found; main will record one".to_string(),
        );
    };

    let baseline_series = effective_baseline(baseline);
    let context = context_changes(baseline, current);
    let mut rows = Vec::new();
    let mut compared = 0usize;
    let mut added: BTreeSet<String> = BTreeSet::new();
    let mut removed: BTreeSet<String> = BTreeSet::new();
    let mut warn_ratio = false;
    let mut warned = false;
    let mut metric_warned = false;
    let mut frames_warning = false;
    let mut frames_note: Option<String> = None;
    let mut failed = false;

    for (article, entry) in ordered_articles(current) {
        let aggregate = article.as_str() == AGGREGATE;
        for arm in STAGE_ARMS.iter().copied().chain(["total"]) {
            let Some(stat) = entry.arms.get(arm) else {
                continue;
            };
            let gating = aggregate && GATE_ARMS.contains(&arm);
            let Some((p50, p95)) = stage_threshold(arm, gating) else {
                continue;
            };
            let base = baseline_series.get(article).and_then(|arms| arms.get(arm));
            if base.is_none() && !aggregate {
                added.insert(format!("{article}/{arm}"));
            }
            for (name, threshold, value) in [("p50", p50, stat.p50), ("p95", p95, stat.p95)] {
                if base.is_some() && threshold.gating {
                    compared += 1;
                }
                let row = build_row(
                    article,
                    arm,
                    name,
                    Some(value),
                    base,
                    Some(threshold),
                    row_stability(stat, &mut warn_ratio),
                );
                if row.status == RowStatus::Fail {
                    failed = true;
                }
                if row.status == RowStatus::Warn {
                    warned = true;
                    metric_warned = true;
                }
                rows.push(row);
            }
        }
    }

    for key in INTERACTION_ORDER {
        let Some(stat) = current.interactions.get(key) else {
            continue;
        };
        let Some((p50, p95)) = interaction_threshold(key) else {
            continue;
        };
        let base = baseline_series
            .get("interactions")
            .and_then(|series| series.get(key));
        if base.is_none() && optional_frame_series(key) {
            warned = true;
            frames_warning = true;
            frames_note.get_or_insert_with(|| {
                "the baseline has no display-link frames; frame rows are not compared".to_string()
            });
            continue;
        }
        if base.is_none() {
            added.insert(format!("interactions/{key}"));
        }
        for (name, threshold, value) in [("p50", p50, stat.p50), ("p95", p95, stat.p95)] {
            let Some(threshold) = threshold else {
                continue;
            };
            if base.is_some() && threshold.gating {
                compared += 1;
            }
            let row = build_row(
                "interactions",
                key,
                name,
                Some(value),
                base,
                Some(threshold),
                row_stability(stat, &mut warn_ratio),
            );
            if row.status == RowStatus::Fail {
                failed = true;
            }
            if row.status == RowStatus::Warn {
                warned = true;
                metric_warned = true;
            }
            rows.push(row);
        }
    }

    for (key, stat) in &current.launch {
        let Some((p50, p95)) = launch_threshold(key) else {
            continue;
        };
        let base = baseline_series
            .get("launch")
            .and_then(|series| series.get(key));
        if base.is_none() {
            added.insert(format!("launch/{key}"));
        }
        for (name, threshold, value) in [("p50", p50, stat.p50), ("p95", p95, stat.p95)] {
            if base.is_some() && threshold.gating {
                compared += 1;
            }
            let row = build_row(
                "launch",
                key,
                name,
                Some(value),
                base,
                Some(threshold),
                row_stability(stat, &mut warn_ratio),
            );
            if row.status == RowStatus::Fail {
                failed = true;
            }
            if row.status == RowStatus::Warn {
                warned = true;
                metric_warned = true;
            }
            rows.push(row);
        }
    }

    for key in FRAME_COUNTERS {
        let Some(counter) = current.counters.get(key) else {
            continue;
        };
        let base = baseline.counters.get(key);
        // Frame counters stay reference. Their window count is too small and
        // their run-to-run spread too wide for a relative limit to decide a
        // pass. The rows still show the count and the movement.
        let mut row = Row {
            scope: "interactions".to_string(),
            metric: key.to_string(),
            stat: "over budget".to_string(),
            baseline: base.map(|base| base.over as f64),
            current: counter.over as f64,
            delta: base.map(|base| change(base.over as f64, counter.over as f64)),
            limit: None,
            gating: false,
            status: RowStatus::Pass,
            windows: Some((base.map(|base| base.n), counter.n)),
        };
        if let Some(base) = base {
            let limit = (base.over as f64 * 1.5).max(base.over as f64 + 3.0);
            row.limit = Some(limit);
            row.status =
                if counter.over as f64 > limit || row.delta.is_some_and(|delta| delta > 10.0) {
                    RowStatus::Warn
                } else {
                    RowStatus::Pass
                };
        }
        if row.status == RowStatus::Fail {
            failed = true;
        }
        if row.status == RowStatus::Warn {
            warned = true;
        }
        rows.push(row);
    }

    // A series that the baseline has and the current record does not is a
    // benchmark-set loss. Per-article arms need this walk; the union in
    // `sets.arms` cannot see one article losing an arm.
    for (article, series) in &baseline_series {
        if article == "interactions" || article == "launch" || article == AGGREGATE {
            continue;
        }
        for (arm, base) in series {
            let Some((p50, _)) = stage_threshold(arm, false) else {
                continue;
            };
            if current
                .metrics
                .get(article)
                .is_some_and(|entry| entry.arms.contains_key(arm))
            {
                continue;
            }
            removed.insert(format!("{article}/{arm}"));
            let mut row = build_row(article, arm, "p50", None, Some(base), Some(p50), None);
            row.status = RowStatus::Missing;
            rows.push(row);
        }
    }
    if let Some(series) = baseline_series.get("interactions") {
        for (key, base) in series {
            if current.interactions.contains_key(key) {
                continue;
            }
            if optional_frame_series(key) {
                warned = true;
                frames_warning = true;
                frames_note.get_or_insert_with(|| {
                    "the runner emitted no display-link frames; optional frame rows are missing"
                        .to_string()
                });
                continue;
            }
            let Some((p50, _)) = interaction_threshold(key) else {
                continue;
            };
            let Some(threshold) = p50 else {
                continue;
            };
            removed.insert(format!("interactions/{key}"));
            let mut row = build_row(
                "interactions",
                key,
                "p50",
                None,
                Some(base),
                Some(threshold),
                None,
            );
            row.status = RowStatus::Missing;
            rows.push(row);
        }
    }
    if let Some(series) = baseline_series.get("launch") {
        for (key, base) in series {
            if current.launch.contains_key(key) {
                continue;
            }
            let Some((p50, _)) = launch_threshold(key) else {
                continue;
            };
            removed.insert(format!("launch/{key}"));
            let mut row = build_row("launch", key, "p50", None, Some(base), Some(p50), None);
            row.status = RowStatus::Missing;
            rows.push(row);
        }
    }
    if baseline.frames != current.frames {
        warned = true;
        frames_warning = true;
        frames_note.get_or_insert_with(|| {
            format!(
                "frame coverage changed (baseline {}, current {})",
                baseline.frames, current.frames
            )
        });
    }

    let fingerprints_changed = current.fingerprints != baseline.fingerprints;
    let unstable = gate_unstable(current);
    let insufficient = insufficient_reason(current);

    let mut status = if let Some(reason) = insufficient {
        return Outcome::new(Status::Insufficient, rows, reason);
    } else if unstable {
        Status::Unstable
    } else if compared == 0 {
        Status::Rebaseline
    } else if failed {
        Status::Regression
    } else if warn_ratio || warned {
        if warn_ratio {
            metric_warned = true;
        }
        Status::Warn
    } else if !context.is_empty() {
        Status::Warn
    } else {
        Status::Pass
    };

    let mut parts: Vec<String> = Vec::new();
    if status == Status::Rebaseline {
        parts.push(
            "no gating series overlapped the baseline; re-baseline or comment /benchmark accept <reason>"
                .to_string(),
        );
    } else if status == Status::Unstable {
        parts.push(unstable_note(current));
    } else if status == Status::Regression {
        parts.push(regression_note(&rows));
    } else if status == Status::Warn {
        if metric_warned {
            parts.push("a metric is above 10% of the baseline but under its limit".to_string());
        }
        if frames_warning {
            parts.push(
                frames_note.unwrap_or_else(|| "display-link frame coverage changed".to_string()),
            );
        }
    }
    if !context.is_empty() {
        parts.push(format!(
            "measurement context changed: {}",
            context.join("; ")
        ));
    }
    if fingerprints_changed {
        parts.push(
            "the benchmark fingerprint changed; overlapping series were still compared".to_string(),
        );
    }
    if let Some(coverage) = coverage_note(&added, &removed) {
        parts.push(coverage);
    }
    let mut note = parts.join("; ");

    let record_status = status;
    if let Some(accepted) = accepted
        && accepted.head_sha == current.head_sha
        && accepted.status == status.as_str()
        && matches!(status, Status::Regression | Status::Rebaseline)
    {
        status = Status::Accepted;
        let who = if accepted.accepted_by.is_empty() {
            "an accepted record".to_string()
        } else {
            accepted.accepted_by.clone()
        };
        let reason = if accepted.reason.is_empty() {
            String::new()
        } else {
            format!(": {}", accepted.reason)
        };
        note = format!("accepted by {who} for {}{reason}", accepted.head_sha);
    }

    let mut outcome = Outcome::new(status, rows, note);
    outcome.record_status = record_status;
    outcome
}

fn row_stability(stat: &crate::stats::StatBlock, warn_ratio: &mut bool) -> Option<RowStatus> {
    if stat.unstable {
        return None;
    }
    if stat.p50 >= crate::stats::MAD_FLOOR_MS && stat.mad_p50 / stat.p50 > 0.25 {
        *warn_ratio = true;
        return Some(RowStatus::Warn);
    }
    None
}

fn build_row(
    scope: &str,
    metric: &str,
    stat_name: &str,
    current: Option<f64>,
    baseline: Option<&BaselineSeries>,
    threshold: Option<Threshold>,
    stability: Option<RowStatus>,
) -> Row {
    let Some(current) = current else {
        return Row {
            scope: scope.to_string(),
            metric: metric.to_string(),
            stat: stat_name.to_string(),
            baseline: baseline.map(|series| series.p50),
            current: 0.0,
            delta: None,
            limit: None,
            gating: threshold
                .as_ref()
                .map(|threshold| threshold.gating)
                .unwrap_or(false),
            status: RowStatus::Missing,
            windows: None,
        };
    };
    let Some(baseline) = baseline else {
        let gating = threshold
            .as_ref()
            .map(|threshold| threshold.gating)
            .unwrap_or(false);
        return Row {
            scope: scope.to_string(),
            metric: metric.to_string(),
            stat: stat_name.to_string(),
            baseline: None,
            current,
            delta: None,
            limit: threshold.map(|threshold| limit(0.0, threshold.factor, threshold.floor)),
            gating,
            status: RowStatus::Missing,
            windows: None,
        };
    };
    let base_value = if stat_name == "p95" {
        baseline.p95
    } else {
        baseline.p50
    };
    let Some(threshold) = threshold else {
        return Row {
            scope: scope.to_string(),
            metric: metric.to_string(),
            stat: stat_name.to_string(),
            baseline: Some(base_value),
            current,
            delta: Some(change(base_value, current)),
            limit: None,
            gating: false,
            status: RowStatus::Pass,
            windows: None,
        };
    };
    let limit = limit(base_value, threshold.factor, threshold.floor);
    let delta = change(base_value, current);
    let mut status = if current > limit {
        if threshold.gating {
            RowStatus::Fail
        } else {
            RowStatus::Warn
        }
    } else if delta > 10.0 {
        RowStatus::Warn
    } else {
        RowStatus::Pass
    };
    if stability == Some(RowStatus::Warn) && status == RowStatus::Pass {
        status = RowStatus::Warn;
    }
    Row {
        scope: scope.to_string(),
        metric: metric.to_string(),
        stat: stat_name.to_string(),
        baseline: Some(base_value),
        current,
        delta: Some(delta),
        limit: Some(limit),
        gating: threshold.gating,
        status,
        windows: None,
    }
}

fn ordered_articles(record: &Record) -> Vec<(&String, &crate::result::ArticleMetrics)> {
    let mut out = Vec::new();
    for label in &record.config.corpus {
        if let Some(article) = record.metrics.get_key_value(label) {
            out.push(article);
        }
    }
    for article in &record.metrics {
        if !record.config.corpus.contains(article.0) {
            out.push(article);
        }
    }
    out
}

fn insufficient_reason(record: &Record) -> Option<String> {
    for (article, entry) in &record.metrics {
        if article == AGGREGATE {
            continue;
        }
        for (arm, stat) in &entry.arms {
            if stat.n < record.config.stage_samples {
                return Some(format!(
                    "only {} {article}/{arm} samples ran; {} required",
                    stat.n, record.config.stage_samples
                ));
            }
        }
    }
    if !record.interactions.is_empty() {
        for kind in INTERACTION_KINDS {
            let Some(stat) = record.interactions.get(kind) else {
                return Some(format!("no {kind} interaction samples ran"));
            };
            if stat.n < record.config.interaction_samples {
                return Some(format!(
                    "only {} {kind} samples ran; {} required",
                    stat.n, record.config.interaction_samples
                ));
            }
        }
        for kind in ["lookup.present", "lookup.resume"] {
            if !record.interactions.contains_key(kind) {
                return Some(format!("no {kind} samples ran"));
            }
        }
    }
    if !record.launch.is_empty() {
        let Some(stat) = record.launch.get("first_frame") else {
            return Some("no launch.first_frame samples ran".to_string());
        };
        if stat.n < record.config.launch_samples {
            return Some(format!(
                "only {} launch samples ran; {} required",
                stat.n, record.config.launch_samples
            ));
        }
    }
    if record.frames != "missing" && !record.interactions.is_empty() {
        let frame_series = ["tap.tapToState", "tap.longestGap", "scrub.longestGap"];
        if record.frames == "present" {
            for key in frame_series {
                if !record.interactions.contains_key(key) {
                    return Some(format!("no {key} samples ran"));
                }
            }
        }
        for key in frame_series {
            if let Some(stat) = record.interactions.get(key)
                && stat.n < record.config.interaction_samples
            {
                return Some(format!(
                    "only {} {key} samples ran; {} required",
                    stat.n, record.config.interaction_samples
                ));
            }
        }
    }
    None
}

/// Describe how the measurement context differs from the baseline. A difference
/// is a note, not an incompatibility: the numbers are still compared, and a
/// regression under a changed context is flagged for investigation.
fn context_changes(baseline: &Record, current: &Record) -> Vec<String> {
    let pairs = [
        (
            "runner image",
            &baseline.runner.image,
            &current.runner.image,
        ),
        ("runner OS", &baseline.runner.os, &current.runner.os),
        ("runner arch", &baseline.runner.arch, &current.runner.arch),
        (
            "hardware model",
            &baseline.runner.hw_model,
            &current.runner.hw_model,
        ),
        ("Xcode", &baseline.runner.xcode, &current.runner.xcode),
        (
            "stage build",
            &baseline.config.stage_build,
            &current.config.stage_build,
        ),
        (
            "launch build",
            &baseline.config.launch_build,
            &current.config.launch_build,
        ),
        (
            "interaction text",
            &baseline.config.interaction_text,
            &current.config.interaction_text,
        ),
        ("voice", &baseline.config.voice, &current.config.voice),
    ];
    let mut changes = Vec::new();
    for (label, left, right) in pairs {
        if left != right {
            changes.push(format!("{label}: {left} -> {right}"));
        }
    }
    let left_counts = (
        baseline.config.stage_samples,
        baseline.config.stage_warmups,
        baseline.config.interaction_samples,
        baseline.config.interaction_warmups,
        baseline.config.launch_samples,
        baseline.config.launch_warmups,
    );
    let right_counts = (
        current.config.stage_samples,
        current.config.stage_warmups,
        current.config.interaction_samples,
        current.config.interaction_warmups,
        current.config.launch_samples,
        current.config.launch_warmups,
    );
    if left_counts != right_counts {
        let text = |counts: &(usize, usize, usize, usize, usize, usize)| {
            format!(
                "stage {}/{}, interactions {}/{}, launch {}/{}",
                counts.0, counts.1, counts.2, counts.3, counts.4, counts.5
            )
        };
        changes.push(format!(
            "sample counts: {} -> {}",
            text(&left_counts),
            text(&right_counts)
        ));
    }
    if baseline.config.corpus != current.config.corpus {
        changes.push(format!(
            "corpus: {} -> {}",
            baseline.config.corpus.join(","),
            current.config.corpus.join(",")
        ));
    }
    changes
}

fn coverage_note(added: &BTreeSet<String>, removed: &BTreeSet<String>) -> Option<String> {
    let mut parts = Vec::new();
    if !added.is_empty() {
        parts.push(format!(
            "new series with no baseline: {}",
            added.iter().cloned().collect::<Vec<_>>().join(", ")
        ));
    }
    if !removed.is_empty() {
        parts.push(format!(
            "series missing from this run (baseline kept): {}",
            removed.iter().cloned().collect::<Vec<_>>().join(", ")
        ));
    }
    if parts.is_empty() {
        None
    } else {
        Some(format!("coverage changed: {}", parts.join("; ")))
    }
}

/// Only a gate row can make a run unstable. The aggregate carries the OR of
/// its contributing article stats, so a stage arm is unstable exactly when one
/// of its four articles is.
fn gate_unstable(record: &Record) -> bool {
    let stage = record.metrics.get(AGGREGATE).is_some_and(|entry| {
        GATE_ARMS
            .iter()
            .any(|arm| entry.arms.get(*arm).is_some_and(|stat| stat.unstable))
    });
    // The visible mark is the gate. The resolve rows stay reference, so a
    // cross-check disagreement there is diagnostic only.
    let interactions = record
        .interactions
        .get("lookup.present")
        .is_some_and(|stat| stat.unstable);
    let launch = record
        .launch
        .get("first_frame")
        .is_some_and(|stat| stat.unstable);
    stage || interactions || launch
}

fn mad_ratio(stat: &crate::stats::StatBlock) -> f64 {
    if stat.p50 > 0.0 {
        stat.mad_p50 / stat.p50
    } else {
        0.0
    }
}

fn unstable_note(record: &Record) -> String {
    if let Some(entry) = record.metrics.get(AGGREGATE) {
        for arm in GATE_ARMS {
            if let Some(stat) = entry.arms.get(arm).filter(|stat| stat.unstable) {
                return format!("{AGGREGATE} {arm} MAD/p50 {:.2}", mad_ratio(stat));
            }
        }
    }
    if let Some(stat) = record
        .interactions
        .get("lookup.present")
        .filter(|stat| stat.unstable)
    {
        return format!("lookup.present MAD/p50 {:.2}", mad_ratio(stat));
    }
    if let Some(stat) = record
        .launch
        .get("first_frame")
        .filter(|stat| stat.unstable)
    {
        if mad_ratio(stat) > 0.5 {
            return format!("first_frame MAD/p50 {:.2}", mad_ratio(stat));
        }
        return "first_frame is unstable".to_string();
    }
    "a gate series is unstable".to_string()
}

fn regression_note(rows: &[Row]) -> String {
    let failures: Vec<&Row> = rows
        .iter()
        .filter(|row| row.status == RowStatus::Fail)
        .collect();
    let Some(first) = failures.first() else {
        return "a gated statistic is over its limit".to_string();
    };
    format!(
        "{} {} {} {} vs baseline {} (limit {}){}",
        first.scope,
        first.metric,
        first.stat,
        fmt_ms(first.current),
        fmt_ms(first.baseline.unwrap_or(0.0)),
        fmt_ms(first.limit.unwrap_or(0.0)),
        if failures.len() > 1 {
            format!(" and {} more", failures.len() - 1)
        } else {
            String::new()
        }
    )
}

pub fn markdown(outcome: &Outcome, mode: Mode, current: &Record) -> String {
    let mut text = String::new();
    let _ = writeln!(
        text,
        "| Scope | Metric | Stat | Baseline | Current | Delta | Limit | Status |"
    );
    let _ = writeln!(text, "|---|---|---:|---:|---:|---:|---:|---:|");
    if outcome.status == Status::Bootstrap {
        let _ = writeln!(text, "| - | bootstrap | - | - | - | - | - | bootstrap |");
    } else {
        for row in &outcome.rows {
            let (baseline, current, limit) = if let Some((baseline_n, current_n)) = row.windows {
                (
                    row.baseline
                        .map(|over| fmt_counter(over, baseline_n))
                        .unwrap_or_else(|| "-".to_string()),
                    fmt_counter(row.current, Some(current_n)),
                    row.limit
                        .map(|limit| format!("{}", limit as usize))
                        .unwrap_or_else(|| "-".to_string()),
                )
            } else {
                (
                    row.baseline.map(fmt_ms).unwrap_or_else(|| "-".to_string()),
                    fmt_ms(row.current),
                    row.limit.map(fmt_ms).unwrap_or_else(|| "-".to_string()),
                )
            };
            let _ = writeln!(
                text,
                "| {} | {} | {} | {} | {} | {} | {} | {} |",
                row.scope,
                row.metric,
                row.stat,
                baseline,
                current,
                row.delta.map(fmt_delta).unwrap_or_else(|| "-".to_string()),
                limit,
                row.status.as_str()
            );
        }
    }
    let _ = writeln!(text);
    let _ = writeln!(
        text,
        "**Status:** `{}` ({} mode, head `{}`)",
        outcome.status.as_str(),
        match mode {
            Mode::Gate => "gate",
            Mode::Record => "record",
        },
        current.head_sha
    );
    if !outcome.note.is_empty() {
        let _ = writeln!(text, "{}", outcome.note);
    }
    text
}

/// The posted summary. `markdown` stays the durable full-table artifact; this
/// leads with the verdict and keeps the full stage and app tables collapsed.
pub fn summary_markdown(outcome: &Outcome, mode: Mode, current: &Record) -> String {
    let mut text = String::new();
    let _ = writeln!(text, "## Benchmark verdict");
    let _ = writeln!(text);
    let _ = writeln!(
        text,
        "**Status:** `{}` ({} mode, head `{}`)",
        outcome.status.as_str(),
        mode_name(mode),
        current.head_sha
    );
    if !outcome.note.is_empty() {
        let _ = writeln!(text);
        let _ = writeln!(text, "{}", outcome.note);
    }

    let _ = writeln!(text);
    let _ = writeln!(text, "### Gating warnings and failures");
    let _ = writeln!(text);
    let flagged: Vec<&Row> = outcome
        .rows
        .iter()
        .filter(|row| {
            row.status == RowStatus::Fail || (row.gating && row.status == RowStatus::Warn)
        })
        .collect();
    let reference_warns = outcome
        .rows
        .iter()
        .filter(|row| !row.gating && row.status == RowStatus::Warn)
        .count();
    if flagged.is_empty() {
        let _ = writeln!(text, "_No gating rows outside their limits._");
    } else {
        for row in flagged {
            let _ = writeln!(text, "{}", warning_bullet(row));
        }
    }
    if reference_warns > 0 {
        let _ = writeln!(text);
        let _ = writeln!(
            text,
            "_{reference_warns} reference rows are above 10% of the baseline; see the collapsed detail._"
        );
    }

    let _ = writeln!(text);
    let _ = writeln!(text, "### Gating metrics");
    let _ = writeln!(text);
    let gating: Vec<&Row> = outcome.rows.iter().filter(|row| row.gating).collect();
    let bootstrap = outcome.status == Status::Bootstrap;
    if bootstrap {
        let _ = writeln!(
            text,
            "_Bootstrap: no baseline, so the current measurements are shown in the details below._"
        );
    } else if gating.is_empty() {
        let _ = writeln!(text, "_No gating rows in this comparison._");
    } else {
        write_row_table(&mut text, &gating);
    }

    let (stage, app): (Vec<&Row>, Vec<&Row>) = outcome
        .rows
        .iter()
        .partition(|row| !is_app_scope(&row.scope));

    let _ = writeln!(text);
    if bootstrap {
        write_current_detail(&mut text, "Stage metrics (current only)", true, current);
        let _ = writeln!(text);
        write_current_detail(&mut text, "App metrics (current only)", false, current);
    } else {
        write_row_detail(&mut text, "Stage metrics", &stage);
        let _ = writeln!(text);
        write_row_detail(&mut text, "App metrics", &app);
    }
    text
}

fn mode_name(mode: Mode) -> &'static str {
    match mode {
        Mode::Gate => "gate",
        Mode::Record => "record",
    }
}

fn is_app_scope(scope: &str) -> bool {
    scope == "interactions" || scope == "launch"
}

fn warning_bullet(row: &Row) -> String {
    format!(
        "- **{}** — scope `{}` · metric `{}` · stat `{}` · baseline {} · current {} · delta {} · limit {}",
        row.status.as_str(),
        row.scope,
        row.metric,
        row.stat,
        fmt_row_baseline(row),
        fmt_row_current(row),
        row.delta.map(fmt_delta).unwrap_or_else(|| "-".to_string()),
        fmt_row_limit(row),
    )
}

fn fmt_optional_ms(value: Option<f64>) -> String {
    value.map(fmt_ms).unwrap_or_else(|| "-".to_string())
}

fn fmt_row_baseline(row: &Row) -> String {
    match row.windows {
        Some((baseline_windows, _)) => row
            .baseline
            .map(|over| fmt_counter(over, baseline_windows))
            .unwrap_or_else(|| "-".to_string()),
        None => fmt_optional_ms(row.baseline),
    }
}

fn fmt_row_current(row: &Row) -> String {
    match row.windows {
        Some((_, current_windows)) => fmt_counter(row.current, Some(current_windows)),
        None => fmt_ms(row.current),
    }
}

fn fmt_row_limit(row: &Row) -> String {
    match row.windows {
        Some(_) => row
            .limit
            .map(|limit| format!("{}", limit as usize))
            .unwrap_or_else(|| "-".to_string()),
        None => fmt_optional_ms(row.limit),
    }
}

fn write_row_table(text: &mut String, rows: &[&Row]) {
    let _ = writeln!(
        text,
        "| Scope | Metric | Stat | Baseline | Current | Delta | Limit | Status |"
    );
    let _ = writeln!(text, "|---|---|---|---:|---:|---:|---:|---|");
    for row in rows {
        let _ = writeln!(
            text,
            "| {} | {} | {} | {} | {} | {} | {} | {} |",
            row.scope,
            row.metric,
            row.stat,
            fmt_row_baseline(row),
            fmt_row_current(row),
            row.delta.map(fmt_delta).unwrap_or_else(|| "-".to_string()),
            fmt_row_limit(row),
            row.status.as_str()
        );
    }
}

fn write_row_detail(text: &mut String, label: &str, rows: &[&Row]) {
    let _ = writeln!(text, "<details>");
    let _ = writeln!(text, "<summary>{label} ({} rows)</summary>", rows.len());
    let _ = writeln!(text);
    if rows.is_empty() {
        let _ = writeln!(text, "_No rows._");
    } else {
        write_row_table(text, rows);
    }
    let _ = writeln!(text);
    let _ = writeln!(text, "</details>");
}

fn write_current_detail(text: &mut String, label: &str, stage: bool, current: &Record) {
    let _ = writeln!(text, "<details>");
    let _ = writeln!(text, "<summary>{label}</summary>");
    let _ = writeln!(text);
    let has_rows = if stage {
        current.metrics.values().any(|entry| !entry.arms.is_empty())
    } else {
        !current.interactions.is_empty() || !current.launch.is_empty()
    };
    if has_rows {
        let _ = writeln!(text, "| Scope | Metric | Stat | Current |");
        let _ = writeln!(text, "|---|---|---:|---:|");
    } else {
        let _ = writeln!(text, "_No rows._");
    }
    if stage {
        for (article, entry) in ordered_articles(current) {
            for (arm, stat) in &entry.arms {
                let _ = writeln!(text, "| {article} | {arm} | p50 | {} |", fmt_ms(stat.p50));
                let _ = writeln!(text, "| {article} | {arm} | p95 | {} |", fmt_ms(stat.p95));
            }
        }
    } else {
        for (key, stat) in &current.interactions {
            let _ = writeln!(
                text,
                "| interactions | {key} | p50 | {} |",
                fmt_ms(stat.p50)
            );
            let _ = writeln!(
                text,
                "| interactions | {key} | p95 | {} |",
                fmt_ms(stat.p95)
            );
        }
        for (key, stat) in &current.launch {
            let _ = writeln!(text, "| launch | {key} | p50 | {} |", fmt_ms(stat.p50));
            let _ = writeln!(text, "| launch | {key} | p95 | {} |", fmt_ms(stat.p95));
        }
        for (key, counter) in &current.counters {
            let _ = writeln!(
                text,
                "| counters | {key} | over | {} |",
                fmt_counter(counter.over as f64, Some(counter.n))
            );
        }
    }
    let _ = writeln!(text);
    let _ = writeln!(text, "</details>");
}

fn fmt_counter(over: f64, n: Option<usize>) -> String {
    match n {
        Some(n) => format!("{} / {n}", over as usize),
        None => format!("{}", over as usize),
    }
}

fn fmt_ms(value: f64) -> String {
    if value < 1.0 {
        format!("{value:.3} ms")
    } else if value < 10.0 {
        format!("{value:.2} ms")
    } else {
        format!("{value:.1} ms")
    }
}

fn fmt_delta(value: f64) -> String {
    format!("{value:+.1}%")
}

/// Append the current run to history and recompute the rolling medians.
pub fn latest_after(current: &Record, prior: Option<&Record>, append: bool) -> Record {
    let mut latest = current.clone();
    let mut history = if append {
        prior
            .map(|record| record.history.clone())
            .unwrap_or_default()
    } else {
        Vec::new()
    };
    let commit = current.head_sha.clone();
    // A rerun of the same commit replaces its rows; it is one run, not two.
    history.retain(|row| row.commit != commit);
    for (article, entry) in &current.metrics {
        for (arm, stat) in &entry.arms {
            history.push(HistoryRow {
                commit: commit.clone(),
                scope: "stage".to_string(),
                article: Some(article.clone()),
                arm: arm.clone(),
                p50: stat.p50,
                p95: stat.p95,
            });
        }
    }
    for (series, stat) in &current.interactions {
        history.push(HistoryRow {
            commit: commit.clone(),
            scope: "interactions".to_string(),
            article: None,
            arm: series.clone(),
            p50: stat.p50,
            p95: stat.p95,
        });
    }
    for (series, stat) in &current.launch {
        history.push(HistoryRow {
            commit: commit.clone(),
            scope: "launch".to_string(),
            article: None,
            arm: series.clone(),
            p50: stat.p50,
            p95: stat.p95,
        });
    }
    backfill_aggregate_history(&mut history);
    history = cap_history(history);

    let mut baseline = prior
        .map(|record| record.baseline.clone())
        .unwrap_or_default();
    let mut groups: BTreeMap<(String, Option<String>, String), Vec<&HistoryRow>> = BTreeMap::new();
    for row in &history {
        groups
            .entry((row.scope.clone(), row.article.clone(), row.arm.clone()))
            .or_default()
            .push(row);
    }
    for ((scope, article, arm), rows) in groups {
        let tail: Vec<&HistoryRow> = rows.iter().rev().take(MEDIAN_RUNS).rev().copied().collect();
        let p50s: Vec<f64> = tail.iter().map(|row| row.p50).collect();
        let p95s: Vec<f64> = tail.iter().map(|row| row.p95).collect();
        let computed = BaselineSeries {
            p50: median(&p50s),
            p95: median(&p95s),
            runs: tail.len(),
            mad_p50: mad(&p50s),
        };
        match (scope.as_str(), article) {
            ("stage", Some(article)) => {
                baseline.entry(article).or_default().insert(arm, computed);
            }
            ("interactions", _) => {
                baseline
                    .entry("interactions".to_string())
                    .or_default()
                    .insert(arm, computed);
            }
            ("launch", _) => {
                baseline
                    .entry("launch".to_string())
                    .or_default()
                    .insert(arm, computed);
            }
            _ => {}
        }
    }

    latest.history = history;
    latest.baseline = baseline;
    latest
}

/// Older records have per-article stage rows but no aggregate row because the
/// aggregate landed later. Derive it from the articles in the same commit so
/// the gating series sees the same five-run window as the articles it groups.
fn backfill_aggregate_history(history: &mut Vec<HistoryRow>) {
    let mut order: Vec<String> = Vec::new();
    let mut grouped: BTreeMap<String, Vec<HistoryRow>> = BTreeMap::new();
    for row in history.drain(..) {
        if !grouped.contains_key(&row.commit) {
            order.push(row.commit.clone());
        }
        grouped.entry(row.commit.clone()).or_default().push(row);
    }

    let mut rebuilt = Vec::with_capacity(history.capacity());
    for commit in order {
        let rows = grouped.remove(&commit).expect("grouped commit");
        let existing: BTreeSet<String> = rows
            .iter()
            .filter(|row| row.scope == "stage" && row.article.as_deref() == Some(AGGREGATE))
            .map(|row| row.arm.clone())
            .collect();
        let mut arms: BTreeMap<String, Vec<&HistoryRow>> = BTreeMap::new();
        for row in &rows {
            if row.scope == "stage" && row.article.as_deref() != Some(AGGREGATE) {
                arms.entry(row.arm.clone()).or_default().push(row);
            }
        }
        let mut derived = Vec::new();
        for (arm, values) in arms {
            if existing.contains(&arm) || values.len() < 2 {
                continue;
            }
            derived.push(HistoryRow {
                commit: commit.clone(),
                scope: "stage".to_string(),
                article: Some(AGGREGATE.to_string()),
                arm,
                p50: geometric_mean(values.iter().map(|row| row.p50)),
                p95: geometric_mean(values.iter().map(|row| row.p95)),
            });
        }
        rebuilt.extend(rows);
        rebuilt.extend(derived);
    }
    *history = rebuilt;
}

fn cap_history(history: Vec<HistoryRow>) -> Vec<HistoryRow> {
    let mut totals: BTreeMap<(String, Option<String>, String), usize> = BTreeMap::new();
    for row in &history {
        *totals
            .entry((row.scope.clone(), row.article.clone(), row.arm.clone()))
            .or_default() += 1;
    }
    let mut seen: BTreeMap<(String, Option<String>, String), usize> = BTreeMap::new();
    history
        .into_iter()
        .filter(|row| {
            let key = (row.scope.clone(), row.article.clone(), row.arm.clone());
            let count = seen.entry(key.clone()).or_default();
            *count += 1;
            *count > totals[&key].saturating_sub(HISTORY_CAP)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::{
        Accepted, Mode, RowStatus, Status, judge, latest_after, markdown, summary_markdown,
        threshold,
    };
    use crate::result::{
        ArticleMetrics, BaselineSeries, Config, Fingerprints, Record, RunInfo, Runner, SCHEMA,
        SUITE, Sets,
    };
    use crate::stats::StatBlock;
    use std::collections::BTreeMap;

    fn stat(p50: f64, p95: f64, n: usize) -> StatBlock {
        StatBlock {
            unit: "ms".to_string(),
            n,
            p50,
            p95,
            min: p50,
            max: p95,
            mad_p50: 0.0,
            unstable: false,
        }
    }

    fn record(head: &str, value: f64) -> Record {
        let mut arms = BTreeMap::new();
        for arm in super::STAGE_ARMS {
            arms.insert(arm.to_string(), stat(value, value, 20));
        }
        arms.insert("total".to_string(), stat(value, value, 20));
        let mut metrics = BTreeMap::new();
        metrics.insert(
            "004-averages".to_string(),
            ArticleMetrics {
                words: 1,
                blocks: 1,
                bytes: 1,
                nodes: 1,
                sentences: 1,
                wpb: 1.0,
                arms: arms.clone(),
            },
        );
        metrics.insert(
            super::AGGREGATE.to_string(),
            ArticleMetrics {
                arms,
                ..ArticleMetrics::default()
            },
        );
        Record {
            schema: SCHEMA.to_string(),
            suite: SUITE.to_string(),
            head_sha: head.to_string(),
            recorded_at: String::new(),
            run: RunInfo::default(),
            runner: Runner {
                label: "macos-15".to_string(),
                image: "img".to_string(),
                os: "macOS".to_string(),
                arch: "arm64".to_string(),
                hw_model: "Mac1".to_string(),
                xcode: "16".to_string(),
            },
            config: Config {
                corpus: vec!["004-averages".to_string()],
                ..Config::default()
            },
            fingerprints: Fingerprints {
                suite: "sha256:a".to_string(),
                events: "sha256:b".to_string(),
            },
            metrics,
            interactions: BTreeMap::new(),
            counters: BTreeMap::new(),
            launch: BTreeMap::new(),
            baseline: BTreeMap::new(),
            history: Vec::new(),
            status: "measured".to_string(),
            override_key: None,
            sets: Sets::default(),
            frames: "present".to_string(),
        }
    }

    fn with_baseline(mut record: Record, p50: f64) -> Record {
        let mut series = BTreeMap::new();
        for arm in super::STAGE_ARMS.iter().copied().chain(["total"]) {
            series.insert(
                arm.to_string(),
                BaselineSeries {
                    p50,
                    p95: p50,
                    runs: 5,
                    mad_p50: 0.0,
                },
            );
        }
        record
            .baseline
            .insert("004-averages".to_string(), series.clone());
        record.baseline.insert(super::AGGREGATE.to_string(), series);
        record
    }

    fn with_interactions(mut record: Record) -> Record {
        for (key, stat) in [
            ("lookup.present", stat(40.0, 40.0, 20)),
            ("lookup.resume", stat(0.1, 0.1, 20)),
            ("tap.tapToState", stat(0.1, 0.1, 20)),
            ("tap.longestGap", stat(16.67, 16.67, 20)),
            ("scrub.longestGap", stat(16.67, 16.67, 20)),
            ("lookup.resolveHit", stat(12.0, 12.0, 20)),
            ("lookup.resolveMiss", stat(12.0, 12.0, 20)),
            ("play", stat(1.0, 1.0, 20)),
            ("pause", stat(1.0, 1.0, 20)),
            ("scrub", stat(1.0, 1.0, 20)),
            ("speed.apply", stat(1.0, 1.0, 20)),
            ("lookup.hit", stat(12.0, 12.0, 20)),
            ("lookup.miss", stat(12.0, 12.0, 20)),
        ] {
            record.interactions.insert(key.to_string(), stat);
        }
        record
    }

    fn mad_stat(p50: f64, mad_p50: f64) -> StatBlock {
        StatBlock {
            unit: "ms".to_string(),
            n: 20,
            p50,
            p95: p50,
            min: p50,
            max: p50,
            mad_p50,
            unstable: true,
        }
    }

    #[test]
    fn resolve_mad_does_not_make_the_run_unstable() {
        let mut current = with_interactions(with_baseline(record("abc", 10.0), 10.0));
        current
            .interactions
            .insert("lookup.resolveHit".to_string(), mad_stat(10.0, 8.0));
        current
            .interactions
            .insert("lookup.resolveMiss".to_string(), mad_stat(10.0, 8.0));
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_ne!(outcome.status, Status::Unstable, "{}", outcome.note);
    }

    #[test]
    fn resolve_cross_check_does_not_make_the_run_unstable() {
        let mut current = with_interactions(with_baseline(record("abc", 10.0), 10.0));
        current
            .interactions
            .insert("lookup.resolveMiss".to_string(), mad_stat(10.0, 0.0));
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_ne!(outcome.status, Status::Unstable, "{}", outcome.note);
    }

    #[test]
    fn lookup_present_mad_names_its_cause() {
        let mut current = with_interactions(with_baseline(record("abc", 10.0), 10.0));
        current
            .interactions
            .insert("lookup.present".to_string(), mad_stat(40.0, 30.0));
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Unstable);
        assert!(
            outcome.note.contains("lookup.present MAD/p50"),
            "{}",
            outcome.note
        );
    }

    #[test]
    fn a_tap_counter_is_reference_until_the_baseline_has_one() {
        let mut current = with_interactions(with_baseline(record("abc", 10.0), 10.0));
        current.counters.insert(
            crate::result::TAP_FRAMES_OVER_BUDGET.to_string(),
            crate::result::CounterBlock { n: 40, over: 30 },
        );
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert!(!outcome.rows.iter().any(|row| row.status == RowStatus::Fail));
        assert!(markdown(&outcome, Mode::Gate, &current).contains("30 / 40"));
        let summary = summary_markdown(&outcome, Mode::Gate, &current);
        let counter_row = summary
            .lines()
            .find(|line| line.contains("tap.framesOverBudget"))
            .expect("counter row must appear in the summary");
        assert!(counter_row.contains("30 / 40"), "{counter_row}");
        assert!(!counter_row.contains(" ms"), "{counter_row}");
    }

    #[test]
    fn a_tap_counter_stays_reference_when_the_baseline_has_one() {
        let mut current = with_interactions(with_baseline(record("abc", 10.0), 10.0));
        current.counters.insert(
            crate::result::TAP_FRAMES_OVER_BUDGET.to_string(),
            crate::result::CounterBlock { n: 40, over: 10 },
        );
        let mut baseline = with_baseline(record("base", 10.0), 10.0);
        baseline.counters.insert(
            crate::result::TAP_FRAMES_OVER_BUDGET.to_string(),
            crate::result::CounterBlock { n: 40, over: 1 },
        );
        let outcome = judge(&current, Some(&baseline), None);
        assert!(
            outcome.rows.iter().any(|row| {
                row.metric == "tap.framesOverBudget" && row.status == RowStatus::Warn
            })
        );
        assert!(!outcome.rows.iter().any(|row| row.status == RowStatus::Fail));
    }

    #[test]
    fn a_scrub_counter_stays_reference() {
        let mut current = with_interactions(with_baseline(record("abc", 10.0), 10.0));
        current.counters.insert(
            "scrub.framesOverBudget".to_string(),
            crate::result::CounterBlock { n: 20, over: 20 },
        );
        let mut baseline = with_baseline(record("base", 10.0), 10.0);
        baseline.counters.insert(
            "scrub.framesOverBudget".to_string(),
            crate::result::CounterBlock { n: 20, over: 0 },
        );
        let outcome = judge(&current, Some(&baseline), None);
        assert!(outcome.rows.iter().any(|row| {
            row.metric == "scrub.framesOverBudget" && row.status == RowStatus::Warn
        }));
        assert!(!outcome.rows.iter().any(|row| row.status == RowStatus::Fail));
        assert!(markdown(&outcome, Mode::Gate, &current).contains("20 / 20"));
    }

    #[test]
    fn no_baseline_is_bootstrap_and_exits_zero() {
        let current = record("abc", 10.0);
        let outcome = judge(&current, None, None);
        assert_eq!(outcome.status, Status::Bootstrap);
        assert!(!outcome.status.exits_non_zero(Mode::Gate));
    }

    #[test]
    fn a_removed_series_is_missing_with_a_note_and_stays_green() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current
            .metrics
            .get_mut("004-averages")
            .unwrap()
            .arms
            .remove("record");
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Pass);
        assert!(!outcome.status.exits_non_zero(Mode::Gate));
        assert!(outcome.note.contains("baseline kept"));
        assert!(outcome.note.contains("record"));
        assert!(
            outcome
                .rows
                .iter()
                .any(|row| row.metric == "record" && row.status == RowStatus::Missing)
        );
    }

    #[test]
    fn a_removed_series_keeps_its_prior_baseline_entry() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current
            .metrics
            .get_mut("004-averages")
            .unwrap()
            .arms
            .remove("record");
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let latest = latest_after(&current, Some(&baseline), true);
        assert!(
            latest
                .baseline
                .get("004-averages")
                .unwrap()
                .contains_key("record")
        );
    }

    #[test]
    fn a_new_series_is_missing_with_a_note_and_stays_green() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        let extra = current.metrics.get("004-averages").unwrap().clone();
        current.metrics.insert("005-other".to_string(), extra);
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Pass);
        assert!(!outcome.status.exits_non_zero(Mode::Gate));
        assert!(outcome.note.contains("new series with no baseline"));
        assert!(outcome.note.contains("005-other"));
        assert!(
            outcome
                .rows
                .iter()
                .any(|row| row.scope == "005-other" && row.status == RowStatus::Missing)
        );
    }

    #[test]
    fn zero_gating_overlap_is_a_rebaseline() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        let entry = current.metrics.get("004-averages").unwrap().clone();
        current.metrics.clear();
        current.metrics.insert("005-other".to_string(), entry);
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Rebaseline);
        assert!(outcome.note.contains("no gating series overlapped"));
        assert!(outcome.status.exits_non_zero(Mode::Gate));
    }

    #[test]
    fn a_stage_p95_over_its_limit_only_warns() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        for arm in current
            .metrics
            .get_mut("004-averages")
            .unwrap()
            .arms
            .values_mut()
        {
            arm.p95 = 100.0;
            arm.max = 100.0;
        }
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Warn);
        assert!(!outcome.status.exits_non_zero(Mode::Gate));
    }

    #[test]
    fn a_changed_context_warns_and_still_compares() {
        let current = with_baseline(record("abc", 10.0), 10.0);
        let mut baseline = with_baseline(record("base", 10.0), 10.0);
        baseline.config.stage_samples = 99;
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Warn);
        assert!(!outcome.status.exits_non_zero(Mode::Gate));
        assert!(outcome.note.contains("measurement context changed"));
        assert!(outcome.note.contains("sample counts"));
    }

    #[test]
    fn a_context_change_under_a_regression_is_named_in_the_note() {
        let current = with_baseline(record("abc", 200.0), 10.0);
        let mut baseline = with_baseline(record("base", 10.0), 10.0);
        baseline.runner.image = "img2".to_string();
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Regression);
        assert!(outcome.status.exits_non_zero(Mode::Gate));
        assert!(outcome.note.contains("runner image"));
        assert!(outcome.note.contains("measurement context changed"));
    }

    #[test]
    fn a_value_over_the_limit_is_a_regression() {
        let current = with_baseline(record("abc", 200.0), 10.0);
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Regression);
        assert!(outcome.status.exits_non_zero(Mode::Gate));
        assert!(markdown(&outcome, Mode::Gate, &current).contains("regression"));
        assert!(
            markdown(&outcome, Mode::Gate, &current).contains("| all | extract"),
            "the aggregate must appear in the table"
        );
    }

    #[test]
    fn a_row_ahead_of_ten_percent_but_under_the_limit_warns() {
        let current = with_baseline(record("abc", 11.5), 10.0);
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Warn);
        assert!(!outcome.status.exits_non_zero(Mode::Gate));
    }

    #[test]
    fn a_fingerprint_change_is_noted_and_compared() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current.fingerprints.events = format!("sha256:{}", "c".repeat(64));
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Pass);
        assert!(!outcome.status.exits_non_zero(Mode::Gate));
        assert!(outcome.note.contains("fingerprint changed"));
    }

    #[test]
    fn too_few_samples_is_insufficient_even_when_the_numbers_are_clean() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current
            .metrics
            .get_mut("004-averages")
            .unwrap()
            .arms
            .get_mut("extract")
            .unwrap()
            .n = 19;
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Insufficient);
        assert!(outcome.status.exits_non_zero(Mode::Record));
    }

    #[test]
    fn an_accepted_regression_passes_for_the_same_sha_only() {
        let current = with_baseline(record("abc", 200.0), 10.0);
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let accepted = Accepted {
            head_sha: "abc".to_string(),
            status: "regression".to_string(),
            reason: "intentional".to_string(),
            accepted_by: "reviewer".to_string(),
        };
        let outcome = judge(&current, Some(&baseline), Some(&accepted));
        assert_eq!(outcome.status, Status::Accepted);
        assert!(!outcome.status.exits_non_zero(Mode::Gate));

        let other = Accepted {
            head_sha: "def".to_string(),
            ..accepted
        };
        assert_eq!(
            judge(&current, Some(&baseline), Some(&other)).status,
            Status::Regression
        );
    }

    #[test]
    fn an_acceptance_only_waives_the_class_it_named() {
        let current = with_baseline(record("abc", 200.0), 10.0);
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let accepted = Accepted {
            head_sha: "abc".to_string(),
            status: "rebaseline".to_string(),
            reason: "intentional".to_string(),
            accepted_by: "reviewer".to_string(),
        };
        assert_eq!(
            judge(&current, Some(&baseline), Some(&accepted)).status,
            Status::Regression
        );
        let missing = Accepted {
            status: String::new(),
            ..accepted
        };
        assert_eq!(
            judge(&current, Some(&baseline), Some(&missing)).status,
            Status::Regression
        );
    }

    #[test]
    fn a_per_article_stage_row_over_its_limit_only_warns() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current
            .metrics
            .get_mut("004-averages")
            .unwrap()
            .arms
            .get_mut("extract")
            .unwrap()
            .p50 = 100.0;
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Warn);
        assert!(outcome.rows.iter().any(|row| {
            row.scope == "004-averages"
                && row.metric == "extract"
                && row.stat == "p50"
                && row.status == RowStatus::Warn
        }));
        assert!(!outcome.status.exits_non_zero(Mode::Gate));
    }

    #[test]
    fn a_reference_arm_over_its_limit_only_warns() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current
            .metrics
            .get_mut(super::AGGREGATE)
            .unwrap()
            .arms
            .get_mut("record")
            .unwrap()
            .p50 = 100.0;
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Warn);
        assert!(!outcome.status.exits_non_zero(Mode::Gate));
    }

    #[test]
    fn a_reference_tap_row_does_not_make_the_run_unstable() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current.interactions.insert(
            "tap.tapToState".to_string(),
            StatBlock {
                unit: "ms".to_string(),
                n: 33,
                p50: 0.05,
                p95: 0.13,
                min: 0.02,
                max: 0.18,
                mad_p50: 0.03,
                unstable: true,
            },
        );
        current
            .interactions
            .insert("lookup.present".to_string(), stat(60.0, 60.0, 20));
        current
            .interactions
            .insert("lookup.resume".to_string(), stat(0.1, 0.1, 20));
        current
            .interactions
            .insert("tap.longestGap".to_string(), stat(16.67, 16.67, 40));
        current
            .interactions
            .insert("scrub.longestGap".to_string(), stat(16.67, 16.67, 20));
        for kind in [
            "play",
            "pause",
            "scrub",
            "speed.apply",
            "lookup.hit",
            "lookup.miss",
        ] {
            current
                .interactions
                .insert(kind.to_string(), stat(1.0, 1.0, 20));
        }
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_ne!(outcome.status, Status::Unstable);
        assert!(
            !outcome.status.exits_non_zero(Mode::Gate),
            "{}",
            outcome.note
        );
    }

    #[test]
    fn a_baseline_without_the_aggregate_is_a_rebaseline() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        let mut baseline = with_baseline(record("base", 10.0), 10.0);
        let extra = current.metrics["004-averages"].clone();
        current
            .metrics
            .insert("005-great-work".to_string(), extra.clone());
        baseline.metrics.insert("005-great-work".to_string(), extra);
        let series = baseline.baseline["004-averages"].clone();
        baseline
            .baseline
            .insert("005-great-work".to_string(), series);
        baseline.baseline.remove(super::AGGREGATE);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Rebaseline);
    }

    #[test]
    fn a_short_aggregate_does_not_make_the_run_insufficient() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current
            .metrics
            .get_mut(super::AGGREGATE)
            .unwrap()
            .arms
            .get_mut("extract")
            .unwrap()
            .n = 1;
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_ne!(outcome.status, Status::Insufficient);
    }

    #[test]
    fn first_frame_gates_at_one_point_four() {
        let mut baseline = with_baseline(record("base", 10.0), 10.0);
        let mut launch = BTreeMap::new();
        launch.insert(
            "first_frame".to_string(),
            BaselineSeries {
                p50: 100.0,
                p95: 100.0,
                runs: 5,
                mad_p50: 0.0,
            },
        );
        baseline.baseline.insert("launch".to_string(), launch);

        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current
            .launch
            .insert("first_frame".to_string(), stat(135.0, 135.0, 10));
        let outcome = judge(&current, Some(&baseline), None);
        assert!(!outcome.status.exits_non_zero(Mode::Gate));
        assert_ne!(outcome.status, Status::Regression);

        current
            .launch
            .insert("first_frame".to_string(), stat(145.0, 145.0, 10));
        assert_eq!(
            judge(&current, Some(&baseline), None).status,
            Status::Regression
        );
    }

    #[test]
    fn only_the_named_series_gate() {
        for key in ["lookup.resolveHit", "lookup.resolveMiss"] {
            let (p50, p95) = super::interaction_threshold(key).unwrap();
            assert!(!p50.unwrap().gating, "{key} p50 must not gate");
            assert!(!p95.unwrap().gating, "{key} p95 must not gate");
        }
        let (present_p50, present_p95) = super::interaction_threshold("lookup.present").unwrap();
        assert!(present_p50.unwrap().gating, "lookup.present p50 must gate");
        assert!(
            !present_p95.unwrap().gating,
            "lookup.present p95 must not gate"
        );
        for key in ["lookup.resume", "tap.tapToState"] {
            let (p50, _) = super::interaction_threshold(key).unwrap();
            assert!(!p50.unwrap().gating, "{key} p50 must not gate");
        }
        let (p50, p95) = super::launch_threshold("first_frame").unwrap();
        assert!(p50.gating);
        assert!(!p95.gating);
        for arm in super::GATE_ARMS {
            assert!(super::stage_threshold(arm, true).unwrap().0.gating);
        }
        assert!(!super::stage_threshold("record", false).unwrap().0.gating);
    }

    #[test]
    fn record_mode_does_not_move_the_pointer_for_an_unstable_run() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current
            .metrics
            .get_mut(super::AGGREGATE)
            .unwrap()
            .arms
            .get_mut("extract")
            .unwrap()
            .unstable = true;
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Unstable);
        assert!(outcome.status.exits_non_zero(Mode::Record));

        let latest = latest_after(&current, Some(&baseline), true);
        // The caller writes nothing for an unstable run; this only proves the
        // history helper itself is additive when asked.
        assert!(!latest.history.is_empty());
    }

    #[test]
    fn the_floor_and_factor_are_tested_at_the_crossover() {
        let low = threshold(1.4, 5.0, true);
        assert_eq!(crate::stats::limit(10.0, low.factor, low.floor), 15.0);
        assert_eq!(crate::stats::limit(100.0, low.factor, low.floor), 140.0);
        let crossover = 5.0 / 0.4;
        assert_eq!(crate::stats::limit(crossover, low.factor, low.floor), 17.5);
    }

    #[test]
    fn history_recomputes_the_rolling_median() {
        let mut first = with_baseline(record("one", 10.0), 10.0);
        first.status = "pass".to_string();
        let first = latest_after(&first, None, false);
        let second = latest_after(
            &with_baseline(record("two", 20.0), 20.0),
            Some(&first),
            true,
        );
        assert_eq!(second.history.len(), 2 * 20);
        for article in ["004-averages", super::AGGREGATE] {
            assert_eq!(
                second
                    .baseline
                    .get(article)
                    .and_then(|series| series.get("extract"))
                    .unwrap()
                    .p50,
                10.0
            );
        }
    }

    #[test]
    fn history_backfills_an_aggregate_for_older_commits() {
        let mut prior = record("base", 10.0);
        prior.history = vec![
            super::HistoryRow {
                commit: "old".to_string(),
                scope: "stage".to_string(),
                article: Some("004-averages".to_string()),
                arm: "extract".to_string(),
                p50: 10.0,
                p95: 10.0,
            },
            super::HistoryRow {
                commit: "old".to_string(),
                scope: "stage".to_string(),
                article: Some("005-great-work".to_string()),
                arm: "extract".to_string(),
                p50: 40.0,
                p95: 40.0,
            },
        ];
        let latest = latest_after(&record("new", 20.0), Some(&prior), true);
        let derived: Vec<&super::HistoryRow> = latest
            .history
            .iter()
            .filter(|row| {
                row.commit == "old"
                    && row.article.as_deref() == Some(super::AGGREGATE)
                    && row.arm == "extract"
            })
            .collect();
        assert_eq!(derived.len(), 1);
        assert!((derived[0].p50 - 20.0).abs() < 1e-9);
        assert_eq!(latest.baseline[super::AGGREGATE]["extract"].runs, 2);
        assert!((latest.baseline[super::AGGREGATE]["extract"].p50 - 20.0).abs() < 1e-9);
    }

    #[test]
    fn a_short_aggregate_baseline_falls_back_to_its_articles() {
        let mut baseline = with_baseline(record("base", 100.0), 100.0);
        let article = baseline.baseline.get_mut("004-averages").unwrap();
        for stat in article.values_mut() {
            stat.p50 = 10.0;
            stat.p95 = 10.0;
        }
        let mut other = article.clone();
        for stat in other.values_mut() {
            stat.p50 = 40.0;
            stat.p95 = 40.0;
        }
        baseline
            .baseline
            .insert("005-great-work".to_string(), other);
        baseline
            .baseline
            .get_mut(super::AGGREGATE)
            .unwrap()
            .get_mut("extract")
            .unwrap()
            .runs = 4;

        let current = record("abc", 30.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Regression);
    }

    #[test]
    fn summary_leads_with_the_verdict_and_collapses_detail() {
        let current = with_baseline(record("abc", 200.0), 10.0);
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Regression);

        let text = summary_markdown(&outcome, Mode::Gate, &current);
        let verdict = text.find("## Benchmark verdict").unwrap();
        let status = text.find("**Status:**").unwrap();
        let bullets = text.find("### Gating warnings and failures").unwrap();
        let gating = text.find("### Gating metrics").unwrap();
        let detail = text.find("<details>").unwrap();
        assert!(verdict < status);
        assert!(status < bullets);
        assert!(bullets < gating);
        assert!(gating < detail);
        assert!(text[bullets..gating].contains("- **fail**"));
        assert!(
            text[gating..detail].contains(
                "| Scope | Metric | Stat | Baseline | Current | Delta | Limit | Status |"
            )
        );
        assert!(text[detail..].contains("<summary>Stage metrics"));
        assert!(text[detail..].contains("<summary>App metrics"));
        assert!(!text.contains("<details open>"));
    }

    #[test]
    fn summary_bullet_carries_every_row_field() {
        let current = with_baseline(record("abc", 200.0), 10.0);
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);

        let text = summary_markdown(&outcome, Mode::Gate, &current);
        let bullet = text
            .lines()
            .find(|line| line.starts_with("- **fail**"))
            .expect("a failing row must be a bullet");
        for field in [
            "scope `all`",
            "metric `extract`",
            "stat `p50`",
            "baseline ",
            "current ",
            "delta ",
            "limit ",
        ] {
            assert!(bullet.contains(field), "missing {field}: {bullet}");
        }
    }

    #[test]
    fn summary_gating_table_skips_warning_only_rows() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        for arm in current
            .metrics
            .get_mut("004-averages")
            .unwrap()
            .arms
            .values_mut()
        {
            arm.p95 = 100.0;
            arm.max = 100.0;
        }
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Warn);

        let text = summary_markdown(&outcome, Mode::Gate, &current);
        assert!(!text.contains("- **warn**"));
        assert!(text.contains("reference rows are above 10%"));
        let gating = text.find("### Gating metrics").unwrap();
        let detail = text.find("<details>").unwrap();
        assert!(!text[gating..detail].contains("| p95 |"));
        assert!(text[gating..detail].contains("| p50 |"));
    }

    #[test]
    fn clean_summary_has_no_bullets_and_keeps_the_detail() {
        let current = with_baseline(record("abc", 10.0), 10.0);
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Pass);

        let text = summary_markdown(&outcome, Mode::Gate, &current);
        assert!(text.contains("**Status:** `pass`"));
        assert!(text.contains("_No gating rows outside their limits._"));
        assert!(!text.contains("- **warn**"));
        assert!(!text.contains("- **fail**"));
        assert!(text.contains("| all | extract | p50 |"));
        assert!(text.contains("<summary>Stage metrics"));
        assert!(text.contains("<summary>App metrics"));
    }

    #[test]
    fn summary_keeps_unstable_and_insufficient_context() {
        let baseline = with_baseline(record("base", 10.0), 10.0);

        let mut unstable_current = with_baseline(record("abc", 10.0), 10.0);
        unstable_current
            .metrics
            .get_mut(super::AGGREGATE)
            .unwrap()
            .arms
            .get_mut("extract")
            .unwrap()
            .unstable = true;
        let unstable = judge(&unstable_current, Some(&baseline), None);
        let text = summary_markdown(&unstable, Mode::Gate, &unstable_current);
        assert!(text.contains("**Status:** `unstable`"));
        assert!(text.contains(&unstable.note));

        let mut short_current = with_baseline(record("abc", 10.0), 10.0);
        for arm in short_current
            .metrics
            .get_mut("004-averages")
            .unwrap()
            .arms
            .values_mut()
        {
            arm.n = 1;
        }
        let insufficient = judge(&short_current, Some(&baseline), None);
        let text = summary_markdown(&insufficient, Mode::Gate, &short_current);
        assert!(text.contains("**Status:** `insufficient`"));
        assert!(text.contains(&insufficient.note));
    }

    #[test]
    fn summary_keeps_app_rows_in_the_app_detail() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current
            .interactions
            .insert("lookup.resolveHit".to_string(), stat(10.0, 20.0, 20));
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);

        let text = summary_markdown(&outcome, Mode::Gate, &current);
        let stage = text
            .split("<summary>Stage metrics")
            .nth(1)
            .unwrap()
            .split("</details>")
            .next()
            .unwrap();
        let app = text.split("<summary>App metrics").nth(1).unwrap();
        assert!(stage.contains("| all | extract |"));
        assert!(!stage.contains("| interactions | lookup.resolveHit |"));
        assert!(app.contains("| interactions | lookup.resolveHit |"));
    }

    #[test]
    fn bootstrap_summary_shows_current_only_detail_without_an_empty_table() {
        let current = record("abc", 10.0);
        let outcome = judge(&current, None, None);
        assert_eq!(outcome.status, Status::Bootstrap);

        let text = summary_markdown(&outcome, Mode::Gate, &current);
        assert!(text.contains("**Status:** `bootstrap`"));
        assert!(text.contains("_Bootstrap: no baseline"));
        assert!(text.contains("| Scope | Metric | Stat | Current |"));
        assert!(text.contains("| all | extract | p50 |"));
        assert!(
            !text.contains(
                "| Scope | Metric | Stat | Baseline | Current | Delta | Limit | Status |"
            )
        );
        assert!(!text.contains("<details open>"));
    }
}
