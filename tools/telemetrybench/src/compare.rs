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

use crate::result::{BaselineSeries, HistoryRow, INTERACTION_KINDS, Record, STAGE_ARMS};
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
    status: RowStatus,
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
fn stage_threshold(arm: &str) -> Option<(Threshold, Threshold)> {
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
        threshold(p50_factor, p50_floor, true),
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
    Some((
        pair.0.map(|(factor, floor)| threshold(factor, floor, true)),
        pair.1.map(|(factor, floor)| threshold(factor, floor, true)),
    ))
}

fn launch_threshold(key: &str) -> Option<(Threshold, Threshold)> {
    match key {
        "first_frame" => Some((threshold(1.20, 10.0, true), threshold(1.30, 20.0, true))),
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

pub fn judge(current: &Record, baseline: Option<&Record>, accepted: Option<&Accepted>) -> Outcome {
    let Some(baseline) = baseline else {
        return Outcome::new(
            Status::Bootstrap,
            Vec::new(),
            "no baseline was found; main will record one".to_string(),
        );
    };

    if let Some(reason) = incomparable(baseline, current) {
        return Outcome::new(Status::Bootstrap, Vec::new(), reason);
    }

    let mut rows = Vec::new();
    let mut missing = false;
    let mut warn_ratio = false;
    let mut warned = false;
    let mut metric_warned = false;
    let mut frames_warning = false;
    let mut frames_note: Option<String> = None;
    let mut failed = false;

    for (article, entry) in ordered_articles(current) {
        for arm in STAGE_ARMS.iter().copied().chain(["total"]) {
            let Some(stat) = entry.arms.get(arm) else {
                continue;
            };
            let Some((p50, p95)) = stage_threshold(arm) else {
                continue;
            };
            let base = baseline
                .baseline
                .get(article)
                .and_then(|arms| arms.get(arm));
            for (name, threshold, value) in [("p50", p50, stat.p50), ("p95", p95, stat.p95)] {
                let row = build_row(
                    article,
                    arm,
                    name,
                    Some(value),
                    base,
                    Some(threshold),
                    row_stability(stat, &mut warn_ratio),
                );
                if row.status == RowStatus::Missing {
                    missing = true;
                }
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
        let base = baseline
            .baseline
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
        for (name, threshold, value) in [("p50", p50, stat.p50), ("p95", p95, stat.p95)] {
            let Some(threshold) = threshold else {
                continue;
            };
            let row = build_row(
                "interactions",
                key,
                name,
                Some(value),
                base,
                Some(threshold),
                row_stability(stat, &mut warn_ratio),
            );
            if row.status == RowStatus::Missing {
                missing = true;
            }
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
        let base = baseline
            .baseline
            .get("launch")
            .and_then(|series| series.get(key));
        for (name, threshold, value) in [("p50", p50, stat.p50), ("p95", p95, stat.p95)] {
            let row = build_row(
                "launch",
                key,
                name,
                Some(value),
                base,
                Some(threshold),
                row_stability(stat, &mut warn_ratio),
            );
            if row.status == RowStatus::Missing {
                missing = true;
            }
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

    // A series that the baseline has and the current record does not is a
    // benchmark-set loss. Per-article arms need this walk; the union in
    // `sets.arms` cannot see one article losing an arm.
    for (article, series) in &baseline.baseline {
        if article == "interactions" || article == "launch" {
            continue;
        }
        for (arm, base) in series {
            let Some((p50, _)) = stage_threshold(arm) else {
                continue;
            };
            if current
                .metrics
                .get(article)
                .is_some_and(|entry| entry.arms.contains_key(arm))
            {
                continue;
            }
            let mut row = build_row(article, arm, "p50", None, Some(base), Some(p50), None);
            row.status = RowStatus::Missing;
            rows.push(row);
            missing = true;
        }
    }
    if let Some(series) = baseline.baseline.get("interactions") {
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
            missing = true;
        }
    }
    if let Some(series) = baseline.baseline.get("launch") {
        for (key, base) in series {
            if current.launch.contains_key(key) {
                continue;
            }
            let Some((p50, _)) = launch_threshold(key) else {
                continue;
            };
            let mut row = build_row("launch", key, "p50", None, Some(base), Some(p50), None);
            row.status = RowStatus::Missing;
            rows.push(row);
            missing = true;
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
    let unstable = current
        .metrics
        .values()
        .flat_map(|article| article.arms.values())
        .chain(current.interactions.values())
        .chain(current.launch.values())
        .any(|stat| stat.unstable);
    let insufficient = insufficient_reason(current);

    let mut status = if let Some(reason) = insufficient {
        return Outcome::new(Status::Insufficient, rows, reason);
    } else if unstable {
        Status::Unstable
    } else if fingerprints_changed || missing {
        Status::Rebaseline
    } else if failed {
        Status::Regression
    } else if warn_ratio || warned {
        if warn_ratio {
            metric_warned = true;
        }
        Status::Warn
    } else {
        Status::Pass
    };

    let mut note = String::new();
    if status == Status::Rebaseline {
        note = rebaseline_note(baseline, current);
        let missing: Vec<String> = rows
            .iter()
            .filter(|row| row.status == RowStatus::Missing)
            .map(|row| format!("{}/{}", row.scope, row.metric))
            .collect();
        if !missing.is_empty() {
            note.push_str(&format!("; missing {}", missing.join(", ")));
        }
    } else if status == Status::Unstable {
        note = unstable_note(current);
    } else if status == Status::Regression {
        note = regression_note(&rows);
    } else if status == Status::Warn {
        note = if metric_warned {
            let mut text = "a metric is above 10% of the baseline but under its limit".to_string();
            if frames_warning {
                text.push(' ');
                text.push_str(
                    frames_note
                        .as_deref()
                        .unwrap_or("display-link frame coverage changed"),
                );
            }
            text
        } else if frames_warning {
            frames_note.unwrap_or_else(|| "display-link frame coverage changed".to_string())
        } else {
            "a metric is above 10% of the baseline but under its limit".to_string()
        };
    }

    let mut record_status = status;
    if let Some(accepted) = accepted
        && accepted.head_sha == current.head_sha
        && matches!(status, Status::Regression | Status::Rebaseline)
    {
        record_status = status;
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
            status: RowStatus::Missing,
        };
    };
    let Some(baseline) = baseline else {
        return Row {
            scope: scope.to_string(),
            metric: metric.to_string(),
            stat: stat_name.to_string(),
            baseline: None,
            current,
            delta: None,
            limit: threshold.map(|threshold| limit(0.0, threshold.factor, threshold.floor)),
            status: RowStatus::Missing,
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
            status: RowStatus::Pass,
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
        status,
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
        for (arm, stat) in &entry.arms {
            if stat.n + stat.drops < record.config.stage_samples {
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
            if stat.n + stat.drops < record.config.interaction_samples {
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
        if stat.n + stat.drops < record.config.launch_samples {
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
                && stat.n + stat.drops < record.config.interaction_samples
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

fn incomparable(baseline: &Record, current: &Record) -> Option<String> {
    if baseline.runner.image.is_empty()
        || current.runner.image.is_empty()
        || baseline.runner.image == "unknown"
        || current.runner.image == "unknown"
    {
        return Some("runner image is unknown; bootstrap a new baseline".to_string());
    }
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
    for (label, left, right) in pairs {
        if !left.is_empty()
            && !right.is_empty()
            && left != "unknown"
            && right != "unknown"
            && left != right
        {
            return Some(format!(
                "runner or configuration changed ({label}: {left} -> {right}); bootstrap a new baseline"
            ));
        }
    }
    let left = (
        baseline.config.stage_samples,
        baseline.config.stage_warmups,
        baseline.config.interaction_samples,
        baseline.config.interaction_warmups,
        baseline.config.launch_samples,
        baseline.config.launch_warmups,
        &baseline.config.corpus,
    );
    let right = (
        current.config.stage_samples,
        current.config.stage_warmups,
        current.config.interaction_samples,
        current.config.interaction_warmups,
        current.config.launch_samples,
        current.config.launch_warmups,
        &current.config.corpus,
    );
    if left != right {
        return Some("sample counts or corpus changed; bootstrap a new baseline".to_string());
    }
    None
}

fn rebaseline_note(baseline: &Record, current: &Record) -> String {
    let mut added = BTreeSet::new();
    let mut removed = BTreeSet::new();
    for (left, right) in [
        (&baseline.sets.arms, &current.sets.arms),
        (&baseline.sets.events, &current.sets.events),
        (&baseline.sets.interactions, &current.sets.interactions),
        (&baseline.sets.launch, &current.sets.launch),
    ] {
        for name in right {
            if !left.contains(name) {
                added.insert(name.clone());
            }
        }
        for name in left {
            if !right.contains(name) {
                removed.insert(name.clone());
            }
        }
    }
    let mut parts = Vec::new();
    if !added.is_empty() {
        parts.push(format!(
            "+{}",
            added.into_iter().collect::<Vec<_>>().join(", +")
        ));
    }
    if !removed.is_empty() {
        parts.push(format!(
            "-{}",
            removed.into_iter().collect::<Vec<_>>().join(", -")
        ));
    }
    if parts.is_empty() {
        "the benchmark set changed; re-baseline or comment /benchmark accept <reason>".to_string()
    } else {
        format!(
            "the benchmark set changed: {}; re-baseline or comment /benchmark accept <reason>",
            parts.join("; ")
        )
    }
}

fn unstable_note(record: &Record) -> String {
    for (article, entry) in &record.metrics {
        for (arm, stat) in &entry.arms {
            if stat.unstable {
                return format!("{article} {arm} is unstable");
            }
        }
    }
    for (kind, stat) in record.interactions.iter().chain(record.launch.iter()) {
        if stat.unstable {
            let ratio = if stat.p50 > 0.0 {
                stat.mad_p50 / stat.p50
            } else {
                0.0
            };
            if ratio > 0.5 {
                return format!("{kind} MAD/p50 {ratio:.2}");
            }
            return format!("{kind} cross-check disagreement");
        }
    }
    "a series is unstable".to_string()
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
            let _ = writeln!(
                text,
                "| {} | {} | {} | {} | {} | {} | {} | {} |",
                row.scope,
                row.metric,
                row.stat,
                row.baseline.map(fmt_ms).unwrap_or_else(|| "-".to_string()),
                fmt_ms(row.current),
                row.delta.map(fmt_delta).unwrap_or_else(|| "-".to_string()),
                row.limit.map(fmt_ms).unwrap_or_else(|| "-".to_string()),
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
    use super::{Accepted, Mode, RowStatus, Status, judge, latest_after, markdown, threshold};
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
            drops: 0,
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
                arms,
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
            launch: BTreeMap::new(),
            baseline: BTreeMap::new(),
            history: Vec::new(),
            status: "measured".to_string(),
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
        record.baseline.insert("004-averages".to_string(), series);
        record
    }

    #[test]
    fn no_baseline_is_bootstrap_and_exits_zero() {
        let current = record("abc", 10.0);
        let outcome = judge(&current, None, None);
        assert_eq!(outcome.status, Status::Bootstrap);
        assert!(!outcome.status.exits_non_zero(Mode::Gate));
    }

    #[test]
    fn a_vanished_per_article_arm_is_a_rebaseline() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current
            .metrics
            .get_mut("004-averages")
            .unwrap()
            .arms
            .remove("record");
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Rebaseline);
        assert!(
            outcome
                .rows
                .iter()
                .any(|row| row.metric == "record" && row.status == RowStatus::Missing)
        );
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
    fn a_changed_runner_or_configuration_is_bootstrap() {
        let current = with_baseline(record("abc", 10.0), 10.0);
        let mut baseline = with_baseline(record("base", 10.0), 10.0);
        baseline.config.stage_samples = 99;
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Bootstrap);
        assert!(outcome.note.contains("sample counts or corpus changed"));
    }

    #[test]
    fn a_value_over_the_limit_is_a_regression() {
        let current = with_baseline(record("abc", 200.0), 10.0);
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Regression);
        assert!(outcome.status.exits_non_zero(Mode::Gate));
        assert!(markdown(&outcome, Mode::Gate, &current).contains("regression"));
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
    fn a_fingerprint_change_is_a_rebaseline() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current.fingerprints.events = format!("sha256:{}", "c".repeat(64));
        let baseline = with_baseline(record("base", 10.0), 10.0);
        let outcome = judge(&current, Some(&baseline), None);
        assert_eq!(outcome.status, Status::Rebaseline);
        assert!(outcome.status.exits_non_zero(Mode::Gate));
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
    fn record_mode_does_not_move_the_pointer_for_an_unstable_run() {
        let mut current = with_baseline(record("abc", 10.0), 10.0);
        current
            .metrics
            .get_mut("004-averages")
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
        assert_eq!(second.history.len(), 2 * 10);
        assert_eq!(
            second
                .baseline
                .get("004-averages")
                .and_then(|series| series.get("extract"))
                .unwrap()
                .p50,
            10.0
        );
    }
}
