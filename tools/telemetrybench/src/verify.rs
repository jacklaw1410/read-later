//! Validate an artefact that came from a privileged workflow.
//!
//! The artefact is untrusted. This module checks the size cap, the schema, the
//! exact key set, the head SHA, known arms and event kinds, and numeric ranges
//! before the accept job writes anything to the bucket.

use std::collections::BTreeSet;
use std::fs;
use std::path::Path;

use serde_json::Value;

use crate::events::{self, Event};
use crate::result::{
    AGGREGATE, ArticleMetrics, FRAME_COUNTERS, INTERACTION_KINDS, Record, SCHEMA, STAGE_ARMS,
    SUITE, aggregate_metrics,
};

/// A record is a few KB. The cap leaves room for a long history and no more.
pub const MAX_BYTES: u64 = 1_048_576;

/// Interaction series that the result derives from the driver rows and frame
/// windows, in addition to the five raw kinds.
pub const DERIVED_INTERACTIONS: [&str; 13] = [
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
    "speed.apply",
    "step.utterance",
    "step.block",
];

const TOP_LEVEL: [&str; 18] = [
    "schema",
    "suite",
    "head_sha",
    "recorded_at",
    "run",
    "runner",
    "config",
    "fingerprints",
    "metrics",
    "interactions",
    "counters",
    "launch",
    "baseline",
    "history",
    "status",
    "override",
    "sets",
    "frames",
];

pub const STATUSES: [&str; 9] = [
    "measured",
    "pass",
    "warn",
    "bootstrap",
    "regression",
    "rebaseline",
    "unstable",
    "insufficient",
    "accepted",
];

pub fn verify(
    result_path: &Path,
    latest_path: Option<&Path>,
    override_path: Option<&Path>,
    head_sha: &str,
    allow_accept: bool,
) -> Result<(), String> {
    verify_with_telemetry(
        result_path,
        latest_path,
        override_path,
        head_sha,
        allow_accept,
        None,
    )
}

/// Verify a record and, when raw interaction telemetry is available, recompute
/// the frames-over-budget counters from the measured windows.
pub fn verify_with_telemetry(
    result_path: &Path,
    latest_path: Option<&Path>,
    override_path: Option<&Path>,
    head_sha: &str,
    allow_accept: bool,
    interactions_path: Option<&Path>,
) -> Result<(), String> {
    let metadata = fs::metadata(result_path)
        .map_err(|error| format!("read {}: {error}", result_path.display()))?;
    if metadata.len() > MAX_BYTES {
        return Err(format!(
            "{} is {} bytes; the maximum is {MAX_BYTES}",
            result_path.display(),
            metadata.len()
        ));
    }
    let text = fs::read_to_string(result_path)
        .map_err(|error| format!("read {}: {error}", result_path.display()))?;
    let value: Value = serde_json::from_str(&text)
        .map_err(|error| format!("parse {}: {error}", result_path.display()))?;
    check_keys(&value)?;
    let record: Record = serde_json::from_value(value)
        .map_err(|error| format!("{}: {error}", result_path.display()))?;
    let interaction_events = match interactions_path {
        Some(path) => Some(events::read_dir(path)?),
        None => None,
    };
    check_record(&record, head_sha, interaction_events.as_deref())?;

    if let Some(latest) = latest_path.filter(|path| path.exists()) {
        {
            let metadata = fs::metadata(latest)
                .map_err(|error| format!("read {}: {error}", latest.display()))?;
            if metadata.len() > MAX_BYTES {
                return Err(format!(
                    "{} is {} bytes; the maximum is {MAX_BYTES}",
                    latest.display(),
                    metadata.len()
                ));
            }
            let text = fs::read_to_string(latest)
                .map_err(|error| format!("read {}: {error}", latest.display()))?;
            let value: Value = serde_json::from_str(&text)
                .map_err(|error| format!("parse {}: {error}", latest.display()))?;
            check_keys(&value)?;
            let baseline: Record = serde_json::from_value(value)
                .map_err(|error| format!("{}: {error}", latest.display()))?;
            if baseline.schema != SCHEMA || baseline.suite != SUITE {
                return Err(format!(
                    "{} is not a {SCHEMA} {SUITE} record",
                    latest.display()
                ));
            }
            check_baseline(&baseline)?;
            match baseline.override_key.as_deref() {
                Some(key) => {
                    let path = override_path.ok_or_else(|| {
                        format!(
                            "{} names override {key}, but no --override file was provided",
                            latest.display()
                        )
                    })?;
                    crate::force::Override::load(path)?.check(
                        &baseline.head_sha,
                        key,
                        &baseline.status,
                    )?;
                }
                None if override_path.is_some() => {
                    return Err(format!(
                        "{} is not marked as forced; unexpected --override",
                        latest.display()
                    ));
                }
                None => {}
            }
        }
    }

    if allow_accept && !matches!(record.status.as_str(), "regression" | "rebaseline") {
        return Err(format!(
            "--allow-accept only accepts a regression or rebaseline record, got {}",
            record.status
        ));
    }
    Ok(())
}

fn check_keys(value: &Value) -> Result<(), String> {
    let object = value
        .as_object()
        .ok_or_else(|| "record is not a JSON object".to_string())?;
    for key in object.keys() {
        if !TOP_LEVEL.contains(&key.as_str()) {
            return Err(format!("unknown top-level key {key}"));
        }
    }
    for key in ["schema", "suite", "head_sha", "recorded_at", "status"] {
        if !object.get(key).is_some_and(Value::is_string) {
            return Err(format!("{key} must be a string"));
        }
    }
    Ok(())
}

fn check_record(
    record: &Record,
    head_sha: &str,
    interaction_events: Option<&[Event]>,
) -> Result<(), String> {
    if record.schema != SCHEMA {
        return Err(format!("schema is {}, expected {SCHEMA}", record.schema));
    }
    if record.suite != SUITE {
        return Err(format!("suite is {}, expected {SUITE}", record.suite));
    }
    if record.head_sha != head_sha {
        return Err(format!(
            "head_sha {} does not match {head_sha}",
            record.head_sha
        ));
    }
    if !STATUSES.contains(&record.status.as_str()) {
        return Err(format!("unknown status {}", record.status));
    }
    check_fingerprints(&record.fingerprints.suite, "fingerprints.suite")?;
    check_fingerprints(&record.fingerprints.events, "fingerprints.events")?;

    if record.metrics.is_empty() && record.interactions.is_empty() && record.launch.is_empty() {
        return Err("record has no metrics, interactions or launch samples".to_string());
    }
    if record.runner.image.is_empty() || record.runner.image == "unknown" {
        return Err("runner image is empty".to_string());
    }
    if !record.metrics.is_empty() && !record.config.corpus.is_empty() {
        let corpus: BTreeSet<&str> = record.config.corpus.iter().map(String::as_str).collect();
        let actual: BTreeSet<&str> = record.metrics.keys().map(String::as_str).collect();
        let extra: Vec<&str> = actual.difference(&corpus).copied().collect();
        if !corpus.is_subset(&actual) || extra.iter().any(|key| *key != AGGREGATE) {
            return Err("metrics do not match config.corpus".to_string());
        }
    }
    if !matches!(
        record.frames.as_str(),
        "present" | "missing" | "partial" | "unknown"
    ) {
        return Err(format!("unknown frames value {}", record.frames));
    }

    let known_arms: BTreeSet<&str> = STAGE_ARMS.iter().copied().chain(["total"]).collect();
    for (article, entry) in &record.metrics {
        if entry.arms.is_empty() {
            return Err(format!("{article} has no arms"));
        }
        if !entry.arms.contains_key("total") {
            return Err(format!("{article} has no derived total arm"));
        }
        for (arm, stat) in &entry.arms {
            if !known_arms.contains(arm.as_str()) {
                return Err(format!("unknown arm {arm} in {article}"));
            }
            check_stat(stat, &format!("{article}/{arm}"))?;
        }
        if entry.bytes == 0 && entry.words == 0 && article != AGGREGATE {
            return Err(format!("{article} has no size fields"));
        }
    }
    check_aggregate(record)?;

    let known_interactions: BTreeSet<&str> = INTERACTION_KINDS
        .iter()
        .copied()
        .chain(DERIVED_INTERACTIONS)
        .collect();
    for (kind, stat) in &record.interactions {
        if !known_interactions.contains(kind.as_str()) {
            return Err(format!("unknown interaction {kind}"));
        }
        check_stat(stat, kind)?;
    }

    for (key, stat) in &record.launch {
        if key != "first_frame" {
            return Err(format!("unknown launch metric {key}"));
        }
        check_stat(stat, key)?;
    }

    check_sets(record)?;
    check_frames(record)?;
    check_counters(record, interaction_events)?;
    check_baseline(record)?;
    Ok(())
}

fn check_counters(record: &Record, interaction_events: Option<&[Event]>) -> Result<(), String> {
    for key in record.counters.keys() {
        if !FRAME_COUNTERS.contains(&key.as_str()) {
            return Err(format!("unknown counter {key}"));
        }
    }
    let recomputed = interaction_events
        .map(|events| crate::result::frame_counters(events, record.config.interaction_warmups));
    for (key, stat_key) in [
        (crate::result::TAP_FRAMES_OVER_BUDGET, "tap.longestGap"),
        (crate::result::SCRUB_FRAMES_OVER_BUDGET, "scrub.longestGap"),
    ] {
        let Some(counter) = record.counters.get(key) else {
            continue;
        };
        if counter.over > counter.n {
            return Err(format!(
                "{key} counts more over-budget windows than windows"
            ));
        }
        let Some(stat) = record.interactions.get(stat_key) else {
            return Err(format!("{key} has no {stat_key} samples"));
        };
        if stat.n != counter.n {
            return Err(format!(
                "{key} window count {} does not match {stat_key} n {}",
                counter.n, stat.n
            ));
        }
        if let Some(recomputed) = &recomputed
            && let Some(expected) = recomputed.get(key)
            && expected != counter
        {
            return Err(format!(
                "{key} is {}/{} but the raw telemetry has {}/{}",
                counter.over, counter.n, expected.over, expected.n
            ));
        }
        if counter.over == 0 && stat.max > crate::result::FRAME_BUDGET_MS {
            return Err(format!(
                "{key} says no window is over budget but its max is"
            ));
        }
        if counter.over == counter.n && stat.min <= crate::result::FRAME_BUDGET_MS {
            return Err(format!(
                "{key} says every window is over budget but its min is not"
            ));
        }
    }
    Ok(())
}

fn check_aggregate(record: &Record) -> Result<(), String> {
    let Some(stored) = record.metrics.get(AGGREGATE) else {
        return Ok(());
    };
    let articles: Vec<&ArticleMetrics> = record
        .metrics
        .iter()
        .filter(|(article, _)| article.as_str() != AGGREGATE)
        .map(|(_, entry)| entry)
        .collect();
    if articles.is_empty() {
        return Err("aggregate article has no corpus articles".to_string());
    }
    let expected = aggregate_metrics(articles);
    for (arm, want) in &expected.arms {
        let Some(got) = stored.arms.get(arm) else {
            return Err(format!("{AGGREGATE} is missing the {arm} arm"));
        };
        if got.n != want.n {
            return Err(format!("{AGGREGATE}/{arm} has the wrong sample count"));
        }
        for (field, got, want) in [
            ("p50", got.p50, want.p50),
            ("p95", got.p95, want.p95),
            ("min", got.min, want.min),
            ("max", got.max, want.max),
        ] {
            if !close(got, want) {
                return Err(format!(
                    "{AGGREGATE}/{arm} {field} does not match the corpus aggregate"
                ));
            }
        }
    }
    for arm in stored.arms.keys() {
        if !expected.arms.contains_key(arm) {
            return Err(format!("{AGGREGATE} has an unknown aggregate arm {arm}"));
        }
    }
    if stored.bytes != 0 || stored.words != 0 {
        return Err(format!("{AGGREGATE} must not carry size fields"));
    }
    Ok(())
}

/// Relative tolerance for a recomputed aggregate. A serialised f64 keeps every
/// significant bit, so this only forgives formatting, not a real mismatch.
fn close(left: f64, right: f64) -> bool {
    (left - right).abs() <= 1e-9 * left.abs().max(right.abs()).max(1.0)
}

fn check_sets(record: &Record) -> Result<(), String> {
    if record.sets.events.is_empty() {
        return Err("sets.events is empty".to_string());
    }
    let arms: BTreeSet<String> = record
        .metrics
        .values()
        .flat_map(|article| article.arms.keys().cloned())
        .collect();
    let declared: BTreeSet<&str> = record.sets.arms.iter().map(String::as_str).collect();
    let actual: BTreeSet<&str> = arms.iter().map(String::as_str).collect();
    if declared != actual {
        return Err("sets.arms does not match the metric arms".to_string());
    }
    let interactions: BTreeSet<&str> = record.interactions.keys().map(String::as_str).collect();
    let declared: BTreeSet<&str> = record
        .sets
        .interactions
        .iter()
        .map(String::as_str)
        .collect();
    if declared != interactions {
        return Err("sets.interactions does not match the interaction series".to_string());
    }
    let launch: BTreeSet<&str> = record.launch.keys().map(String::as_str).collect();
    let declared: BTreeSet<&str> = record.sets.launch.iter().map(String::as_str).collect();
    if declared != launch {
        return Err("sets.launch does not match the launch series".to_string());
    }
    for event in &record.sets.events {
        if !valid_event_name(event) {
            return Err(format!("invalid event name {event}"));
        }
        if crate::result::ENVIRONMENT_EVENTS.contains(&event.as_str()) {
            return Err(format!("environment event {event} must not be in the set"));
        }
    }
    Ok(())
}

fn check_frames(record: &Record) -> Result<(), String> {
    let optional = ["tap.tapToState", "tap.longestGap", "scrub.longestGap"];
    let present = optional
        .iter()
        .filter(|key| record.interactions.contains_key(**key))
        .count();
    match record.frames.as_str() {
        "missing" if present != 0 => {
            Err("frames is missing but frame series are present".to_string())
        }
        "present" if present != optional.len() => {
            Err("frames is present but a frame series is missing".to_string())
        }
        "partial" if present == 0 || present == optional.len() => {
            Err("frames is partial but the frame series are all present or all absent".to_string())
        }
        "unknown" if present != 0 => {
            Err("frames is unknown but frame series are present".to_string())
        }
        _ => Ok(()),
    }
}

fn valid_event_name(name: &str) -> bool {
    let mut parts = name.split('.');
    let Some(first) = parts.next() else {
        return false;
    };
    if parts.clone().next().is_none() {
        return false;
    }
    std::iter::once(first).chain(parts).all(|part| {
        let mut chars = part.chars();
        matches!(chars.next(), Some(first) if first.is_ascii_lowercase())
            && chars.all(|ch| ch.is_ascii_lowercase() || ch.is_ascii_digit() || ch == '_')
    })
}

fn check_baseline(record: &Record) -> Result<(), String> {
    for (scope, series) in &record.baseline {
        for (name, entry) in series {
            if !entry.p50.is_finite()
                || !entry.p95.is_finite()
                || entry.p50 < 0.0
                || entry.p95 < 0.0
            {
                return Err(format!("baseline {scope}/{name} has a bad statistic"));
            }
            if entry.runs == 0 {
                return Err(format!("baseline {scope}/{name} has no runs"));
            }
            if !entry.mad_p50.is_finite() || entry.mad_p50 < 0.0 {
                return Err(format!("baseline {scope}/{name} has a bad MAD"));
            }
        }
    }
    for row in &record.history {
        if row.arm.is_empty() {
            return Err("history row has no arm".to_string());
        }
        let known = match row.scope.as_str() {
            "stage" => {
                row.article.is_some()
                    && STAGE_ARMS
                        .iter()
                        .copied()
                        .chain(["total"])
                        .any(|arm| arm == row.arm)
            }
            "interactions" => {
                row.article.is_none()
                    && INTERACTION_KINDS
                        .iter()
                        .copied()
                        .chain(DERIVED_INTERACTIONS)
                        .any(|arm| arm == row.arm)
            }
            "launch" => row.article.is_none() && row.arm == "first_frame",
            _ => false,
        };
        if !known {
            return Err("history row has an unknown scope or arm".to_string());
        }
        if !row.p50.is_finite() || !row.p95.is_finite() || row.p50 < 0.0 || row.p95 < 0.0 {
            return Err("history row has a bad statistic".to_string());
        }
    }
    Ok(())
}

fn check_stat(stat: &crate::stats::StatBlock, label: &str) -> Result<(), String> {
    if stat.unit != "ms" {
        return Err(format!("{label} unit is {}, expected ms", stat.unit));
    }
    if stat.n == 0 {
        return Err(format!("{label} has no samples"));
    }
    for (name, value) in [
        ("p50", stat.p50),
        ("p95", stat.p95),
        ("min", stat.min),
        ("max", stat.max),
        ("mad_p50", stat.mad_p50),
    ] {
        if !value.is_finite() || value < 0.0 {
            return Err(format!("{label} {name} is not a non-negative number"));
        }
    }
    if !(stat.min <= stat.p50 && stat.p50 <= stat.p95 && stat.p95 <= stat.max) {
        return Err(format!(
            "{label} statistics are not ordered min <= p50 <= p95 <= max"
        ));
    }
    if stat.n > 1_000_000 {
        return Err(format!("{label} has an implausible sample count"));
    }
    Ok(())
}

fn check_fingerprints(value: &str, label: &str) -> Result<(), String> {
    let Some(hex) = value.strip_prefix("sha256:") else {
        return Err(format!("{label} must start with sha256:"));
    };
    if hex.len() != 64 || !hex.chars().all(|ch| ch.is_ascii_hexdigit()) {
        return Err(format!("{label} is not a SHA-256 hex digest"));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{MAX_BYTES, verify, verify_with_telemetry};
    use crate::result::{
        AGGREGATE, ArticleMetrics, Config, Fingerprints, Record, RunInfo, Runner, SCHEMA, SUITE,
    };
    use crate::stats::StatBlock;
    use std::collections::BTreeMap;
    use std::path::PathBuf;

    fn stat() -> StatBlock {
        StatBlock {
            unit: "ms".to_string(),
            n: 20,
            p50: 1.0,
            p95: 1.0,
            min: 1.0,
            max: 1.0,
            mad_p50: 0.0,
            unstable: false,
        }
    }

    fn record(status: &str) -> Record {
        let mut arms = BTreeMap::new();
        for arm in super::STAGE_ARMS {
            arms.insert(arm.to_string(), stat());
        }
        arms.insert("total".to_string(), stat());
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
            head_sha: "abc1234".to_string(),
            recorded_at: "2026-01-01T00:00:00Z".to_string(),
            run: RunInfo::default(),
            runner: Runner {
                image: "img".to_string(),
                ..Runner::default()
            },
            config: Config {
                corpus: vec!["004-averages".to_string()],
                ..Config::default()
            },
            fingerprints: Fingerprints {
                suite: format!("sha256:{}", "a".repeat(64)),
                events: format!("sha256:{}", "b".repeat(64)),
            },
            metrics,
            interactions: BTreeMap::new(),
            counters: BTreeMap::new(),
            launch: BTreeMap::new(),
            baseline: BTreeMap::new(),
            history: Vec::new(),
            status: status.to_string(),
            override_key: None,
            frames: "unknown".to_string(),
            sets: crate::result::Sets {
                arms: super::STAGE_ARMS
                    .iter()
                    .copied()
                    .chain(["total"])
                    .map(str::to_string)
                    .collect(),
                events: vec!["probe.sample".to_string()],
                interactions: Vec::new(),
                launch: Vec::new(),
            },
        }
    }

    fn write(name: &str, text: &str) -> PathBuf {
        let path = std::env::temp_dir().join(format!(
            "telemetrybench-verify-{name}-{}.json",
            std::process::id()
        ));
        std::fs::write(&path, text).unwrap();
        path
    }

    #[test]
    fn a_valid_record_passes() {
        let path = write("valid", &serde_json::to_string(&record("pass")).unwrap());
        verify(&path, None, None, "abc1234", false).unwrap();
    }

    fn record_with_aggregate() -> Record {
        let mut record = record("pass");
        let articles: Vec<&ArticleMetrics> = record.metrics.values().collect();
        record.metrics.insert(
            AGGREGATE.to_string(),
            crate::result::aggregate_metrics(articles),
        );
        record
    }

    #[test]
    fn a_record_with_the_derived_aggregate_passes() {
        let path = write(
            "aggregate",
            &serde_json::to_string(&record_with_aggregate()).unwrap(),
        );
        verify(&path, None, None, "abc1234", false).unwrap();
    }

    #[test]
    fn a_drifted_aggregate_is_rejected() {
        let mut record = record_with_aggregate();
        let stat = record
            .metrics
            .get_mut(AGGREGATE)
            .unwrap()
            .arms
            .get_mut("extract")
            .unwrap();
        for value in [&mut stat.p50, &mut stat.p95, &mut stat.min, &mut stat.max] {
            *value *= 1.01;
        }
        let path = write("aggregate-drift", &serde_json::to_string(&record).unwrap());
        let error = verify(&path, None, None, "abc1234", false).unwrap_err();
        assert!(error.contains("all/extract p50"), "{error}");
    }

    #[test]
    fn a_rounding_sized_aggregate_difference_passes() {
        let mut record = record_with_aggregate();
        let stat = record
            .metrics
            .get_mut(AGGREGATE)
            .unwrap()
            .arms
            .get_mut("extract")
            .unwrap();
        for value in [&mut stat.p50, &mut stat.p95, &mut stat.min, &mut stat.max] {
            *value += 5e-10;
        }
        let path = write(
            "aggregate-rounding",
            &serde_json::to_string(&record).unwrap(),
        );
        verify(&path, None, None, "abc1234", false).unwrap();
    }

    #[test]
    fn an_unknown_aggregate_arm_is_rejected() {
        let mut record = record_with_aggregate();
        record
            .metrics
            .get_mut(AGGREGATE)
            .unwrap()
            .arms
            .insert("invented".to_string(), stat());
        let path = write("aggregate-arm", &serde_json::to_string(&record).unwrap());
        assert!(verify(&path, None, None, "abc1234", false).is_err());
    }

    #[test]
    fn a_stray_metrics_key_is_rejected() {
        let mut record = record("pass");
        let extra = record.metrics["004-averages"].clone();
        record.metrics.insert("005-other".to_string(), extra);
        let path = write("stray", &serde_json::to_string(&record).unwrap());
        assert!(verify(&path, None, None, "abc1234", false).is_err());
    }

    #[test]
    fn a_record_without_sets_is_rejected() {
        let mut value = serde_json::to_value(record("pass")).unwrap();
        value.as_object_mut().unwrap().remove("sets");
        let path = write("nosets", &serde_json::to_string(&value).unwrap());
        assert!(verify(&path, None, None, "abc1234", false).is_err());
    }

    #[test]
    fn a_malformed_record_is_rejected() {
        let path = write("malformed", "{ not json");
        assert!(verify(&path, None, None, "abc1234", false).is_err());
    }

    #[test]
    fn a_mismatched_head_sha_is_rejected() {
        let path = write("sha", &serde_json::to_string(&record("pass")).unwrap());
        assert!(verify(&path, None, None, "def5678", false).is_err());
    }

    #[test]
    fn an_unknown_arm_is_rejected() {
        let mut value = serde_json::to_value(record("pass")).unwrap();
        value["metrics"]["004-averages"]["invented"] = serde_json::to_value(stat()).unwrap();
        let path = write("arm", &serde_json::to_string(&value).unwrap());
        assert!(verify(&path, None, None, "abc1234", false).is_err());
    }

    #[test]
    fn an_invalid_event_name_is_rejected() {
        let mut value = serde_json::to_value(record("pass")).unwrap();
        value["sets"]["events"] = serde_json::json!(["Bad-Name"]);
        let path = write("event", &serde_json::to_string(&value).unwrap());
        assert!(verify(&path, None, None, "abc1234", false).is_err());
    }

    #[test]
    fn an_oversized_record_is_rejected() {
        let path = write("large", &"x".repeat(MAX_BYTES as usize + 1));
        let error = verify(&path, None, None, "abc1234", false).unwrap_err();
        assert!(error.contains("maximum"));
    }

    #[test]
    fn allow_accept_rejects_a_passing_record() {
        let path = write(
            "allow-pass",
            &serde_json::to_string(&record("pass")).unwrap(),
        );
        assert!(verify(&path, None, None, "abc1234", true).is_err());
    }

    #[test]
    fn allow_accept_accepts_a_regression() {
        let path = write(
            "allow-regression",
            &serde_json::to_string(&record("regression")).unwrap(),
        );
        verify(&path, None, None, "abc1234", true).unwrap();
    }

    #[test]
    fn a_forced_pointer_needs_its_sidecar() {
        let mut latest = record("unstable");
        latest.override_key = Some("benchmarks/v1/records/overrides/abc1234.json".to_string());
        let latest = write("forced-latest", &serde_json::to_string(&latest).unwrap());
        let result = write(
            "forced-result",
            &serde_json::to_string(&record("unstable")).unwrap(),
        );

        let error = verify(&result, Some(&latest), None, "abc1234", false).unwrap_err();
        assert!(error.contains("no --override"));

        let sidecar = crate::force::build_at(
            &record("unstable"),
            1,
            "https://example.test/run/1",
            "runner image changed",
            "owner",
            "2026-01-01T00:00:00Z",
        )
        .unwrap();
        let sidecar_path = std::env::temp_dir().join(format!(
            "telemetrybench-verify-forced-sidecar-{}.json",
            std::process::id()
        ));
        sidecar.write(&sidecar_path).unwrap();
        verify(
            &result,
            Some(&latest),
            Some(&sidecar_path),
            "abc1234",
            false,
        )
        .unwrap();
    }

    #[test]
    fn a_forced_pointer_rejects_a_sidecar_for_another_head() {
        let mut latest = record("unstable");
        latest.override_key = Some("benchmarks/v1/records/overrides/abc1234.json".to_string());
        let latest = write(
            "forced-mismatch-latest",
            &serde_json::to_string(&latest).unwrap(),
        );
        let result = write(
            "forced-mismatch-result",
            &serde_json::to_string(&record("unstable")).unwrap(),
        );

        let sidecar = crate::force::build_at(
            &record("unstable"),
            1,
            "https://example.test/run/1",
            "runner image changed",
            "owner",
            "2026-01-01T00:00:00Z",
        )
        .unwrap();
        let mut value = serde_json::to_value(sidecar).unwrap();
        value["head_sha"] = serde_json::json!("def5678");
        let sidecar_path = std::env::temp_dir().join(format!(
            "telemetrybench-verify-forced-mismatch-{}.json",
            std::process::id()
        ));
        std::fs::write(&sidecar_path, serde_json::to_string(&value).unwrap()).unwrap();

        let error = verify(
            &result,
            Some(&latest),
            Some(&sidecar_path),
            "abc1234",
            false,
        )
        .unwrap_err();
        assert!(error.contains("does not match"));
    }

    #[test]
    fn an_old_record_with_drops_still_verifies() {
        let mut value = serde_json::to_value(record("measured")).unwrap();
        value["metrics"]["004-averages"]["extract"]["drops"] = serde_json::json!(3);
        let path = write("old-drops", &serde_json::to_string(&value).unwrap());
        verify(&path, None, None, "abc1234", false).unwrap();
    }

    #[test]
    fn counters_are_recomputed_from_the_raw_windows() {
        let text = "\
{\"t\":1.0,\"session\":\"S\",\"event\":\"frame.tap_window\",\"fields\":{\"tapToStateMs\":\"0.1\",\"longestGapMs\":\"10\"}}
{\"t\":1.1,\"session\":\"S\",\"event\":\"benchmark.interaction\",\"fields\":{\"kind\":\"play\",\"ms\":\"0.1\",\"outcome\":\"ok\"}}
{\"t\":2.0,\"session\":\"S\",\"event\":\"frame.tap_window\",\"fields\":{\"tapToStateMs\":\"0.1\",\"longestGapMs\":\"20\"}}
{\"t\":2.1,\"session\":\"S\",\"event\":\"benchmark.interaction\",\"fields\":{\"kind\":\"pause\",\"ms\":\"0.1\",\"outcome\":\"ok\"}}
{\"t\":3.0,\"session\":\"S\",\"event\":\"frame.scrub_window\",\"fields\":{\"longestGapMs\":\"10\"}}
{\"t\":3.1,\"session\":\"S\",\"event\":\"frame.scrub_window\",\"fields\":{\"longestGapMs\":\"20\"}}
";
        let events =
            crate::events::parse_jsonl(text, std::path::Path::new("counters.jsonl")).unwrap();
        let mut record = record("measured");
        record.config.interaction_warmups = 0;
        for (key, p50, p95) in [
            ("tap.longestGap", 10.0, 20.0),
            ("scrub.longestGap", 10.0, 20.0),
        ] {
            let mut stat = stat();
            stat.n = 2;
            stat.p50 = p50;
            stat.p95 = p95;
            stat.min = p50;
            stat.max = p95;
            record.interactions.insert(key.to_string(), stat);
        }
        let counter = crate::result::CounterBlock { n: 2, over: 1 };
        record.counters.insert(
            crate::result::TAP_FRAMES_OVER_BUDGET.to_string(),
            counter.clone(),
        );
        record
            .counters
            .insert(crate::result::SCRUB_FRAMES_OVER_BUDGET.to_string(), counter);
        super::check_counters(&record, Some(&events)).unwrap();

        record
            .counters
            .get_mut(crate::result::TAP_FRAMES_OVER_BUDGET)
            .unwrap()
            .over = 0;
        let error = super::check_counters(&record, Some(&events)).unwrap_err();
        assert!(error.contains("raw telemetry"), "{error}");
    }

    #[test]
    fn an_old_record_without_counters_verifies() {
        let path = write(
            "old-no-counters",
            &serde_json::to_string(&record("measured")).unwrap(),
        );
        verify(&path, None, None, "abc1234", false).unwrap();

        let raw = std::env::temp_dir().join(format!(
            "telemetrybench-verify-old-raw-{}",
            std::process::id()
        ));
        std::fs::create_dir_all(&raw).unwrap();
        std::fs::write(
            raw.join("telemetry.jsonl"),
            "{\"t\":1.0,\"session\":\"S\",\"event\":\"frame.scrub_window\",\"fields\":{\"longestGapMs\":\"20\"}}\n",
        )
        .unwrap();
        verify_with_telemetry(&path, None, None, "abc1234", false, Some(&raw)).unwrap();
    }
}
