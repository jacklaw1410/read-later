//! Build one benchmark record from the three telemetry sources.
//!
//! The stage probe already reports p50, p95, min and max over its repetitions,
//! so this module copies those statistics once rather than inventing a second
//! summary. Interaction and launch rows carry raw samples, so their statistics
//! are computed here. `total` is derived from the component arms, never read
//! from a probe field.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::events::{self, Event};
use crate::fingerprint;
use crate::stats::{StatBlock, summarize};

pub const SCHEMA: &str = "rl-benchmark-2";
pub const SUITE: &str = "apple-telemetry";
pub const TOOL_VERSION: &str = "telemetrybench/0.1.0";
pub const DERIVATION_VERSION: u32 = 1;

pub const STAGE_ARMS: [&str; 9] = [
    "extract",
    "plan",
    "invariant",
    "sha256",
    "save",
    "seed",
    "library",
    "record",
    "read",
];
/// The reserved metrics key that carries the arm aggregate. It is not corpus
/// content: the judge, history and baseline treat it like an article so the
/// aggregate reuses the rolling median, and `verify` recomputes it.
pub const AGGREGATE: &str = "all";

/// The stage arms whose aggregate can change run status. Every other stage arm
/// is reference-only.
pub const GATE_ARMS: [&str; 8] = [
    "extract",
    "plan",
    "invariant",
    "sha256",
    "save",
    "seed",
    "library",
    "total",
];

pub const TOTAL_COMPONENTS: [&str; 5] = ["extract", "plan", "sha256", "save", "seed"];
pub const INTERACTION_KINDS: [&str; 6] = [
    "play",
    "pause",
    "scrub",
    "speed.apply",
    "lookup.hit",
    "lookup.miss",
];
/// One 60 Hz frame period is 16.67 ms; a window is over budget above 16.68 ms.
pub const FRAME_BUDGET_MS: f64 = 16.68;
pub const TAP_FRAMES_OVER_BUDGET: &str = "tap.framesOverBudget";
pub const SCRUB_FRAMES_OVER_BUDGET: &str = "scrub.framesOverBudget";
pub const SPEED_FRAMES_OVER_BUDGET: &str = "speed.framesOverBudget";
pub const PLAYBACK_FRAMES_OVER_BUDGET: &str = "playback.framesOverBudget";
pub const FRAME_COUNTERS: [&str; 4] = [
    TAP_FRAMES_OVER_BUDGET,
    SCRUB_FRAMES_OVER_BUDGET,
    SPEED_FRAMES_OVER_BUDGET,
    PLAYBACK_FRAMES_OVER_BUDGET,
];
pub const CORPUS: [&str; 4] = [
    "027-hn",
    "095-sciencedaily",
    "004-averages",
    "005-great-work",
];

/// Events that depend on window focus, audio route or debug probes. They are
/// not part of the event fingerprint.
pub const ENVIRONMENT_EVENTS: [&str; 11] = [
    "app.hide",
    "app.return",
    "audio.interruption",
    "marker.request",
    "frame.second",
    "frame.tap_window",
    "frame.scrub_window",
    "frame.speed_window",
    "frame.playback_window",
    "speech.heartbeat",
    "speech.word",
];

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct RunInfo {
    pub id: u64,
    pub attempt: u32,
    pub url: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct Runner {
    pub label: String,
    pub image: String,
    pub os: String,
    pub arch: String,
    pub hw_model: String,
    pub xcode: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Config {
    pub stage_build: String,
    pub launch_build: String,
    pub stage_samples: usize,
    pub stage_warmups: usize,
    pub interaction_samples: usize,
    pub interaction_warmups: usize,
    pub launch_samples: usize,
    pub launch_warmups: usize,
    pub corpus: Vec<String>,
    pub interaction_text: String,
    pub voice: String,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            stage_build: "release".to_string(),
            launch_build: "debug".to_string(),
            stage_samples: 20,
            // The stage probe does one priming call and one warm-up call.
            stage_warmups: 2,
            interaction_samples: 20,
            interaction_warmups: 3,
            launch_samples: 10,
            // 12 launches: 2 warm-ups and 10 measured samples.
            launch_warmups: 2,
            corpus: CORPUS.iter().map(|value| (*value).to_string()).collect(),
            interaction_text: "fixtures/bench/interaction.txt".to_string(),
            voice: "scripted".to_string(),
        }
    }
}

/// Measured windows and how many exceeded one 60 Hz frame period.
#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq, Eq)]
pub struct CounterBlock {
    pub n: usize,
    pub over: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq)]
pub struct Fingerprints {
    pub suite: String,
    pub events: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct ArticleMetrics {
    pub words: u64,
    pub blocks: u64,
    pub bytes: u64,
    pub nodes: u64,
    pub sentences: u64,
    pub wpb: f64,
    #[serde(flatten)]
    pub arms: BTreeMap<String, StatBlock>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct BaselineSeries {
    pub p50: f64,
    pub p95: f64,
    pub runs: usize,
    pub mad_p50: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HistoryRow {
    pub commit: String,
    pub scope: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub article: Option<String>,
    #[serde(alias = "series")]
    pub arm: String,
    pub p50: f64,
    pub p95: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct Sets {
    #[serde(default)]
    pub arms: Vec<String>,
    #[serde(default)]
    pub events: Vec<String>,
    #[serde(default)]
    pub interactions: Vec<String>,
    #[serde(default)]
    pub launch: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Record {
    pub schema: String,
    pub suite: String,
    pub head_sha: String,
    pub recorded_at: String,
    pub run: RunInfo,
    pub runner: Runner,
    pub config: Config,
    pub fingerprints: Fingerprints,
    pub metrics: BTreeMap<String, ArticleMetrics>,
    #[serde(default)]
    pub interactions: BTreeMap<String, StatBlock>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub counters: BTreeMap<String, CounterBlock>,
    #[serde(default)]
    pub launch: BTreeMap<String, StatBlock>,
    #[serde(default)]
    pub baseline: BTreeMap<String, BTreeMap<String, BaselineSeries>>,
    #[serde(default)]
    pub history: Vec<HistoryRow>,
    pub status: String,
    /// Set on `latest.json` only when the owner forced the pointer to this
    /// head. The value names the immutable sidecar that records the move.
    #[serde(default, rename = "override", skip_serializing_if = "Option::is_none")]
    pub override_key: Option<String>,
    #[serde(default)]
    pub sets: Sets,
    /// Whether the runner emitted display-link windows. `missing` is a
    /// warning, not a benchmark-set change.
    #[serde(default)]
    pub frames: String,
}

impl Record {
    pub fn load(path: &Path) -> Result<Self, String> {
        let text = fs::read_to_string(path)
            .map_err(|error| format!("read {}: {error}", path.display()))?;
        serde_json::from_str(&text).map_err(|error| format!("parse {}: {error}", path.display()))
    }

    pub fn write(&self, path: &Path) -> Result<(), String> {
        let text = serde_json::to_string_pretty(self)
            .map_err(|error| format!("serialise record: {error}"))?;
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)
                .map_err(|error| format!("create {}: {error}", parent.display()))?;
        }
        fs::write(path, text + "\n").map_err(|error| format!("write {}: {error}", path.display()))
    }
}

#[derive(Debug, Default)]
pub struct ResultInputs {
    pub probe: Option<String>,
    pub interactions: Option<String>,
    pub launch: Option<String>,
    pub head_sha: String,
    pub runner_image: String,
    pub runner_label: String,
    pub corpus: Vec<String>,
    pub interaction_text: String,
    pub voice: Option<String>,
    pub config: Config,
    pub run: RunInfo,
    pub runner: Runner,
    pub repo_root: String,
}

#[derive(Debug, Default)]
struct BuildInfo {
    configuration: String,
    os: String,
    arch: String,
    commit: String,
}

pub fn build(inputs: &ResultInputs) -> Result<Record, String> {
    if inputs.head_sha.trim().is_empty() {
        return Err("--head-sha must not be empty".to_string());
    }
    if inputs.runner_image.trim().is_empty() || inputs.runner_image == "unknown" {
        return Err("--runner-image must identify the runner image".to_string());
    }

    let probe_events = match &inputs.probe {
        Some(path) => {
            let events = events::read_file(Path::new(path))?;
            if events.is_empty() {
                return Err(format!("no probe events at {}", Path::new(path).display()));
            }
            events
        }
        None => Vec::new(),
    };
    let interaction_events = match &inputs.interactions {
        Some(path) => {
            let directory = Path::new(path);
            let file = directory.join("telemetry.jsonl");
            if !file.exists() {
                return Err(format!("no telemetry at {}", file.display()));
            }
            events::read_dir(directory)?
        }
        None => Vec::new(),
    };
    let mut launch_events: Vec<Vec<Event>> = Vec::new();
    if let Some(path) = &inputs.launch {
        let directories = events::launch_directories(Path::new(path))?;
        if directories.is_empty() {
            return Err(format!(
                "no launch-* directories in {}",
                Path::new(path).display()
            ));
        }
        for directory in directories {
            let file = directory.join("telemetry.jsonl");
            if !file.exists() {
                return Err(format!("no telemetry at {}", file.display()));
            }
            launch_events.push(events::read_dir(&directory)?);
        }
    }

    if probe_events.is_empty() && interaction_events.is_empty() && launch_events.is_empty() {
        return Err("no telemetry sources were given".to_string());
    }

    let mut config = inputs.config.clone();
    config.corpus = inputs.corpus.clone();
    config.interaction_text = inputs.interaction_text.clone();

    // Stage source: one Release session, one build.
    if !probe_events.is_empty() {
        single_session(&probe_events, "stage")?;
        let start = probe_events
            .iter()
            .find(|event| event.event == "probe.start")
            .ok_or_else(|| "stage telemetry has no probe.start".to_string())?;
        let build = start.text("build").unwrap_or("unknown").to_string();
        if build != "release" {
            return Err(format!("stage probe ran in {build}, expected release"));
        }
        config.stage_build = build;
    }

    let (metrics, probe_hashes) = if probe_events.is_empty() {
        (BTreeMap::new(), BTreeMap::new())
    } else {
        stage_metrics(&probe_events, &config.corpus)?
    };
    let root = if inputs.repo_root.is_empty() {
        Path::new(".")
    } else {
        Path::new(&inputs.repo_root)
    };
    let mut corpus_hashes = fixture_hashes(&config.corpus, root);
    for (article, probe_hash) in probe_hashes {
        match corpus_hashes.get(&article) {
            Some(file_hash) if file_hash != "unknown" && file_hash != &probe_hash => {
                return Err(format!(
                    "corpus fixture {article} changed: file {file_hash}, probe {probe_hash}"
                ));
            }
            _ => {
                corpus_hashes.insert(article, probe_hash);
            }
        }
    }

    // Interaction source: one Debug session.
    let mut interactions = BTreeMap::new();
    let mut counters = BTreeMap::new();
    let mut voice = inputs.voice.clone().unwrap_or_else(|| config.voice.clone());
    let mut interaction_build: Option<BuildInfo> = None;
    if !interaction_events.is_empty() {
        single_session(&interaction_events, "interactions")?;
        let build = build_info(&interaction_events, "interactions")?;
        if build.configuration != "debug" {
            return Err(format!(
                "interaction app ran in {}, expected debug",
                build.configuration
            ));
        }
        check_head(&inputs.head_sha, &build.commit)?;
        if let Some(event) = interaction_events
            .iter()
            .find(|event| event.event == "benchmark.done")
        {
            if event.text("outcome") != Some("ok") {
                return Err(format!(
                    "interaction driver finished with {}",
                    event.text("outcome").unwrap_or("no outcome")
                ));
            }
            if let Some(warmup) = event.integer("warmup") {
                config.interaction_warmups = warmup as usize;
            }
        } else {
            return Err(
                "interaction telemetry has no benchmark.done; the driver did not finish"
                    .to_string(),
            );
        }
        if let Some(found) = interaction_events
            .iter()
            .filter(|event| event.event == "benchmark.interaction")
            .find_map(|event| event.text("voice").map(str::to_string))
        {
            voice = found;
        }
        (interactions, counters) =
            interaction_metrics(&interaction_events, config.interaction_warmups)?;
        interaction_build = Some(build);
    }

    // Launch source: one Debug build per launch, identical configuration.
    let mut launch = BTreeMap::new();
    let mut launch_build: Option<BuildInfo> = None;
    if !launch_events.is_empty() {
        let mut deltas = Vec::new();
        for events in &launch_events {
            single_session(events, "launch")?;
            let build = build_info(events, "launch")?;
            if build.configuration != "debug" {
                return Err(format!(
                    "launch app ran in {}, expected debug",
                    build.configuration
                ));
            }
            if let Some(first) = &launch_build {
                if first.configuration != build.configuration
                    || first.os != build.os
                    || first.arch != build.arch
                    || first.commit != build.commit
                {
                    return Err(
                        "launch sessions disagree on build, configuration, arch, or OS".to_string(),
                    );
                }
            } else {
                launch_build = Some(build);
            }
            let start = events
                .iter()
                .find(|event| event.event == "launch.process_start")
                .ok_or_else(|| "launch telemetry has no launch.process_start".to_string())?;
            let first_frame = events
                .iter()
                .find(|event| event.event == "launch.first_frame")
                .ok_or_else(|| "launch telemetry has no launch.first_frame".to_string())?;
            if first_frame.t < start.t {
                return Err("launch.first_frame precedes launch.process_start".to_string());
            }
            // Telemetry `t` is seconds; every statistic in the record is ms.
            deltas.push((first_frame.t - start.t) * 1000.0);
        }
        if let Some(build) = &launch_build {
            check_head(&inputs.head_sha, &build.commit)?;
        }
        let warmups = config.launch_warmups.min(deltas.len());
        if deltas.len() <= warmups {
            return Err("launch telemetry has no measured launch".to_string());
        }
        launch.insert("first_frame".to_string(), summarize(&deltas[warmups..]));
    }

    // Sources must agree on OS and arch where both report one.
    let os = stage_os(&probe_events)
        .or_else(|| interaction_build.as_ref().map(|build| build.os.clone()))
        .or_else(|| launch_build.as_ref().map(|build| build.os.clone()))
        .unwrap_or_else(|| "unknown".to_string());
    if let (Some(interaction), Some(launch)) = (&interaction_build, &launch_build)
        && (interaction.configuration != launch.configuration
            || interaction.os != launch.os
            || interaction.arch != launch.arch
            || interaction.commit != launch.commit)
    {
        return Err(
            "interaction and launch sessions disagree on build, configuration, arch, OS or commit"
                .to_string(),
        );
    }
    let stage_os = stage_os(&probe_events);
    for (name, build) in [
        ("interactions", interaction_build.as_ref()),
        ("launch", launch_build.as_ref()),
    ] {
        if let (Some(build), Some(stage)) = (build, stage_os.as_ref())
            && stage != &build.os
        {
            return Err(format!(
                "{name} OS {} disagrees with the stage OS {stage}",
                build.os
            ));
        }
    }
    let arch = launch_build
        .as_ref()
        .map(|build| build.arch.clone())
        .filter(|value| !value.is_empty())
        .unwrap_or_else(|| inputs.runner.arch.clone());
    config.voice = voice;

    let mut runner = inputs.runner.clone();
    runner.image = inputs.runner_image.clone();
    runner.label = inputs.runner_label.clone();
    runner.os = os;
    runner.arch = arch;
    if runner.hw_model.is_empty() {
        runner.hw_model = "unknown".to_string();
    }
    if runner.xcode.is_empty() {
        runner.xcode = "unknown".to_string();
    }

    let sets = Sets {
        arms: metrics
            .values()
            .flat_map(|article| article.arms.keys().cloned())
            .collect::<BTreeSet<_>>()
            .into_iter()
            .collect(),
        events: all_event_names(&probe_events, &interaction_events, &launch_events),
        interactions: interactions.keys().cloned().collect(),
        launch: launch.keys().cloned().collect(),
    };

    let fingerprints = fingerprint::compute(
        &config,
        &corpus_hashes,
        &probe_events,
        &interaction_events,
        &launch_events,
    );

    Ok(Record {
        schema: SCHEMA.to_string(),
        suite: SUITE.to_string(),
        head_sha: inputs.head_sha.clone(),
        recorded_at: chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true),
        run: inputs.run.clone(),
        runner,
        config,
        fingerprints,
        metrics,
        interactions,
        counters,
        launch,
        baseline: BTreeMap::new(),
        history: Vec::new(),
        status: "measured".to_string(),
        override_key: None,
        sets,
        frames: frame_status(&interaction_events),
    })
}

fn frame_status(events: &[Event]) -> String {
    if events.is_empty() {
        return "unknown".to_string();
    }
    let tap = events.iter().any(|event| event.event == "frame.tap_window");
    let scrub = events
        .iter()
        .any(|event| event.event == "frame.scrub_window");
    match (tap, scrub) {
        (true, true) => "present".to_string(),
        (false, false) => "missing".to_string(),
        _ => "partial".to_string(),
    }
}

fn fixture_hashes(corpus: &[String], root: &Path) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    for article in corpus {
        let path = root.join("fixtures/pages").join(format!("{article}.html"));
        let hash = fs::read(&path)
            .map(|bytes| fingerprint::sha256_hex(&bytes))
            .unwrap_or_else(|_| "unknown".to_string());
        out.insert(article.clone(), hash);
    }
    out
}

fn single_session(events: &[Event], label: &str) -> Result<String, String> {
    let sessions = events::sessions(events);
    match sessions.len() {
        0 => Ok(String::new()),
        1 => Ok(sessions.into_iter().next().unwrap_or_default()),
        _ => Err(format!(
            "{label} sessions disagree: {}",
            sessions.into_iter().collect::<Vec<_>>().join(", ")
        )),
    }
}

fn stage_os(events: &[Event]) -> Option<String> {
    events
        .iter()
        .find(|event| event.event == "probe.start")
        .and_then(|event| event.text("os").map(str::to_string))
}

fn build_info(events: &[Event], label: &str) -> Result<BuildInfo, String> {
    let event = events
        .iter()
        .find(|event| event.event == "launch.build")
        .ok_or_else(|| format!("{label} telemetry has no launch.build"))?;
    let field = |key: &str| -> Result<String, String> {
        match event
            .text(key)
            .filter(|value| !value.is_empty() && *value != "unknown")
        {
            Some(value) => Ok(value.to_string()),
            None => Err(format!("{label} launch.build has no {key}")),
        }
    };
    Ok(BuildInfo {
        configuration: field("configuration")?,
        os: field("os")?,
        arch: field("model")?,
        commit: field("commit")?,
    })
}

fn check_head(head_sha: &str, commit: &str) -> Result<(), String> {
    let short = |value: &str| value.chars().take(7).collect::<String>();
    if head_sha.starts_with(commit) || commit.starts_with(&short(head_sha)) {
        Ok(())
    } else {
        Err(format!(
            "head_sha {head_sha} does not match the build commit {commit}"
        ))
    }
}

type StageMetrics = (BTreeMap<String, ArticleMetrics>, BTreeMap<String, String>);

fn stage_metrics(events: &[Event], corpus: &[String]) -> Result<StageMetrics, String> {
    let mut articles: BTreeMap<String, ArticleMetrics> = BTreeMap::new();
    let mut hashes: BTreeMap<String, String> = BTreeMap::new();
    let mut seen: BTreeSet<(String, String)> = BTreeSet::new();
    for event in events.iter().filter(|event| event.event == "probe.sample") {
        let article = event
            .text("article")
            .ok_or_else(|| "probe.sample without article".to_string())?
            .to_string();
        let arm = event
            .text("arm")
            .ok_or_else(|| "probe.sample without arm".to_string())?
            .to_string();
        if !STAGE_ARMS.contains(&arm.as_str()) {
            return Err(format!("unknown stage arm {arm}"));
        }
        if !seen.insert((article.clone(), arm.clone())) {
            return Err(format!("duplicate probe.sample for {article}/{arm}"));
        }
        if event.text("check_ok") != Some("1") {
            return Err(format!("{article}/{arm} checksum failed"));
        }
        let stat = StatBlock {
            unit: "ms".to_string(),
            n: event
                .integer("reps")
                .ok_or_else(|| format!("{article}/{arm} has no reps"))? as usize,
            p50: required_number(event, "ms_p50", &article, &arm)?,
            p95: required_number(event, "ms_p95", &article, &arm)?,
            min: required_number(event, "ms_min", &article, &arm)?,
            max: required_number(event, "ms_max", &article, &arm)?,
            mad_p50: 0.0,
            unstable: false,
        };
        let entry = articles.entry(article.clone()).or_default();
        if entry.words == 0 {
            entry.words = event.integer("words").unwrap_or(0) as u64;
            entry.blocks = event.integer("blocks").unwrap_or(0) as u64;
            entry.bytes = event.integer("bytes").unwrap_or(0) as u64;
            entry.nodes = event.integer("nodes").unwrap_or(0) as u64;
            entry.sentences = event.integer("sentences").unwrap_or(0) as u64;
            entry.wpb = event.number("wpb").unwrap_or(0.0);
        }
        entry.arms.insert(arm.clone(), stat);
        if let Some(hash) = event.text("page_sha256") {
            hashes.insert(article, hash.to_string());
        }
    }

    if articles.is_empty() {
        return Err("stage telemetry has no probe.sample".to_string());
    }

    // Derive total from the components, never from a probe field.
    for (article, entry) in articles.iter_mut() {
        let mut total = StatBlock {
            unit: "ms".to_string(),
            n: usize::MAX,
            p50: 0.0,
            p95: 0.0,
            min: 0.0,
            max: 0.0,
            mad_p50: 0.0,
            unstable: false,
        };
        for arm in TOTAL_COMPONENTS {
            let part = entry.arms.get(arm).ok_or_else(|| {
                format!("{article} is missing the {arm} arm needed to derive total")
            })?;
            total.n = total.n.min(part.n);
            total.p50 += part.p50;
            total.p95 += part.p95;
            total.min += part.min;
            total.max += part.max;
        }
        entry.arms.insert("total".to_string(), total);
    }

    if !corpus.is_empty() {
        let expected: BTreeSet<&str> = corpus.iter().map(String::as_str).collect();
        let actual: BTreeSet<&str> = articles.keys().map(String::as_str).collect();
        if expected != actual {
            let missing: Vec<_> = expected.difference(&actual).copied().collect();
            let extra: Vec<_> = actual.difference(&expected).copied().collect();
            return Err(format!(
                "stage corpus mismatch; missing [{}], extra [{}]",
                missing.join(", "),
                extra.join(", ")
            ));
        }
    }

    // Keep the configured corpus order in the record.
    let mut ordered = BTreeMap::new();
    for label in corpus {
        if let Some(article) = articles.remove(label) {
            ordered.insert(label.clone(), article);
        }
    }
    ordered.append(&mut articles);
    if !ordered.is_empty() {
        let aggregate = aggregate_metrics(ordered.values());
        ordered.insert(AGGREGATE.to_string(), aggregate);
    }
    Ok((ordered, hashes))
}

/// Geometric mean of each statistic across the corpus, one entry per stage arm.
/// A geometric mean is the right centre for these durations: it compares ratios,
/// so one large article cannot dominate the arm. `min` and `max` use the same
/// rule so the aggregate is one consistent summary and is recomputable.
pub fn aggregate_metrics<'a>(
    articles: impl IntoIterator<Item = &'a ArticleMetrics>,
) -> ArticleMetrics {
    let entries: Vec<&ArticleMetrics> = articles.into_iter().collect();
    let mut arms: BTreeSet<String> = BTreeSet::new();
    for entry in &entries {
        arms.extend(entry.arms.keys().cloned());
    }
    let mut aggregate = ArticleMetrics::default();
    for arm in arms {
        let stats: Vec<&StatBlock> = entries
            .iter()
            .filter_map(|entry| entry.arms.get(&arm))
            .collect();
        if stats.is_empty() {
            continue;
        }
        aggregate.arms.insert(
            arm,
            StatBlock {
                unit: stats[0].unit.clone(),
                n: stats.len(),
                p50: geometric_mean(stats.iter().map(|stat| stat.p50)),
                p95: geometric_mean(stats.iter().map(|stat| stat.p95)),
                min: geometric_mean(stats.iter().map(|stat| stat.min)),
                max: geometric_mean(stats.iter().map(|stat| stat.max)),
                mad_p50: 0.0,
                // `n` counts articles, not samples. Instability is the OR
                // below.
                unstable: stats.iter().any(|stat| stat.unstable),
            },
        );
    }
    aggregate
}

pub(crate) fn geometric_mean(values: impl Iterator<Item = f64>) -> f64 {
    let values: Vec<f64> = values.collect();
    if values.is_empty() || values.iter().any(|value| *value <= 0.0) {
        return 0.0;
    }
    (values.iter().map(|value| value.ln()).sum::<f64>() / values.len() as f64).exp()
}

fn required_number(event: &Event, key: &str, article: &str, arm: &str) -> Result<f64, String> {
    let raw = event
        .text(key)
        .ok_or_else(|| format!("{article}/{arm} has no {key}"))?;
    let value = raw
        .parse::<f64>()
        .map_err(|_| format!("{article}/{arm} {key} is not a number"))?;
    if !value.is_finite() {
        return Err(format!("{article}/{arm} {key} is not finite"));
    }
    Ok(value)
}

type InteractionMetrics = (BTreeMap<String, StatBlock>, BTreeMap<String, CounterBlock>);

fn interaction_metrics(events: &[Event], warmups: usize) -> Result<InteractionMetrics, String> {
    let mut measured: BTreeMap<String, Vec<f64>> = BTreeMap::new();
    for event in events
        .iter()
        .filter(|event| event.event == "benchmark.interaction")
    {
        if event.flag("warmup") {
            continue;
        }
        let kind = event
            .text("kind")
            .ok_or_else(|| "benchmark.interaction without kind".to_string())?
            .to_string();
        if event.text("outcome") != Some("ok") {
            return Err(format!(
                "{kind} outcome {}",
                event.text("outcome").unwrap_or("missing")
            ));
        }
        measured.entry(kind).or_default().push(required_number(
            event,
            "ms",
            "interaction",
            "intent",
        )?);
    }

    let mut out = BTreeMap::new();
    let mut counters = BTreeMap::new();
    for (kind, values) in &measured {
        out.insert(kind.to_string(), relax_sub_ms(summarize(values)));
    }

    // The driver rows are the handler-to-state numbers for play, pause, scrub
    // and lookup resolution.
    for (source, alias) in [
        ("play", "play.tapToState"),
        ("pause", "pause.tapToState"),
        ("scrub", "scrub.commit"),
        ("lookup.hit", "lookup.resolveHit"),
        ("lookup.miss", "lookup.resolveMiss"),
    ] {
        if let Some(stat) = out.get(source).cloned() {
            out.insert(alias.to_string(), stat);
        }
    }

    let tap_windows = measured_tap_values(events, "tapToStateMs");
    if !tap_windows.is_empty() {
        out.insert(
            "tap.tapToState".to_string(),
            relax_sub_ms(summarize(&tap_windows)),
        );
    }
    let tap_gaps = measured_tap_values(events, "longestGapMs");
    if !tap_gaps.is_empty() {
        out.insert(
            "tap.longestGap".to_string(),
            relax_sub_ms(summarize(&tap_gaps)),
        );
    }
    let scrub_gaps = measured_field(events, "frame.scrub_window", "longestGapMs", warmups);
    if !scrub_gaps.is_empty() {
        out.insert(
            "scrub.longestGap".to_string(),
            relax_sub_ms(summarize(&scrub_gaps)),
        );
    }
    counters.extend(frame_counters(events, warmups));

    // Every iteration presents two cards, one hit and one miss, so a warm-up
    // iteration contributes two pairs.
    let present = paired_delta(events, "lookup.start", "card.shown", warmups * 2);
    if !present.is_empty() {
        out.insert(
            "lookup.present".to_string(),
            relax_sub_ms(summarize(&present)),
        );
    }
    let resume = close_to_speaking(events, warmups * 2);
    if !resume.is_empty() {
        out.insert(
            "lookup.resume".to_string(),
            relax_sub_ms(summarize(&resume)),
        );
    }

    cross_check(events, &mut out);
    Ok((out, counters))
}

/// Count measured windows and the over-budget frames inside them. A window
/// with three late frames contributes three, so several late frames in one
/// window are no longer hidden by the worst gap. Old telemetry without
/// `gapsMs` falls back to `longestGapMs` and contributes at most one.
pub fn frame_counters(events: &[Event], warmups: usize) -> BTreeMap<String, CounterBlock> {
    let mut counters = BTreeMap::new();
    for (key, windows) in [
        (TAP_FRAMES_OVER_BUDGET, measured_tap_events(events)),
        (
            SCRUB_FRAMES_OVER_BUDGET,
            measured_events(events, "frame.scrub_window", warmups),
        ),
        (
            SPEED_FRAMES_OVER_BUDGET,
            measured_events(events, "frame.speed_window", warmups),
        ),
        (
            PLAYBACK_FRAMES_OVER_BUDGET,
            measured_events(events, "frame.playback_window", warmups),
        ),
    ] {
        if !windows.is_empty() {
            counters.insert(key.to_string(), frame_counter(&windows));
        }
    }
    counters
}

fn frame_counter(windows: &[&Event]) -> CounterBlock {
    CounterBlock {
        n: windows.len(),
        over: windows
            .iter()
            .map(|window| over_budget_frames(window))
            .sum(),
    }
}

/// One over-budget frame is one adjacent gap above the 60 Hz budget. The
/// ordered list is authoritative; old windows only reported their worst gap.
fn over_budget_frames(window: &Event) -> usize {
    if let Some(gaps) = window.text("gapsMs") {
        return gaps
            .split(',')
            .filter(|gap| {
                gap.trim()
                    .parse::<f64>()
                    .is_ok_and(|ms| ms > FRAME_BUDGET_MS)
            })
            .count();
    }
    usize::from(
        window
            .number("longestGapMs")
            .is_some_and(|ms| ms > FRAME_BUDGET_MS),
    )
}

/// Measured windows of one frame event, warm-ups excluded.
fn measured_events<'a>(events: &'a [Event], name: &str, skip: usize) -> Vec<&'a Event> {
    events
        .iter()
        .filter(|event| event.event == name)
        .skip(skip)
        .collect()
}

fn measured_tap_values(events: &[Event], key: &str) -> Vec<f64> {
    measured_tap_events(events)
        .into_iter()
        .filter_map(|tap| tap.number(key))
        .collect()
}

/// Pair each measured play/pause row with the tap window that precedes it. A
/// resume tap has no row of its own, so it is not counted.
fn measured_tap_events(events: &[Event]) -> Vec<&Event> {
    let mut taps: Vec<&Event> = events
        .iter()
        .filter(|event| event.event == "frame.tap_window")
        .collect();
    taps.sort_by(|left, right| left.t.total_cmp(&right.t));
    let mut used = vec![false; taps.len()];
    let mut last_row = f64::NEG_INFINITY;
    let mut out = Vec::new();
    let mut rows: Vec<&Event> = events
        .iter()
        .filter(|event| {
            event.event == "benchmark.interaction"
                && !event.flag("warmup")
                && matches!(event.text("kind"), Some("play" | "pause"))
        })
        .collect();
    rows.sort_by(|left, right| left.t.total_cmp(&right.t));
    for row in rows {
        let mut best: Option<usize> = None;
        for (index, tap) in taps.iter().enumerate() {
            if used[index] || tap.t <= last_row || tap.t > row.t || row.t - tap.t > 0.5 {
                continue;
            }
            if best.is_none_or(|found| tap.t > taps[found].t) {
                best = Some(index);
            }
        }
        if let Some(index) = best {
            used[index] = true;
            out.push(taps[index]);
        }
        last_row = row.t;
    }
    out
}

/// Pair each measured driver row with the shipped event pair around the same
/// intent and compare the two durations. A disagreement over half the row, or
/// over 1 ms for sub-millisecond handlers, makes the row unstable.
fn cross_check(events: &[Event], out: &mut BTreeMap<String, StatBlock>) {
    for (kind, from, to, alias) in [
        ("play", "tap.play", "speech.speaking", "play.tapToState"),
        ("pause", "tap.pause", "speech.paused", "pause.tapToState"),
        (
            "lookup.hit",
            "lookup.start",
            "lookup.hit",
            "lookup.resolveHit",
        ),
        (
            "lookup.miss",
            "lookup.start",
            "lookup.miss",
            "lookup.resolveMiss",
        ),
    ] {
        let mut diverged = false;
        for row in events.iter().filter(|event| {
            event.event == "benchmark.interaction"
                && !event.flag("warmup")
                && event.text("kind") == Some(kind)
        }) {
            let Some(row_ms) = row.number("ms") else {
                continue;
            };
            let candidates: Vec<&Event> = events
                .iter()
                .filter(|event| event.event == from && event.t <= row.t && row.t - event.t <= 0.5)
                .collect();
            let candidates: Vec<&Event> = if kind.starts_with("lookup") {
                candidates
                    .into_iter()
                    .max_by(|left, right| left.t.total_cmp(&right.t))
                    .into_iter()
                    .collect()
            } else {
                candidates
            };
            let mut best: Option<(f64, f64)> = None;
            for start in candidates {
                let Some(end) = events
                    .iter()
                    .filter(|event| event.event == to && event.t > start.t)
                    .min_by(|left, right| left.t.total_cmp(&right.t))
                else {
                    continue;
                };
                let delta = (end.t - start.t) * 1000.0;
                let difference = (row_ms - delta).abs();
                if best.is_none_or(|(found, _)| difference < found) {
                    best = Some((difference, delta));
                }
            }
            let Some((difference, delta)) = best else {
                continue;
            };
            // A play/pause handler is sub-millisecond; a lookup includes the
            // card and the driver's poll, so its floor is wider.
            let (base, relative): (f64, f64) = if kind.starts_with("lookup") {
                (50.0, 0.75)
            } else {
                (1.0, 0.5)
            };
            let tolerance = base.max(relative * row_ms.max(delta));
            if difference > tolerance {
                diverged = true;
                break;
            }
        }
        if diverged && let Some(stat) = out.get_mut(alias) {
            stat.unstable = true;
        }
    }
}

/// The MAD ratio is meaningless below one millisecond, where timer
/// quantisation dominates.
fn relax_sub_ms(mut stat: StatBlock) -> StatBlock {
    if stat.p50 < crate::stats::MAD_FLOOR_MS {
        stat.unstable = false;
    }
    stat
}

fn measured_field(events: &[Event], name: &str, key: &str, skip: usize) -> Vec<f64> {
    events
        .iter()
        .filter(|event| event.event == name)
        .filter_map(|event| event.number(key))
        .skip(skip)
        .collect()
}

fn paired_delta(events: &[Event], from: &str, to: &str, skip: usize) -> Vec<f64> {
    let starts: Vec<&Event> = events.iter().filter(|event| event.event == from).collect();
    let ends: Vec<&Event> = events.iter().filter(|event| event.event == to).collect();
    starts
        .iter()
        .zip(ends.iter())
        .skip(skip)
        .filter_map(|(start, end)| {
            let delta = (end.t - start.t) * 1000.0;
            (delta >= 0.0).then_some(delta)
        })
        .collect()
}

fn close_to_speaking(events: &[Event], skip: usize) -> Vec<f64> {
    let mut sorted: Vec<&Event> = events.iter().collect();
    sorted.sort_by(|left, right| left.t.total_cmp(&right.t));
    let mut closes = 0;
    let mut pending: Option<f64> = None;
    let mut out = Vec::new();
    for event in sorted {
        if event.event == "card.close" {
            pending = Some(event.t);
            closes += 1;
        } else if event.event == "speech.speaking"
            && let Some(closed) = pending.take()
            && closes > skip
        {
            out.push((event.t - closed) * 1000.0);
        }
    }
    out
}

fn all_event_names(probe: &[Event], interactions: &[Event], launch: &[Vec<Event>]) -> Vec<String> {
    let mut names: BTreeSet<String> = BTreeSet::new();
    for event in probe.iter().chain(interactions.iter()) {
        names.insert(event.event.clone());
    }
    for events in launch {
        for event in events {
            names.insert(event.event.clone());
        }
    }
    names
        .into_iter()
        .filter(|name| !ENVIRONMENT_EVENTS.contains(&name.as_str()))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::{Config, ResultInputs, RunInfo, Runner, build};
    use std::io::Write;
    use std::path::PathBuf;

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "telemetrybench-result-{name}-{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn write(path: &PathBuf, text: &str) {
        let mut file = std::fs::File::create(path).unwrap();
        file.write_all(text.as_bytes()).unwrap();
    }

    fn probe(article: &str, arm: &str, p50: f64) -> String {
        format!(
            "{{\"t\":1,\"session\":\"S\",\"event\":\"probe.sample\",\"fields\":{{\"article\":\"{article}\",\"arm\":\"{arm}\",\"reps\":\"20\",\"ms_p50\":\"{p50}\",\"ms_p95\":\"{}\",\"ms_min\":\"{}\",\"ms_max\":\"{}\",\"blocks\":\"10\",\"words\":\"100\",\"bytes\":\"1000\",\"nodes\":\"20\",\"sentences\":\"5\",\"wpb\":\"10.0\",\"check_ok\":\"1\",\"page_sha256\":\"abc\"}}}}",
            p50 + 1.0,
            p50,
            p50 + 2.0
        )
    }

    #[test]
    fn derives_the_arm_aggregate_from_the_corpus() {
        let dir = temp_dir("aggregate");
        let path = dir.join("telemetry.jsonl");
        let mut text = String::new();
        text.push_str("{\"t\":0,\"session\":\"S\",\"event\":\"probe.start\",\"fields\":{\"build\":\"release\",\"os\":\"macOS\"}}\n");
        let corpus = [
            ("004-averages", 32.127542),
            ("005-great-work", 108.131375),
            ("027-hn", 34.451792),
            ("095-sciencedaily", 62.976750),
        ];
        for (article, extract) in corpus {
            for arm in super::STAGE_ARMS {
                let value = if arm == "extract" { extract } else { 1.0 };
                text.push_str(&probe(article, arm, value));
                text.push('\n');
            }
        }
        write(&path, &text);
        let record = build(&ResultInputs {
            probe: Some(path.display().to_string()),
            head_sha: "abc1234".to_string(),
            runner_image: "img".to_string(),
            corpus: corpus
                .iter()
                .map(|(article, _)| (*article).to_string())
                .collect(),
            config: Config::default(),
            runner: Runner::default(),
            run: RunInfo::default(),
            ..Default::default()
        })
        .unwrap();
        let aggregate = record.metrics.get(super::AGGREGATE).unwrap();
        let expected = 52.396867;
        assert!((aggregate.arms["extract"].p50 - expected).abs() < 1e-4);
        assert_eq!(aggregate.arms["extract"].n, 4);
        assert_eq!(aggregate.words, 0);
        let path = dir.join("record.json");
        record.write(&path).unwrap();
        crate::verify::verify(&path, None, None, "abc1234", false).unwrap();
    }

    #[test]
    fn derives_total_and_skips_a_probe_total_field() {
        let dir = temp_dir("total");
        let path = dir.join("telemetry.jsonl");
        let mut text = String::new();
        text.push_str("{\"t\":0,\"session\":\"S\",\"event\":\"probe.start\",\"fields\":{\"build\":\"release\",\"os\":\"macOS\"}}\n");
        for (index, arm) in super::TOTAL_COMPONENTS.iter().enumerate() {
            text.push_str(&probe("004-averages", arm, (index + 1) as f64));
            text.push('\n');
        }
        text.push_str(&probe("004-averages", "invariant", 9.0));
        text.push('\n');
        write(&path, &text);
        let record = build(&ResultInputs {
            probe: Some(path.display().to_string()),
            head_sha: "abc1234".to_string(),
            runner_image: "img".to_string(),
            corpus: Vec::new(),
            config: Config::default(),
            runner: Runner::default(),
            run: RunInfo::default(),
            ..Default::default()
        })
        .unwrap();
        let article = record.metrics.get("004-averages").unwrap();
        assert_eq!(article.arms["total"].p50, 15.0);
        assert_eq!(article.arms["total"].n, 20);
        assert!(!article.arms.contains_key("probe.total"));
    }

    fn launch_dir(root: &std::path::Path, index: usize, os: &str) {
        let dir = root.join(format!("launch-{index}"));
        std::fs::create_dir_all(&dir).unwrap();
        let text = format!(
            "{{\"t\":0.0,\"session\":\"L{index}\",\"event\":\"launch.process_start\",\"fields\":{{}}}}\n\
             {{\"t\":0.1,\"session\":\"L{index}\",\"event\":\"launch.build\",\"fields\":{{\"configuration\":\"debug\",\"os\":\"{os}\",\"model\":\"arm64\",\"commit\":\"abc1234\"}}}}\n\
             {{\"t\":0.5,\"session\":\"L{index}\",\"event\":\"launch.first_frame\",\"fields\":{{}}}}\n"
        );
        write(&dir.join("telemetry.jsonl"), &text);
    }

    #[test]
    fn rejects_launch_sessions_with_different_configurations() {
        let dir = temp_dir("launch-config");
        launch_dir(&dir, 1, "Version 15");
        launch_dir(&dir, 2, "Version 14");
        let config = Config {
            launch_warmups: 0,
            ..Default::default()
        };
        let error = build(&ResultInputs {
            launch: Some(dir.display().to_string()),
            head_sha: "abc1234".to_string(),
            runner_image: "img".to_string(),
            corpus: Vec::new(),
            config,
            ..Default::default()
        })
        .unwrap_err();
        assert!(error.contains("launch sessions disagree"));
    }

    #[test]
    fn rejects_sessions_that_disagree() {
        let dir = temp_dir("sessions");
        let path = dir.join("telemetry.jsonl");
        let mut text = String::from(
            "{\"t\":0,\"session\":\"S\",\"event\":\"probe.start\",\"fields\":{\"build\":\"release\"}}\n",
        );
        for (index, arm) in super::TOTAL_COMPONENTS.iter().enumerate() {
            let session = if index == 0 { "OTHER" } else { "S" };
            text.push_str(
                &probe("004-averages", arm, 1.0)
                    .replace("\"session\":\"S\"", &format!("\"session\":\"{session}\"")),
            );
            text.push('\n');
        }
        write(&path, &text);
        let error = build(&ResultInputs {
            probe: Some(path.display().to_string()),
            head_sha: "abc1234".to_string(),
            runner_image: "img".to_string(),
            corpus: Vec::new(),
            config: Config::default(),
            ..Default::default()
        })
        .unwrap_err();
        assert!(error.contains("sessions disagree"));
    }

    #[test]
    fn rejects_a_debug_stage_build() {
        let dir = temp_dir("debug-stage");
        let path = dir.join("telemetry.jsonl");
        let mut text = String::from(
            "{\"t\":0,\"session\":\"S\",\"event\":\"probe.start\",\"fields\":{\"build\":\"debug\"}}\n",
        );
        for arm in super::TOTAL_COMPONENTS {
            text.push_str(&probe("004-averages", arm, 1.0));
            text.push('\n');
        }
        write(&path, &text);
        let error = build(&ResultInputs {
            probe: Some(path.display().to_string()),
            head_sha: "abc1234".to_string(),
            runner_image: "img".to_string(),
            corpus: Vec::new(),
            config: Config::default(),
            ..Default::default()
        })
        .unwrap_err();
        assert!(error.contains("expected release"));
    }

    #[test]
    fn counts_frames_over_budget_from_the_measured_windows() {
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
        let (_, counters) = super::interaction_metrics(&events, 0).unwrap();
        let tap = &counters[super::TAP_FRAMES_OVER_BUDGET];
        assert_eq!((tap.n, tap.over), (2, 1));
        let scrub = &counters[super::SCRUB_FRAMES_OVER_BUDGET];
        assert_eq!((scrub.n, scrub.over), (2, 1));
    }

    #[test]
    fn counts_every_over_budget_frame_in_a_window() {
        let text = "\
{\"t\":1.0,\"session\":\"S\",\"event\":\"frame.tap_window\",\"fields\":{\"tapToStateMs\":\"0.1\",\"longestGapMs\":\"40.00\",\"gapsMs\":\"10.00,30.00,40.00\"}}
{\"t\":1.1,\"session\":\"S\",\"event\":\"benchmark.interaction\",\"fields\":{\"kind\":\"play\",\"ms\":\"0.1\",\"outcome\":\"ok\"}}
{\"t\":2.0,\"session\":\"S\",\"event\":\"frame.tap_window\",\"fields\":{\"tapToStateMs\":\"0.1\",\"longestGapMs\":\"20.00\",\"gapsMs\":\"10.00,20.00\"}}
{\"t\":2.1,\"session\":\"S\",\"event\":\"benchmark.interaction\",\"fields\":{\"kind\":\"pause\",\"ms\":\"0.1\",\"outcome\":\"ok\"}}
{\"t\":3.0,\"session\":\"S\",\"event\":\"frame.speed_window\",\"fields\":{\"longestGapMs\":\"50.00\",\"gapsMs\":\"10.00,50.00\"}}
{\"t\":4.0,\"session\":\"S\",\"event\":\"frame.playback_window\",\"fields\":{\"longestGapMs\":\"30.00\",\"gapsMs\":\"10.00,20.00,30.00\"}}
";
        let events =
            crate::events::parse_jsonl(text, std::path::Path::new("counters.jsonl")).unwrap();
        let counters = super::frame_counters(&events, 0);
        let tap = &counters[super::TAP_FRAMES_OVER_BUDGET];
        assert_eq!((tap.n, tap.over), (2, 3));
        let speed = &counters[super::SPEED_FRAMES_OVER_BUDGET];
        assert_eq!((speed.n, speed.over), (1, 1));
        let playback = &counters[super::PLAYBACK_FRAMES_OVER_BUDGET];
        assert_eq!((playback.n, playback.over), (1, 2));
    }

    #[test]
    fn a_speed_step_carries_a_handler_row_and_a_window() {
        let text = "\
{\"t\":1.0,\"session\":\"S\",\"event\":\"benchmark.interaction\",\"fields\":{\"kind\":\"speed.apply\",\"ms\":\"1.2\",\"outcome\":\"ok\",\"frame\":\"present\"}}
{\"t\":1.0,\"session\":\"S\",\"event\":\"frame.speed_window\",\"fields\":{\"framesToState\":\"0\",\"longestGapMs\":\"20.00\",\"gapsMs\":\"10.00,20.00\"}}
{\"t\":2.0,\"session\":\"S\",\"event\":\"frame.playback_window\",\"fields\":{\"framesToState\":\"0\",\"longestGapMs\":\"30.00\",\"gapsMs\":\"10.00,30.00\"}}
";
        let events = crate::events::parse_jsonl(text, std::path::Path::new("speed.jsonl")).unwrap();
        let (interactions, counters) = super::interaction_metrics(&events, 0).unwrap();
        assert_eq!(interactions["speed.apply"].p50, 1.2);
        let speed = &counters[super::SPEED_FRAMES_OVER_BUDGET];
        assert_eq!((speed.n, speed.over), (1, 1));
        let playback = &counters[super::PLAYBACK_FRAMES_OVER_BUDGET];
        assert_eq!((playback.n, playback.over), (1, 1));
    }

    #[test]
    fn a_new_stat_has_no_drops_field() {
        let value = serde_json::to_value(crate::stats::summarize(&[1.0, 2.0])).unwrap();
        assert!(value.get("drops").is_none());
    }
}
