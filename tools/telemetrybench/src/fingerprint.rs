//! The two benchmark-set fingerprints.
//!
//! `suite` covers the measurement definition: tool and derivation version,
//! arms, interaction kinds, corpus hashes and the configuration that changes
//! what is measured. `events` covers the telemetry vocabulary actually seen,
//! with a small environment allowlist removed.

use std::collections::{BTreeMap, BTreeSet};

use sha2::{Digest, Sha256};

use crate::events::Event;
use crate::result::{
    Config, DERIVATION_VERSION, ENVIRONMENT_EVENTS, Fingerprints, SCHEMA, STAGE_ARMS, TOOL_VERSION,
    TOTAL_COMPONENTS,
};

pub fn compute(
    config: &Config,
    corpus_hashes: &BTreeMap<String, String>,
    probe: &[Event],
    interactions: &[Event],
    launch: &[Vec<Event>],
) -> Fingerprints {
    Fingerprints {
        suite: suite(config, corpus_hashes),
        events: events(probe, interactions, launch),
    }
}

/// The interaction and launch series the definition covers, independent of
/// which sources a particular record happened to include. Stage and app jobs
/// therefore share one `suite` fingerprint.
const SERIES: [&str; 19] = [
    "play",
    "pause",
    "scrub",
    "lookup.hit",
    "lookup.miss",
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
    "launch.first_frame",
];

pub fn suite(config: &Config, corpus_hashes: &BTreeMap<String, String>) -> String {
    let mut arms: Vec<String> = STAGE_ARMS.iter().map(|arm| (*arm).to_string()).collect();
    arms.push("total".to_string());
    arms.sort();
    let corpus = config
        .corpus
        .iter()
        .map(|article| {
            format!(
                "{article}={}",
                corpus_hashes
                    .get(article)
                    .map(String::as_str)
                    .unwrap_or("unknown")
            )
        })
        .collect::<Vec<_>>()
        .join(";");
    let canonical = format!(
        "tool={TOOL_VERSION}\nderivation={DERIVATION_VERSION}\nschema={SCHEMA}\n\
         arms={}\ncomponents={}\nseries={}\n\
         stage_build={}\nlaunch_build={}\n\
         stage_samples={}\nstage_warmups={}\n\
         interaction_samples={}\ninteraction_warmups={}\n\
         launch_samples={}\nlaunch_warmups={}\n\
         corpus={corpus}\ninteraction_text={}\nvoice={}\n",
        arms.join(","),
        TOTAL_COMPONENTS.join(","),
        SERIES.join(","),
        config.stage_build,
        config.launch_build,
        config.stage_samples,
        config.stage_warmups,
        config.interaction_samples,
        config.interaction_warmups,
        config.launch_samples,
        config.launch_warmups,
        config.interaction_text,
        config.voice,
    );
    digest(&canonical)
}

pub fn events(probe: &[Event], interactions: &[Event], launch: &[Vec<Event>]) -> String {
    let mut vocabulary: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    let mut add = |event: &Event| {
        if ENVIRONMENT_EVENTS.contains(&event.event.as_str()) {
            return;
        }
        let keys = vocabulary.entry(event.event.clone()).or_default();
        for key in event.fields.keys() {
            keys.insert(key.clone());
        }
    };
    for event in probe.iter().chain(interactions.iter()) {
        add(event);
    }
    for events in launch {
        for event in events {
            add(event);
        }
    }
    let canonical = vocabulary
        .iter()
        .map(|(name, keys)| {
            format!(
                "{name}|{}",
                keys.iter().cloned().collect::<Vec<_>>().join(",")
            )
        })
        .collect::<Vec<_>>()
        .join("\n");
    digest(&canonical)
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    format!("{:x}", hasher.finalize())
}

fn digest(text: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(text.as_bytes());
    format!("sha256:{:x}", hasher.finalize())
}

#[cfg(test)]
mod tests {
    use super::{digest, events};
    use crate::events::Event;
    use std::collections::BTreeMap;

    fn event(name: &str, fields: &[(&str, &str)]) -> Event {
        Event {
            t: 0.0,
            event: name.to_string(),
            session: None,
            fields: fields
                .iter()
                .map(|(key, value)| ((*key).to_string(), (*value).to_string()))
                .collect::<BTreeMap<_, _>>(),
        }
    }

    #[test]
    fn the_event_fingerprint_ignores_the_environment_allowlist() {
        let left = vec![
            event("probe.sample", &[("ms", "1")]),
            event("app.hide", &[]),
        ];
        let right = vec![event("probe.sample", &[("ms", "2")])];
        assert_eq!(events(&left, &[], &[]), events(&right, &[], &[]));
    }

    #[test]
    fn a_new_field_changes_the_event_fingerprint() {
        let left = vec![event("probe.sample", &[("ms", "1")])];
        let right = vec![event("probe.sample", &[("ms", "1"), ("arm", "x")])];
        assert_ne!(events(&left, &[], &[]), events(&right, &[], &[]));
    }

    #[test]
    fn a_digest_has_the_expected_shape() {
        let value = digest("hello");
        assert!(value.starts_with("sha256:"));
        assert_eq!(value.len(), 7 + 64);
    }
}
