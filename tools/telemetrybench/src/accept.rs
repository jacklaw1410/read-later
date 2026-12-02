//! Write the small acceptance record that suppresses one regression.
//!
//! The accept workflow checks a result with `verify --allow-accept` first, then
//! calls this module. Keeping the shape here, next to `load_accepted`, means a
//! writer and a reader cannot drift apart in YAML.

use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::result::Record;

/// The only classes an acceptance may suppress. A passing run needs no
/// acceptance, and an unstable or short run is never excused.
pub const ACCEPTED_STATUSES: [&str; 2] = ["regression", "rebaseline"];

/// The `reason` is shown to the next reviewer, so it must say something.
pub const MAX_REASON_CHARS: usize = 500;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Acceptance {
    pub head_sha: String,
    pub status: String,
    pub reason: String,
    pub accepted_by: String,
    pub accepted_at: String,
    pub accepted_run: String,
}

/// Build an acceptance for a verified result. `accepted_at` is passed in so a
/// test can pin the clock.
pub fn build_at(
    result: &Record,
    accepted_by: &str,
    reason: &str,
    accepted_run: &str,
    accepted_at: &str,
) -> Result<Acceptance, String> {
    if !ACCEPTED_STATUSES.contains(&result.status.as_str()) {
        return Err(format!(
            "only a regression or rebaseline can be accepted, got {}",
            result.status
        ));
    }
    if result.head_sha.trim().is_empty() {
        return Err("the result has no head_sha".to_string());
    }
    let accepted_by = accepted_by.trim();
    if accepted_by.is_empty() {
        return Err("--accepted-by must not be empty".to_string());
    }
    let reason = reason.trim();
    if reason.is_empty() {
        return Err("--reason must not be empty".to_string());
    }
    let chars = reason.chars().count();
    if chars > MAX_REASON_CHARS {
        return Err(format!(
            "--reason has {chars} characters; the maximum is {MAX_REASON_CHARS}"
        ));
    }
    let accepted_run = accepted_run.trim();
    if accepted_run.is_empty() {
        return Err("--run must not be empty".to_string());
    }
    Ok(Acceptance {
        head_sha: result.head_sha.clone(),
        status: result.status.clone(),
        reason: reason.to_string(),
        accepted_by: accepted_by.to_string(),
        accepted_at: accepted_at.to_string(),
        accepted_run: accepted_run.to_string(),
    })
}

pub fn build(
    result: &Record,
    accepted_by: &str,
    reason: &str,
    accepted_run: &str,
) -> Result<Acceptance, String> {
    let now = chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true);
    build_at(result, accepted_by, reason, accepted_run, &now)
}

impl Acceptance {
    pub fn write(&self, path: &Path) -> Result<(), String> {
        let text = serde_json::to_string_pretty(self)
            .map_err(|error| format!("serialise acceptance: {error}"))?;
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)
                .map_err(|error| format!("create {}: {error}", parent.display()))?;
        }
        fs::write(path, text + "\n").map_err(|error| format!("write {}: {error}", path.display()))
    }
}

#[cfg(test)]
mod tests {
    use super::{ACCEPTED_STATUSES, MAX_REASON_CHARS, build_at};
    use crate::result::{Record, SCHEMA, SUITE};

    fn record(status: &str) -> Record {
        serde_json::from_value(serde_json::json!({
            "schema": SCHEMA,
            "suite": SUITE,
            "head_sha": "abc1234",
            "recorded_at": "2026-12-02T00:00:00Z",
            "run": {"id": 1, "attempt": 1, "url": "https://github.com/o/r/actions/runs/1"},
            "runner": {"label": "macos-15", "image": "20261201.1", "os": "15.0",
                       "arch": "arm64", "hw_model": "Mac16,1", "xcode": "26.0"},
            "config": {"stage_build": "release", "launch_build": "debug",
                       "stage_samples": 20, "stage_warmups": 2,
                       "interaction_samples": 20, "interaction_warmups": 3,
                       "launch_samples": 10, "launch_warmups": 2, "corpus": ["a"],
                       "interaction_text": "fixtures/bench/interaction.txt",
                       "voice": "scripted"},
            "fingerprints": {"suite": "sha256:aa", "events": "sha256:bb"},
            "metrics": {"a": {"words": 1, "blocks": 1, "bytes": 1, "nodes": 1,
                              "sentences": 1, "wpb": 1.0,
                              "extract": {"unit": "ms", "n": 1, "p50": 1.0, "p95": 1.0,
                                          "min": 1.0, "max": 1.0, "mad_p50": 0.0,
                                          "drops": 0, "unstable": false},
                              "total": {"unit": "ms", "n": 1, "p50": 1.0, "p95": 1.0,
                                        "min": 1.0, "max": 1.0, "mad_p50": 0.0,
                                        "drops": 0, "unstable": false}}},
            "status": status,
            "sets": {"arms": ["extract", "total"], "events": ["probe.sample"],
                     "interactions": [], "launch": []},
            "frames": "present"
        }))
        .unwrap()
    }

    fn accept(result: &Record) -> Result<super::Acceptance, String> {
        build_at(
            result,
            "reviewer",
            "runner image roll",
            "https://github.com/o/r/actions/runs/1",
            "2026-12-02T00:00:00Z",
        )
    }

    #[test]
    fn writes_the_review_fields_for_a_regression() {
        let acceptance = accept(&record("regression")).unwrap();
        assert_eq!(acceptance.head_sha, "abc1234");
        assert_eq!(acceptance.status, "regression");
        assert_eq!(acceptance.reason, "runner image roll");
        assert_eq!(acceptance.accepted_by, "reviewer");
        assert_eq!(acceptance.accepted_at, "2026-12-02T00:00:00Z");
        assert_eq!(
            acceptance.accepted_run,
            "https://github.com/o/r/actions/runs/1"
        );
    }

    #[test]
    fn accepts_a_rebaseline_too() {
        let acceptance = accept(&record("rebaseline")).unwrap();
        assert_eq!(acceptance.status, "rebaseline");
        assert_eq!(ACCEPTED_STATUSES.len(), 2);
    }

    #[test]
    fn rejects_a_status_that_is_not_a_failure() {
        for status in [
            "pass",
            "warn",
            "bootstrap",
            "unstable",
            "insufficient",
            "accepted",
        ] {
            assert!(accept(&record(status)).is_err(), "{status} was accepted");
        }
    }

    #[test]
    fn rejects_an_empty_reason_or_reviewer() {
        let result = record("regression");
        assert!(build_at(&result, "reviewer", "   ", "run", "2026-12-02T00:00:00Z").is_err());
        assert!(build_at(&result, " ", "why", "run", "2026-12-02T00:00:00Z").is_err());
        assert!(build_at(&result, "reviewer", "why", " ", "2026-12-02T00:00:00Z").is_err());
    }

    #[test]
    fn rejects_an_overlong_reason() {
        let result = record("regression");
        let reason = "x".repeat(MAX_REASON_CHARS + 1);
        assert!(build_at(&result, "reviewer", &reason, "run", "2026-12-02T00:00:00Z").is_err());
        let reason = "x".repeat(MAX_REASON_CHARS);
        assert!(build_at(&result, "reviewer", &reason, "run", "2026-12-02T00:00:00Z").is_ok());
    }

    #[test]
    fn round_trips_through_the_reader_shape() {
        let acceptance = accept(&record("regression")).unwrap();
        let value = serde_json::to_value(&acceptance).unwrap();
        assert_eq!(value["head_sha"], "abc1234");
        assert_eq!(value["accepted_by"], "reviewer");
        assert_eq!(
            value["accepted_run"],
            "https://github.com/o/r/actions/runs/1"
        );
        assert!(value.get("status").is_some());
        assert!(value.get("reason").is_some());
        assert!(value.get("accepted_at").is_some());
    }
}
