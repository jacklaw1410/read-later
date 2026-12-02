//! Write the immutable sidecar that records a forced pointer move.
//!
//! A forced move is the only path that installs a run whose re-judged status is
//! `unstable` or `insufficient`. The main record stays the measurement; this
//! sidecar carries why the owner moved the pointer and who did it.

use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::result::Record;

pub const SCHEMA: &str = "rl-benchmark-override-1";
pub const MAX_REASON_CHARS: usize = 500;
const MAX_BYTES: u64 = 65_536;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Override {
    pub schema: String,
    pub head_sha: String,
    pub run_id: u64,
    pub run_url: String,
    pub reason: String,
    pub actor: String,
    pub recorded_at: String,
    pub status: String,
}

/// Build an override for a verified result. `recorded_at` is passed in so a
/// caller can pin the timestamp in a test.
pub fn build_at(
    result: &Record,
    run_id: u64,
    run_url: &str,
    reason: &str,
    actor: &str,
    recorded_at: &str,
) -> Result<Override, String> {
    if result.head_sha.is_empty() {
        return Err("the result has no head_sha".to_string());
    }
    if result.status.is_empty() {
        return Err("the result has no status".to_string());
    }
    if run_id == 0 {
        return Err("--run-id must be a positive run id".to_string());
    }
    let run_url = run_url.trim();
    if !run_url.starts_with("https://") {
        return Err("--run-url must be an https URL".to_string());
    }
    let actor = actor.trim();
    if actor.is_empty() {
        return Err("--actor must not be empty".to_string());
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
    if recorded_at.trim().is_empty() {
        return Err("--recorded-at must not be empty".to_string());
    }

    Ok(Override {
        schema: SCHEMA.to_string(),
        head_sha: result.head_sha.clone(),
        run_id,
        run_url: run_url.to_string(),
        reason: reason.to_string(),
        actor: actor.to_string(),
        recorded_at: recorded_at.trim().to_string(),
        status: result.status.clone(),
    })
}

pub fn build(
    result: &Record,
    run_id: u64,
    run_url: &str,
    reason: &str,
    actor: &str,
) -> Result<Override, String> {
    let now = chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true);
    build_at(result, run_id, run_url, reason, actor, &now)
}

impl Override {
    pub fn load(path: &Path) -> Result<Self, String> {
        let metadata =
            fs::metadata(path).map_err(|error| format!("read {}: {error}", path.display()))?;
        if metadata.len() > MAX_BYTES {
            return Err(format!(
                "{} is {} bytes; the maximum is {MAX_BYTES}",
                path.display(),
                metadata.len()
            ));
        }
        let text = fs::read_to_string(path)
            .map_err(|error| format!("read {}: {error}", path.display()))?;
        let record: Self =
            serde_json::from_str(&text).map_err(|error| format!("{}: {error}", path.display()))?;
        record.check_shape()?;
        Ok(record)
    }

    pub fn write(&self, path: &Path) -> Result<(), String> {
        self.check_shape()?;
        let text = serde_json::to_string_pretty(self)
            .map_err(|error| format!("serialise override: {error}"))?;
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)
                .map_err(|error| format!("create {}: {error}", parent.display()))?;
        }
        fs::write(path, text + "\n").map_err(|error| format!("write {}: {error}", path.display()))
    }

    /// Check the sidecar against the pointer that names it.
    pub fn check(
        &self,
        expected_head_sha: &str,
        key: &str,
        expected_status: &str,
    ) -> Result<(), String> {
        self.check_shape()?;
        if self.head_sha != expected_head_sha {
            return Err(format!(
                "override head_sha {} does not match pointer head_sha {expected_head_sha}",
                self.head_sha
            ));
        }
        if self.status != expected_status {
            return Err(format!(
                "override status {} does not match pointer status {expected_status}",
                self.status
            ));
        }
        let expected = format!("records/overrides/{}.json", self.head_sha);
        if !key.ends_with(&expected) {
            return Err(format!("pointer override {key} does not name {expected}"));
        }
        Ok(())
    }

    fn check_shape(&self) -> Result<(), String> {
        if self.schema != SCHEMA {
            return Err(format!(
                "override schema {} does not match {SCHEMA}",
                self.schema
            ));
        }
        if self.head_sha.is_empty() {
            return Err("override has no head_sha".to_string());
        }
        if self.run_id == 0 {
            return Err("override has no run_id".to_string());
        }
        if !self.run_url.starts_with("https://") {
            return Err("override run_url is not an https URL".to_string());
        }
        if self.reason.trim().is_empty() {
            return Err("override has no reason".to_string());
        }
        if self.actor.trim().is_empty() {
            return Err("override has no actor".to_string());
        }
        if self.recorded_at.trim().is_empty() {
            return Err("override has no recorded_at".to_string());
        }
        if self.status.trim().is_empty() {
            return Err("override has no status".to_string());
        }
        if !crate::verify::STATUSES.contains(&self.status.as_str()) {
            return Err(format!("override status {} is unknown", self.status));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::{MAX_REASON_CHARS, SCHEMA, build_at};
    use crate::result::{Record, SUITE};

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

    #[test]
    fn writes_the_audit_fields() {
        let override_ = build_at(
            &record("unstable"),
            7,
            "https://example.test/run/7",
            "runner image changed",
            "owner",
            "2026-12-02T00:00:00Z",
        )
        .unwrap();
        assert_eq!(override_.schema, SCHEMA);
        assert_eq!(override_.head_sha, "abc1234");
        assert_eq!(override_.status, "unstable");
        assert_eq!(override_.reason, "runner image changed");
        assert_eq!(override_.actor, "owner");
    }

    #[test]
    fn rejects_a_missing_or_overlong_reason() {
        let result = record("unstable");
        assert!(build_at(&result, 7, "https://x/7", "  ", "owner", "now").is_err());
        let reason = "x".repeat(MAX_REASON_CHARS + 1);
        assert!(build_at(&result, 7, "https://x/7", &reason, "owner", "now").is_err());
        let reason = "x".repeat(MAX_REASON_CHARS);
        assert!(build_at(&result, 7, "https://x/7", &reason, "owner", "now").is_ok());
    }

    #[test]
    fn rejects_a_zero_run_or_missing_actor() {
        let result = record("unstable");
        assert!(build_at(&result, 0, "https://x/7", "why", "owner", "now").is_err());
        assert!(build_at(&result, 7, "https://x/7", "why", "  ", "now").is_err());
        assert!(build_at(&result, 7, "http://x/7", "why", "owner", "now").is_err());
    }

    #[test]
    fn check_rejects_a_mismatched_head_or_key() {
        let override_ = build_at(
            &record("insufficient"),
            7,
            "https://example.test/run/7",
            "why",
            "owner",
            "2026-12-02T00:00:00Z",
        )
        .unwrap();
        assert!(
            override_
                .check(
                    "abc1234",
                    "benchmarks/v1/records/overrides/abc1234.json",
                    "insufficient"
                )
                .is_ok()
        );
        assert!(
            override_
                .check(
                    "def5678",
                    "benchmarks/v1/records/overrides/abc1234.json",
                    "insufficient"
                )
                .is_err()
        );
        assert!(
            override_
                .check(
                    "abc1234",
                    "benchmarks/v1/records/overrides/def5678.json",
                    "insufficient"
                )
                .is_err()
        );
    }
}
