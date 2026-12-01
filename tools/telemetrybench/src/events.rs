//! Telemetry JSONL parsing. One line is one event; `fields` is a string map.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Path, PathBuf};

use serde::Deserialize;

#[derive(Debug, Clone, Deserialize)]
pub struct Event {
    pub t: f64,
    pub event: String,
    #[serde(default)]
    pub session: Option<String>,
    #[serde(default)]
    pub fields: BTreeMap<String, String>,
}

impl Event {
    pub fn number(&self, key: &str) -> Option<f64> {
        self.fields
            .get(key)
            .and_then(|raw| raw.parse::<f64>().ok())
            .filter(|value| value.is_finite())
    }

    pub fn integer(&self, key: &str) -> Option<i64> {
        self.fields.get(key).and_then(|raw| raw.parse().ok())
    }

    pub fn text(&self, key: &str) -> Option<&str> {
        self.fields.get(key).map(String::as_str)
    }

    pub fn flag(&self, key: &str) -> bool {
        self.fields.get(key).is_some_and(|value| value == "1")
    }
}

pub fn parse_jsonl(text: &str, source: &Path) -> Result<Vec<Event>, String> {
    let mut events = Vec::new();
    for (index, line) in text.lines().enumerate() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let event: Event = serde_json::from_str(line)
            .map_err(|error| format!("{}:{}: {error}", source.display(), index + 1))?;
        events.push(event);
    }
    Ok(events)
}

pub fn read_file(path: &Path) -> Result<Vec<Event>, String> {
    let text =
        fs::read_to_string(path).map_err(|error| format!("read {}: {error}", path.display()))?;
    parse_jsonl(&text, path)
}

pub fn read_if_present(path: &Path) -> Result<Vec<Event>, String> {
    if path.exists() {
        read_file(path)
    } else {
        Ok(Vec::new())
    }
}

/// A telemetry directory holds `telemetry.jsonl`.
pub fn read_dir(directory: &Path) -> Result<Vec<Event>, String> {
    read_if_present(&directory.join("telemetry.jsonl"))
}

/// Launch runs write one `launch-<n>` directory each, in launch order.
pub fn launch_directories(directory: &Path) -> Result<Vec<PathBuf>, String> {
    let entries = fs::read_dir(directory)
        .map_err(|error| format!("read {}: {error}", directory.display()))?;
    let mut found: Vec<(usize, PathBuf)> = Vec::new();
    for entry in entries {
        let entry = entry.map_err(|error| format!("read {}: {error}", directory.display()))?;
        let path = entry.path();
        if !path.is_dir() {
            continue;
        }
        let Some(name) = path.file_name().and_then(|name| name.to_str()) else {
            continue;
        };
        let Some(number) = name
            .strip_prefix("launch-")
            .and_then(|part| part.parse().ok())
        else {
            continue;
        };
        found.push((number, path));
    }
    found.sort_by_key(|(number, _)| *number);
    Ok(found.into_iter().map(|(_, path)| path).collect())
}

pub fn sessions(events: &[Event]) -> BTreeSet<String> {
    events
        .iter()
        .filter_map(|event| event.session.clone())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::{Event, parse_jsonl};
    use std::path::Path;

    #[test]
    fn parses_fields_and_skips_blank_lines() {
        let text = "{\"t\":1.5,\"event\":\"probe.sample\",\"fields\":{\"ms\":\"2.0\"}}\n\n";
        let events = parse_jsonl(text, Path::new("test.jsonl")).unwrap();
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].number("ms"), Some(2.0));
    }

    #[test]
    fn a_bad_line_names_its_line() {
        let text = "{\"t\":1,\"event\":\"ok\"}\nnot json\n";
        let error = parse_jsonl(text, Path::new("test.jsonl")).unwrap_err();
        assert!(error.contains("test.jsonl:2"));
    }

    #[test]
    fn an_event_without_fields_is_valid() {
        let events: Vec<Event> =
            parse_jsonl("{\"t\":1,\"event\":\"app.hide\"}", Path::new("x")).unwrap();
        assert!(events[0].fields.is_empty());
    }
}
