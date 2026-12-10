//! The per-suite index of main records, newest first.
//!
//! The index is derived from records, so it is rewritten rather than appended.
//! Every new entry carries the record key, head SHA, run ID, recording time and
//! regime version. Entries migrated from the commit-keyed index keep the fields
//! that the old index never stored as `null`.
use serde::{Deserialize, Serialize};

use crate::model::Record;
use crate::regime::legacy_record_key;

pub const HISTORY_SCHEMA: u32 = 2;

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct History {
    pub schema: u32,
    pub suite: String,
    pub records: Vec<HistoryEntry>,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct HistoryEntry {
    pub key: String,
    pub head_sha: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub run_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recorded_at: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub regime_version: Option<String>,
}

impl History {
    pub fn empty(suite: &str) -> Self {
        Self {
            schema: HISTORY_SCHEMA,
            suite: suite.to_string(),
            records: Vec::new(),
        }
    }

    /// Read a stored index. Schema 1 listed commit SHAs as bare strings; those
    /// become entries pointing at the old commit-keyed objects.
    pub fn parse(text: &str, suite: &str) -> Result<Self, String> {
        let value: serde_json::Value =
            serde_json::from_str(text).map_err(|error| format!("malformed history: {error}"))?;
        let records = value
            .get("records")
            .and_then(serde_json::Value::as_array)
            .ok_or_else(|| "malformed history: no records array".to_string())?;
        let stored_suite = value
            .get("suite")
            .and_then(serde_json::Value::as_str)
            .unwrap_or(suite);
        let schema = match value.get("schema") {
            Some(schema) => schema
                .as_u64()
                .ok_or_else(|| "malformed history: schema is not a number".to_string())?,
            None => 1,
        };

        let entries = match schema {
            1 => records
                .iter()
                .map(|entry| {
                    let head_sha = entry.as_str().ok_or_else(|| {
                        "malformed history: schema 1 entry is not a SHA".to_string()
                    })?;
                    Ok(HistoryEntry {
                        key: legacy_record_key(head_sha),
                        head_sha: head_sha.to_string(),
                        run_id: None,
                        recorded_at: None,
                        regime_version: None,
                    })
                })
                .collect::<Result<Vec<_>, String>>()?,
            2 => records
                .iter()
                .map(|entry| {
                    if !entry.is_object() {
                        return Err(
                            "malformed history: schema 2 entry is not an object".to_string()
                        );
                    }
                    serde_json::from_value(entry.clone())
                        .map_err(|error| format!("malformed history entry: {error}"))
                })
                .collect::<Result<Vec<_>, String>>()?,
            other => return Err(format!("unsupported history schema {other}")),
        };

        let mut history = Self {
            schema: HISTORY_SCHEMA,
            suite: stored_suite.to_string(),
            records: entries,
        };
        history.sort_newest_first();
        Ok(history)
    }

    /// Add one record. Re-adding the same record key keeps one entry; a second
    /// run on the same commit has a different key and stays.
    pub fn add(&mut self, record: &Record) -> Result<(), String> {
        if record.suite != self.suite {
            return Err(format!(
                "record suite {:?} does not match history suite {:?}",
                record.suite, self.suite
            ));
        }
        let head_sha = record
            .head_sha
            .as_deref()
            .ok_or_else(|| "record has no head SHA".to_string())?;
        let run_id = record
            .run_id
            .as_deref()
            .ok_or_else(|| "record has no run ID".to_string())?;
        let recorded_at = record
            .recorded_at
            .as_deref()
            .ok_or_else(|| "record has no recorded timestamp".to_string())?;
        let regime_version = record
            .regime_version
            .as_deref()
            .ok_or_else(|| "record has no regime version".to_string())?;
        let key = record
            .key
            .as_deref()
            .ok_or_else(|| "record has no key".to_string())?;

        self.records.retain(|entry| entry.key != key);
        self.records.insert(
            0,
            HistoryEntry {
                key: key.to_string(),
                head_sha: head_sha.to_string(),
                run_id: Some(run_id.to_string()),
                recorded_at: Some(recorded_at.to_string()),
                regime_version: Some(regime_version.to_string()),
            },
        );
        self.sort_newest_first();
        Ok(())
    }

    /// Newest first. An old entry has no timestamp and sorts after the records
    /// that do.
    fn sort_newest_first(&mut self) {
        self.records
            .sort_by(|left, right| right.recorded_at.cmp(&left.recorded_at));
    }
}

#[cfg(test)]
mod tests {
    use super::History;
    use crate::model::{Destination, LocalComputer, Record, Runner, TargetDevice};

    fn record(run_id: &str, recorded_at: &str) -> Record {
        Record {
            schema: 2,
            suite: "stage".to_string(),
            configuration: "release".to_string(),
            rows: Vec::new(),
            destination: Destination {
                local_computer: LocalComputer {
                    bus_speed_mhz: 0,
                    cpu_count: 0,
                    cpu_kind: String::new(),
                    cpu_speed_mhz: 0,
                    logical_cpu_cores_per_package: 0,
                    model_code: String::new(),
                    physical_cpu_cores_per_package: 0,
                    platform_identifier: String::new(),
                },
                target_device: TargetDevice {
                    model_code: String::new(),
                    platform_identifier: String::new(),
                },
                target_architecture: "arm64".to_string(),
            },
            runner: Runner {
                image: "macos-15".to_string(),
                xcode: "Xcode 16.4".to_string(),
                os: "macos".to_string(),
                architecture: "arm64".to_string(),
            },
            head_sha: Some("0123456789abcdef".to_string()),
            run_id: Some(run_id.to_string()),
            recorded_at: Some(recorded_at.to_string()),
            regime_version: Some("sha256:abcd".to_string()),
            key: Some(format!("records/main/0123456789abcdef-{run_id}.json")),
            threshold: None,
            baseline_records: None,
            median_baseline: None,
        }
    }

    #[test]
    fn two_runs_on_one_commit_keep_two_entries_newest_first() {
        let older = record("111", "2026-12-08T10:00:00Z");
        let newer = record("222", "2026-12-08T11:00:00Z");
        let mut history = History::empty("stage");

        history.add(&older).unwrap();
        history.add(&newer).unwrap();

        assert_eq!(history.records.len(), 2);
        assert_eq!(
            history.records[0].key,
            "records/main/0123456789abcdef-222.json"
        );
        assert_eq!(history.records[0].head_sha, "0123456789abcdef");
        assert_eq!(history.records[0].run_id.as_deref(), Some("222"));
        assert_eq!(
            history.records[1].key,
            "records/main/0123456789abcdef-111.json"
        );
        assert_eq!(history.records[1].run_id.as_deref(), Some("111"));
    }

    #[test]
    fn reads_a_commit_keyed_history_and_keeps_both_entries() {
        let old = r#"{"schema":1,"suite":"stage","records":["0123456789abcdef"]}"#;
        let mut history = History::parse(old, "stage").unwrap();

        history.add(&record("222", "2026-12-08T11:00:00Z")).unwrap();

        assert_eq!(history.records.len(), 2);
        assert_eq!(
            history.records[0].key,
            "records/main/0123456789abcdef-222.json"
        );
        assert_eq!(history.records[1].key, "records/main/0123456789abcdef.json");
    }

    #[test]
    fn reads_a_run_keyed_history_with_two_runs_on_one_commit() {
        let text = r#"{
          "schema": 2,
          "suite": "stage",
          "records": [
            {"key":"records/main/0123456789abcdef-222.json","head_sha":"0123456789abcdef","run_id":"222","recorded_at":"2026-12-08T11:00:00Z","regime_version":"sha256:abcd"},
            {"key":"records/main/0123456789abcdef-111.json","head_sha":"0123456789abcdef","run_id":"111","recorded_at":"2026-12-08T10:00:00Z","regime_version":"sha256:abcd"}
          ]
        }"#;

        let history = History::parse(text, "stage").unwrap();

        assert_eq!(history.records.len(), 2);
        assert_eq!(history.records[0].run_id.as_deref(), Some("222"));
        assert_eq!(history.records[1].run_id.as_deref(), Some("111"));
    }

    #[test]
    fn a_malformed_history_is_an_error() {
        assert!(History::parse("not json", "stage").is_err());
        assert!(History::parse(r#"{"suite":"stage"}"#, "stage").is_err());
        assert!(History::parse(r#"{"records":[null]}"#, "stage").is_err());
    }

    #[test]
    fn an_unsupported_history_schema_is_an_error() {
        assert_eq!(
            History::parse(r#"{"schema":3,"suite":"stage","records":[]}"#, "stage"),
            Err("unsupported history schema 3".to_string())
        );
        assert_eq!(
            History::parse(r#"{"schema":"2","suite":"stage","records":[]}"#, "stage"),
            Err("malformed history: schema is not a number".to_string())
        );
    }

    #[test]
    fn each_schema_rejects_the_other_entry_shape() {
        assert!(History::parse(r#"{"schema":1,"records":[{}]}"#, "stage").is_err());
        assert!(History::parse(r#"{"schema":2,"records":["0123456789abcdef"]}"#, "stage").is_err());
    }

    #[test]
    fn a_record_without_run_metadata_is_an_error() {
        let mut incomplete = record("111", "2026-12-08T10:00:00Z");
        incomplete.run_id = None;
        let mut history = History::empty("stage");

        assert_eq!(
            history.add(&incomplete),
            Err("record has no run ID".to_string())
        );
    }
}
