//! The published benchmark schema.
//!
//! This document is generated from the same constants that `result`, `compare`
//! and `verify` use, so the bucket can never describe an arm or an event that
//! the tool does not accept. It is written once to
//! `benchmarks/v1/schema.json` and is not under the expiring record prefix.

use std::fs;
use std::path::Path;

use serde_json::{Value, json};

use crate::result::{
    AGGREGATE, CORPUS, DERIVATION_VERSION, ENVIRONMENT_EVENTS, FRAME_COUNTERS, GATE_ARMS,
    INTERACTION_KINDS, SCHEMA, STAGE_ARMS, SUITE, TOOL_VERSION, TOTAL_COMPONENTS,
};
use crate::verify::DERIVED_INTERACTIONS;

/// The only accepted telemetry name shape: `<category>.<event>`, both parts
/// lower_snake_case.
pub const EVENT_PATTERN: &str = "^[a-z][a-z0-9_]*(\\.[a-z][a-z0-9_]*)+$";

/// Keys every statistic block carries.
pub const STAT_FIELDS: [&str; 8] = [
    "unit", "n", "p50", "p95", "min", "max", "mad_p50", "unstable",
];
pub const COUNTER_FIELDS: [&str; 2] = ["n", "over"];

/// Size fields on each per-article metric entry.
pub const ARTICLE_FIELDS: [&str; 6] = ["words", "blocks", "bytes", "nodes", "sentences", "wpb"];

pub fn document() -> Value {
    let mut stage_arms: Vec<&str> = STAGE_ARMS.to_vec();
    stage_arms.push("total");
    stage_arms.sort_unstable();

    json!({
        "schema": SCHEMA,
        "suite": SUITE,
        "tool": TOOL_VERSION,
        "derivation": DERIVATION_VERSION,
        "records": {
            "current": "one result, as measured; not published",
            "main": "records/main/<head_sha>.json",
            "accepted": "records/accepted/<head_sha>.json",
            "overrides": "records/overrides/<head_sha>.json",
            "latest": "latest.json",
            "schema": "schema.json",
        },
        "stage": {
            "arms": stage_arms,
            "components": TOTAL_COMPONENTS,
            "derived": ["total"],
            "gating": "p50",
            "warning_only": ["p95"],
            "gate_arms": GATE_ARMS,
            "aggregate_article": AGGREGATE,
            "aggregate_method": "geometric mean across the corpus, per stage arm",
        },
        "article": {
            "fields": ARTICLE_FIELDS,
            "stat_fields": STAT_FIELDS,
        },
        "interactions": {
            "driver": INTERACTION_KINDS,
            "derived": DERIVED_INTERACTIONS,
            "stat_fields": STAT_FIELDS,
        },
        "counters": {
            "series": FRAME_COUNTERS,
            "fields": COUNTER_FIELDS,
            "budget_ms": crate::result::FRAME_BUDGET_MS,
        },
        "launch": {
            "series": ["first_frame"],
            "stat_fields": STAT_FIELDS,
        },
        "corpus": CORPUS,
        "event": {
            "pattern": EVENT_PATTERN,
            "environment_allowlist": ENVIRONMENT_EVENTS,
        },
        "accepted": {
            "statuses": crate::accept::ACCEPTED_STATUSES,
            "fields": [
                "head_sha", "status", "reason", "accepted_by", "accepted_at",
                "accepted_run"
            ],
            "reason_max_chars": crate::accept::MAX_REASON_CHARS,
        },
        "override": {
            "schema": crate::force::SCHEMA,
            "fields": [
                "head_sha", "run_id", "run_url", "reason", "actor", "recorded_at",
                "status"
            ],
            "reason_max_chars": crate::force::MAX_REASON_CHARS,
        },
        "statuses": [
            "measured", "pass", "warn", "bootstrap", "regression", "rebaseline",
            "unstable", "insufficient", "accepted"
        ],
        "frames": ["present", "missing", "partial", "unknown"],
    })
}

pub fn write(path: &Path) -> Result<(), String> {
    let value = document();
    // `serde_json::Map` keeps keys sorted, so an unchanged schema serialises to
    // the same bytes and a re-publish cannot look like a change.
    let text = serde_json::to_string_pretty(&value)
        .map_err(|error| format!("serialise schema: {error}"))?;
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)
            .map_err(|error| format!("create {}: {error}", parent.display()))?;
    }
    fs::write(path, text + "\n").map_err(|error| format!("write {}: {error}", path.display()))
}

#[cfg(test)]
mod tests {
    use super::{EVENT_PATTERN, document};
    use crate::result::{
        AGGREGATE, CORPUS, ENVIRONMENT_EVENTS, GATE_ARMS, STAGE_ARMS, TOTAL_COMPONENTS,
    };
    use crate::verify::DERIVED_INTERACTIONS;

    #[test]
    fn names_every_stage_arm_and_component() {
        let value = document();
        let arms = value["stage"]["arms"].as_array().unwrap();
        for arm in STAGE_ARMS {
            assert!(arms.iter().any(|value| value == arm), "missing arm {arm}");
        }
        assert!(arms.iter().any(|value| value == "total"));
        let components = value["stage"]["components"].as_array().unwrap();
        assert_eq!(components.len(), TOTAL_COMPONENTS.len());
    }

    #[test]
    fn names_the_reserved_aggregate_article() {
        let value = document();
        assert_eq!(value["stage"]["aggregate_article"], AGGREGATE);
        let gate_arms = value["stage"]["gate_arms"].as_array().unwrap();
        assert_eq!(gate_arms.len(), GATE_ARMS.len());
        for arm in GATE_ARMS {
            assert!(
                gate_arms.iter().any(|value| value == arm),
                "missing gate arm {arm}"
            );
        }
        assert!(!CORPUS.contains(&AGGREGATE));
    }

    #[test]
    fn names_every_derived_interaction_and_environment_event() {
        let value = document();
        let derived = value["interactions"]["derived"].as_array().unwrap();
        assert_eq!(derived.len(), DERIVED_INTERACTIONS.len());
        let allowlist = value["event"]["environment_allowlist"].as_array().unwrap();
        for event in ENVIRONMENT_EVENTS {
            assert!(
                allowlist.iter().any(|value| value == event),
                "missing environment event {event}"
            );
        }
        assert_eq!(value["event"]["pattern"], EVENT_PATTERN);
    }

    #[test]
    fn names_the_frame_counters_and_fields() {
        let value = document();
        assert_eq!(
            value["counters"]["series"],
            serde_json::json!(super::FRAME_COUNTERS)
        );
        assert_eq!(
            value["counters"]["fields"],
            serde_json::json!(super::COUNTER_FIELDS)
        );
        assert_eq!(
            value["counters"]["budget_ms"],
            serde_json::json!(crate::result::FRAME_BUDGET_MS)
        );
    }

    #[test]
    fn names_the_accept_shape_that_compare_reads() {
        let value = document();
        assert_eq!(value["accepted"]["statuses"][0], "regression");
        assert_eq!(value["accepted"]["statuses"][1], "rebaseline");
        assert_eq!(value["records"]["main"], "records/main/<head_sha>.json");
        assert_eq!(
            value["records"]["accepted"],
            "records/accepted/<head_sha>.json"
        );
    }
}
