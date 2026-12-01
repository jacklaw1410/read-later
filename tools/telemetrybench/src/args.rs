//! Small argument reader. The repo tools stay dependency-free for the CLI:
//! every value is `--key value` or `--key=value`, every bare key is a flag.

use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Default)]
pub struct Args {
    values: BTreeMap<String, String>,
    flags: BTreeSet<String>,
}

impl Args {
    pub fn parse(raw: &[String]) -> Result<Self, String> {
        let mut values = BTreeMap::new();
        let mut flags = BTreeSet::new();
        let mut index = 0;
        while index < raw.len() {
            let argument = &raw[index];
            let Some(body) = argument.strip_prefix("--") else {
                return Err(format!("unexpected argument {argument}"));
            };
            if body.is_empty() {
                return Err("empty argument name".to_string());
            }
            let (key, inline) = match body.split_once('=') {
                Some((key, value)) => (key, Some(value.to_string())),
                None => (body, None),
            };
            if let Some(value) = inline {
                values.insert(key.to_string(), value);
            } else if let Some(next) = raw.get(index + 1).filter(|next| !next.starts_with("--")) {
                values.insert(key.to_string(), next.clone());
                index += 1;
            } else {
                flags.insert(key.to_string());
            }
            index += 1;
        }
        Ok(Self { values, flags })
    }

    pub fn value(&self, key: &str) -> Option<&str> {
        self.values.get(key).map(String::as_str)
    }

    pub fn required(&self, key: &str) -> Result<&str, String> {
        self.value(key).ok_or_else(|| format!("missing --{key}"))
    }

    pub fn flag(&self, key: &str) -> bool {
        self.flags.contains(key)
    }

    pub fn usize_or(&self, key: &str, default: usize) -> Result<usize, String> {
        match self.value(key) {
            Some(raw) => raw
                .parse()
                .map_err(|_| format!("--{key} must be a non-negative integer, got {raw}")),
            None => Ok(default),
        }
    }

    pub fn list_or(&self, key: &str, default: &[&str]) -> Vec<String> {
        match self.value(key) {
            Some(raw) => raw
                .split(',')
                .map(str::trim)
                .filter(|part| !part.is_empty())
                .map(str::to_string)
                .collect(),
            None => default.iter().map(|value| (*value).to_string()).collect(),
        }
    }

    /// Reject a key the subcommand does not understand. A typo must fail, not
    /// silently change nothing.
    pub fn reject_unknown(
        &self,
        allowed_values: &[&str],
        allowed_flags: &[&str],
    ) -> Result<(), String> {
        for key in self.values.keys().chain(self.flags.iter()) {
            if !allowed_values.contains(&key.as_str()) && !allowed_flags.contains(&key.as_str()) {
                return Err(format!("unknown flag --{key}"));
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::Args;

    fn args(raw: &[&str]) -> Args {
        Args::parse(
            &raw.iter()
                .map(|value| (*value).to_string())
                .collect::<Vec<_>>(),
        )
        .unwrap()
    }

    #[test]
    fn reads_values_inline_and_separate() {
        let parsed = args(&["--one", "1", "--two=2", "--flag"]);
        assert_eq!(parsed.value("one"), Some("1"));
        assert_eq!(parsed.value("two"), Some("2"));
        assert!(parsed.flag("flag"));
    }

    #[test]
    fn rejects_a_positional_argument() {
        let raw = vec!["file".to_string()];
        assert!(Args::parse(&raw).is_err());
    }

    #[test]
    fn rejects_an_unknown_key() {
        let parsed = args(&["--known", "1", "--typo", "2"]);
        assert!(parsed.reject_unknown(&["known"], &[]).is_err());
    }
}
