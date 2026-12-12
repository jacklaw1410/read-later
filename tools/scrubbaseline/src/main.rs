//! #184 scrub-baseline analysis.
//!
//! Reads `interaction-telemetry.jsonl` files from the Developer interaction
//! harness runs (current main vs the parent of #107) and reports, per side:
//! per-view SwiftUI body counts per wash tick segmented by the telemetry
//! event that triggered each `body.counters` snapshot (`scrubPreview`,
//! `scrubCommit`, `voiceTick`, `scroll`, `scrubBegin`), hitch counts from
//! the `frame.*_window` gap lists, and the scrub/voice event tallies the
//! segmentation rests on. Output is Markdown on stdout, ready to paste
//! into the #23 targets comment.
//!
//! A tick's counts are the delta between consecutive snapshots in file
//! order, attributed to the later snapshot's segment: the first snapshot
//! in a file is the baseline and contributes no tick.

use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::process::ExitCode;

const DEFAULT_BUDGET_MS: f64 = 16.68;

/// Views in report order. `blockTotal`/`blockMax` are derived from the
/// per-block `block.<id>` keys; anything else in the counts rides after
/// them in sorted order (per-block keys are reported in their own table).
const NAMED_VIEWS: &[&str] = &[
    "readerScreen",
    "readerView",
    "readerDocument",
    "blockTotal",
    "blockMax",
    "rail",
    "clock",
    "transport",
    "playerBar",
    "lookupCard",
    "missCard",
    "scrollSurface",
    "scrollSurfaceUpdate",
    "scrollOffset",
];

const SEGMENTS: &[&str] = &["scrubPreview", "scrubCommit", "voiceTick", "scroll", "scrubBegin"];

#[derive(Default, Debug)]
struct Run {
    /// segment -> view -> per-tick deltas, in file order.
    ticks: BTreeMap<String, BTreeMap<String, Vec<i64>>>,
    /// One entry per drag cycle (scrubBegin snapshot through its
    /// scrubCommit snapshot, inclusive): summed per-view deltas.
    /// Cycle totals survive the snapshot-flush race that segment
    /// attribution does not.
    cycles: Vec<BTreeMap<String, i64>>,
    snapshots_per_segment: BTreeMap<String, usize>,
    scrub_begins: usize,
    scrub_commits: usize,
    hitches_per_window: BTreeMap<String, usize>,
    windows_per_type: BTreeMap<String, usize>,
}

fn parse_counts(raw: &str) -> BTreeMap<String, i64> {
    let mut counts = BTreeMap::new();
    for pair in raw.split(',') {
        if let Some((key, value)) = pair.split_once('=') {
            if let Ok(value) = value.trim().parse::<i64>() {
                counts.insert(key.trim().to_string(), value);
            }
        }
    }
    counts
}

fn delta_views(prev: &BTreeMap<String, i64>, next: &BTreeMap<String, i64>) -> BTreeMap<String, i64> {
    let mut views: BTreeMap<String, i64> = BTreeMap::new();
    let mut block_total: i64 = 0;
    let mut block_max: i64 = 0;
    for (key, value) in next {
        let delta = (value - prev.get(key).copied().unwrap_or(0)).max(0);
        if let Some(id) = key.strip_prefix("block.") {
            block_total += delta;
            block_max = block_max.max(delta);
            views.insert(format!("block.{id}"), delta);
        } else {
            views.insert(key.clone(), delta);
        }
    }
    views.insert("blockTotal".to_string(), block_total);
    views.insert("blockMax".to_string(), block_max);
    views
}

fn median(values: &[i64]) -> f64 {
    if values.is_empty() {
        return 0.0;
    }
    let mut sorted = values.to_vec();
    sorted.sort_unstable();
    let mid = sorted.len() / 2;
    if sorted.len() % 2 == 1 {
        sorted[mid] as f64
    } else {
        (sorted[mid - 1] as f64 + sorted[mid] as f64) / 2.0
    }
}

fn worst(values: &[i64]) -> i64 {
    values.iter().copied().max().unwrap_or(0)
}

fn fmt_median(value: f64) -> String {
    if value.fract() == 0.0 {
        format!("{}", value as i64)
    } else {
        format!("{value:.1}")
    }
}

fn over_budget(event: &serde_json::Value, budget_ms: f64) -> usize {
    let fields = event.get("fields");
    if let Some(gaps) = fields.and_then(|f| f.get("gapsMs")).and_then(|v| v.as_str()) {
        return gaps
            .split(',')
            .filter_map(|gap| gap.trim().parse::<f64>().ok())
            .filter(|gap| *gap > budget_ms)
            .count();
    }
    fields
        .and_then(|f| f.get("longestGapMs"))
        .and_then(|v| v.as_str())
        .and_then(|v| v.parse::<f64>().ok())
        .filter(|longest| *longest > budget_ms)
        .map_or(0, |_| 1)
}

fn analyze(text: &str, budget_ms: f64) -> Run {
    let mut run = Run::default();
    let mut previous: Option<BTreeMap<String, i64>> = None;
    let mut cycle: Option<BTreeMap<String, i64>> = None;
    for line in text.lines() {
        let Ok(event) = serde_json::from_str::<serde_json::Value>(line) else {
            continue;
        };
        let Some(name) = event.get("event").and_then(|v| v.as_str()) else {
            continue;
        };
        match name {
            "body.counters" => {
                let fields = event.get("fields");
                let segment = fields
                    .and_then(|f| f.get("segment"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("unknown")
                    .to_string();
                *run.snapshots_per_segment.entry(segment.clone()).or_default() += 1;
                let counts = parse_counts(
                    fields
                        .and_then(|f| f.get("counts"))
                        .and_then(|v| v.as_str())
                        .unwrap_or(""),
                );
                if let Some(prev) = &previous {
                    let deltas = delta_views(prev, &counts);
                    let segment_ticks = run.ticks.entry(segment.clone()).or_default();
                    for (view, delta) in &deltas {
                        segment_ticks.entry(view.clone()).or_default().push(*delta);
                    }
                    match segment.as_str() {
                        "scrubBegin" => cycle = Some(deltas),
                        "scrubCommit" => {
                            if let Some(mut acc) = cycle.take() {
                                for (view, delta) in &deltas {
                                    *acc.entry(view.clone()).or_default() += *delta;
                                }
                                run.cycles.push(acc);
                            }
                        }
                        _ => {
                            if let Some(acc) = &mut cycle {
                                for (view, delta) in &deltas {
                                    *acc.entry(view.clone()).or_default() += *delta;
                                }
                            }
                        }
                    }
                }
                previous = Some(counts);
            }
            "scrub.begin" => run.scrub_begins += 1,
            "scrub.commit" => run.scrub_commits += 1,
            _ if name.starts_with("frame.") && name.ends_with("_window") => {
                let over = over_budget(&event, budget_ms);
                *run.hitches_per_window.entry(name.to_string()).or_default() += over;
                *run.windows_per_type.entry(name.to_string()).or_default() += 1;
            }
            _ => {}
        }
    }
    run
}

#[derive(Default)]
struct Side {
    runs: Vec<Run>,
}

impl Side {
    fn pooled(&self, segment: &str, view: &str) -> Vec<i64> {
        self.runs
            .iter()
            .flat_map(|run| {
                run.ticks
                    .get(segment)
                    .and_then(|views| views.get(view))
                    .cloned()
                    .unwrap_or_default()
            })
            .collect()
    }

    fn tick_count(&self, segment: &str) -> usize {
        // Every tick records every view present in that snapshot, so any
        // view's delta list length is the segment's tick count; use the
        // longest list to stay correct when a view appears mid-run.
        self.runs
            .iter()
            .map(|run| {
                run.ticks
                    .get(segment)
                    .map(|views| views.values().map(Vec::len).max().unwrap_or(0))
                    .unwrap_or(0)
            })
            .sum()
    }

    fn pooled_cycles(&self, view: &str) -> Vec<i64> {
        self.runs
            .iter()
            .flat_map(|run| {
                run.cycles
                    .iter()
                    .map(|cycle| cycle.get(view).copied().unwrap_or(0))
                    .collect::<Vec<i64>>()
            })
            .collect()
    }

    fn cycle_count(&self) -> usize {
        self.runs.iter().map(|run| run.cycles.len()).sum()
    }

    fn snapshots(&self, segment: &str) -> usize {
        self.runs
            .iter()
            .map(|run| run.snapshots_per_segment.get(segment).copied().unwrap_or(0))
            .sum()
    }

    fn total_hitches(&self, window: &str) -> usize {
        self.runs
            .iter()
            .map(|run| run.hitches_per_window.get(window).copied().unwrap_or(0))
            .sum()
    }

    fn total_windows(&self, window: &str) -> usize {
        self.runs
            .iter()
            .map(|run| run.windows_per_type.get(window).copied().unwrap_or(0))
            .sum()
    }
}

fn views_for(main: &Side, base: &Side) -> Vec<String> {
    let mut views: Vec<String> = NAMED_VIEWS.iter().map(|view| view.to_string()).collect();
    let mut extra: Vec<String> = Vec::new();
    for side in [main, base] {
        for run in &side.runs {
            for segment_ticks in run.ticks.values() {
                for view in segment_ticks.keys() {
                    if !views.contains(view) && !view.starts_with("block.") && !extra.contains(view) {
                        extra.push(view.clone());
                    }
                }
            }
        }
    }
    extra.sort();
    views.extend(extra);
    views
}

fn block_ids(main: &Side, base: &Side) -> Vec<String> {
    let mut ids: Vec<String> = Vec::new();
    for side in [main, base] {
        for run in &side.runs {
            if let Some(views) = run.ticks.get("scrubPreview") {
                for view in views.keys() {
                    if view.starts_with("block.") && !ids.contains(view) {
                        ids.push(view.clone());
                    }
                }
            }
        }
    }
    ids.sort_by_key(|view| view.trim_start_matches("block.").parse::<i64>().unwrap_or(i64::MAX));
    ids
}

fn segment_table(main: &Side, base: &Side, segment: &str, views: &[String]) -> String {
    let mut out = format!(
        "### Segment `{segment}` (main ticks {}, base ticks {})\n\n",
        main.tick_count(segment),
        base.tick_count(segment)
    );
    out.push_str("| View | main median | main worst | base median | base worst |\n");
    out.push_str("|---|---:|---:|---:|---:|\n");
    for view in views {
        let main_values = main.pooled(segment, view);
        let base_values = base.pooled(segment, view);
        let cell = |values: &[i64]| -> (String, String) {
            if values.is_empty() {
                ("absent".to_string(), "absent".to_string())
            } else {
                (fmt_median(median(values)), worst(values).to_string())
            }
        };
        let (main_med, main_worst) = cell(&main_values);
        let (base_med, base_worst) = cell(&base_values);
        out.push_str(&format!(
            "| {view} | {main_med} | {main_worst} | {base_med} | {base_worst} |\n"
        ));
    }
    out.push('\n');
    out
}

fn report(main: &Side, base: &Side, budget_ms: f64) -> String {
    let views = views_for(main, base);
    let mut out = String::new();
    out.push_str("# Scrub baseline (#184): per-view body counts per wash tick\n\n");
    out.push_str(&format!(
        "Runs: main {}, base {}. Frames over the {:.2} ms budget count as hitches. \
         A tick is the delta between consecutive `body.counters` snapshots, \
         attributed to the later snapshot's segment.\n\n",
        main.runs.len(),
        base.runs.len(),
        budget_ms
    ));
    out.push_str(
        "Counting: warmup-inclusive — every snapshot after the first in each file, \
         warmup iterations included; the harness's drop-first frame convention is \
         not applied. Segment attribution is racy at flush boundaries (bodies that \
         run after a snapshot's async emit land in the next segment), so \
         drag-cycle totals below are the robust unit, not single-segment medians. \
         `readerDocument` duplicates `readerView` deltas (the helper is called \
         from `ReaderView.body`); `scrollSurface`/`scrollSurfaceUpdate`/`scrollOffset` \
         are ticked at different sites per side and are not like-for-like. \
         `absent` means the key never appeared on that side, not zero samples.\n\n",
    );
    for segment in SEGMENTS {
        if main.snapshots(segment) == 0 && base.snapshots(segment) == 0 {
            continue;
        }
        out.push_str(&segment_table(main, base, segment, &views));
    }

    // Drag-cycle totals: the race-surviving unit (B1).
    out.push_str("## Drag-cycle totals (scrubBegin→scrubCommit, inclusive sums)\n\n");
    out.push_str(&format!(
        "Cycles: main {}, base {} (one per drag). Per-cycle values are sums of \
         per-tick deltas across the cycle, so begin/commit boundary flush timing \
         cannot move work between cycles.\n\n",
        main.cycle_count(),
        base.cycle_count()
    ));
    out.push_str("| View | main median | main worst | base median | base worst |\n");
    out.push_str("|---|---:|---:|---:|---:|\n");
    for view in [
        "readerScreen",
        "readerView",
        "blockTotal",
        "rail",
        "clock",
        "transport",
    ] {
        let main_values = main.pooled_cycles(view);
        let base_values = base.pooled_cycles(view);
        out.push_str(&format!(
            "| {view} | {} | {} | {} | {} |\n",
            fmt_median(median(&main_values)),
            worst(&main_values),
            fmt_median(median(&base_values)),
            worst(&base_values)
        ));
    }
    out.push('\n');
    for (name, side) in [("main", main), ("base", base)] {
        let cycles = side.pooled_cycles("blockTotal");
        let at_20 = cycles.iter().filter(|value| **value == 20).count();
        let at_10 = cycles.iter().filter(|value| **value == 10).count();
        out.push_str(&format!(
            "{name} blockTotal per cycle: exactly 20 in {at_20}/{} cycles, \
             exactly 10 in {at_10}, other values in {}.\n\n",
            cycles.len(),
            cycles.len() - at_20 - at_10
        ));
    }

    // Per-run blockTotal medians by segment (pooled medians can hide
    // knife-edge splits; see B1).
    out.push_str("## Per-run blockTotal medians by segment\n\n");
    out.push_str("| Run |");
    for segment in SEGMENTS {
        out.push_str(&format!(" {segment} |"));
    }
    out.push('\n');
    out.push_str("|---|");
    for _ in SEGMENTS {
        out.push_str("---:|");
    }
    out.push('\n');
    for (name, side) in [("main", main), ("base", base)] {
        for (index, run) in side.runs.iter().enumerate() {
            out.push_str(&format!("| {name}-{} |", index + 1));
            for segment in SEGMENTS {
                let values = run
                    .ticks
                    .get(*segment)
                    .and_then(|views| views.get("blockTotal"))
                    .map(Vec::as_slice)
                    .unwrap_or(&[]);
                let cell = if values.is_empty() {
                    "absent".to_string()
                } else {
                    fmt_median(median(values))
                };
                out.push_str(&format!(" {cell} |"));
            }
            out.push('\n');
        }
    }
    out.push('\n');

    let blocks = block_ids(main, base);
    if !blocks.is_empty() {
        out.push_str("### Per-block views, `scrubPreview` segment\n\n");
        out.push_str("| Block | main median | main worst | base median | base worst |\n");
        out.push_str("|---|---:|---:|---:|---:|\n");
        for view in &blocks {
            let main_values = main.pooled("scrubPreview", view);
            let base_values = base.pooled("scrubPreview", view);
            let cell = |values: &[i64]| -> (String, String) {
                if values.is_empty() {
                    ("absent".to_string(), "absent".to_string())
                } else {
                    (fmt_median(median(values)), worst(values).to_string())
                }
            };
            let (main_med, main_worst) = cell(&main_values);
            let (base_med, base_worst) = cell(&base_values);
            out.push_str(&format!(
                "| {} | {main_med} | {main_worst} | {base_med} | {base_worst} |\n",
                view.trim_start_matches("block."),
            ));
        }
        out.push('\n');
    }

    out.push_str("## Hitch counts (frame windows over budget)\n\n");
    out.push_str("| Window | main over / windows | base over / windows |\n");
    out.push_str("|---|---:|---:|\n");
    let mut windows: Vec<String> = Vec::new();
    for side in [main, base] {
        for run in &side.runs {
            for window in run.windows_per_type.keys() {
                if !windows.contains(window) {
                    windows.push(window.clone());
                }
            }
        }
    }
    windows.sort();
    for window in &windows {
        out.push_str(&format!(
            "| {window} | {} / {} | {} / {} |\n",
            main.total_hitches(window),
            main.total_windows(window),
            base.total_hitches(window),
            base.total_windows(window)
        ));
    }
    out.push('\n');

    out.push_str("## Event tallies and snapshot counts\n\n");
    out.push_str("| Side | runs | scrub.begin | scrub.commit |");
    for segment in SEGMENTS {
        out.push_str(&format!(" {segment} snapshots |"));
    }
    out.push('\n');
    out.push_str("|---|---:|---:|---:|");
    for _ in SEGMENTS {
        out.push_str("---:|");
    }
    out.push('\n');
    for (name, side) in [("main", main), ("base", base)] {
        out.push_str(&format!(
            "| {name} | {} | {} | {} |",
            side.runs.len(),
            side.runs.iter().map(|run| run.scrub_begins).sum::<usize>(),
            side.runs.iter().map(|run| run.scrub_commits).sum::<usize>()
        ));
        for segment in SEGMENTS {
            out.push_str(&format!(" {} |", side.snapshots(segment)));
        }
        out.push('\n');
    }
    out.push('\n');

    out.push_str("## Run-to-run spread (readerScreen median per tick)\n\n");
    out.push_str("| Run | main scrubPreview | main voiceTick | base scrubPreview | base voiceTick |\n");
    out.push_str("|---|---:|---:|---:|---:|\n");
    let rows = main.runs.len().max(base.runs.len());
    for index in 0..rows {
        let cell = |side: &Side, segment: &str| -> String {
            side.runs
                .get(index)
                .map(|run| {
                    fmt_median(median(
                        run.ticks
                            .get(segment)
                            .and_then(|views| views.get("readerScreen"))
                            .map(Vec::as_slice)
                            .unwrap_or(&[]),
                    ))
                })
                .unwrap_or_else(|| "—".to_string())
        };
        out.push_str(&format!(
            "| {} | {} | {} | {} | {} |\n",
            index + 1,
            cell(main, "scrubPreview"),
            cell(main, "voiceTick"),
            cell(base, "scrubPreview"),
            cell(base, "voiceTick")
        ));
    }
    out.push('\n');
    out
}

const USAGE: &str =
    "usage: scrubbaseline --main <telemetry.jsonl>... --base <telemetry.jsonl>... [--budget-ms N] \
     (each of --main/--base consumes every following path up to the next flag)";

#[derive(Default, Debug, PartialEq)]
struct Cli {
    main_paths: Vec<String>,
    base_paths: Vec<String>,
    budget_ms: f64,
    help: bool,
}

/// Parses argv (without program name). `--main`/`--base` consume every
/// following non-flag argument; a bare path elsewhere, an unknown flag,
/// or a missing value is an error, never a silent drop.
fn parse_args(args: &[String]) -> Result<Cli, String> {
    let mut cli = Cli {
        budget_ms: DEFAULT_BUDGET_MS,
        ..Cli::default()
    };
    let mut iter = args.iter().peekable();
    while let Some(arg) = iter.next() {
        match arg.as_str() {
            "--main" | "--base" => {
                let target = if arg == "--main" {
                    &mut cli.main_paths
                } else {
                    &mut cli.base_paths
                };
                let flag = arg.clone();
                while let Some(next) = iter.peek() {
                    if next.starts_with("--") {
                        break;
                    }
                    target.push(iter.next().unwrap().clone());
                }
                if target.is_empty() {
                    return Err(format!("{flag} needs at least one path"));
                }
            }
            "--budget-ms" => {
                let value = iter
                    .next()
                    .ok_or_else(|| "--budget-ms needs a value".to_string())?;
                cli.budget_ms = value
                    .parse()
                    .map_err(|_| format!("--budget-ms value {value} is not a number"))?;
            }
            "-h" | "--help" => cli.help = true,
            other => return Err(format!("unknown argument {other}")),
        }
    }
    Ok(cli)
}

fn load_side(paths: &[String], budget_ms: f64) -> Result<Side, String> {
    let mut side = Side::default();
    for path in paths {
        let text = fs::read_to_string(path)
            .map_err(|error| format!("cannot read {path}: {error}"))?;
        side.runs.push(analyze(&text, budget_ms));
    }
    Ok(side)
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    let cli = match parse_args(&args) {
        Ok(cli) => cli,
        Err(error) => {
            eprintln!("scrubbaseline: {error}");
            eprintln!("{USAGE}");
            return ExitCode::FAILURE;
        }
    };
    if cli.help {
        println!("{USAGE}");
        return ExitCode::SUCCESS;
    }
    let Cli {
        main_paths,
        base_paths,
        budget_ms,
        ..
    } = cli;
    if main_paths.is_empty() || base_paths.is_empty() {
        eprintln!("{USAGE}");
        return ExitCode::FAILURE;
    }
    let main = match load_side(&main_paths, budget_ms) {
        Ok(side) => side,
        Err(error) => {
            eprintln!("scrubbaseline: {error}");
            return ExitCode::FAILURE;
        }
    };
    let base = match load_side(&base_paths, budget_ms) {
        Ok(side) => side,
        Err(error) => {
            eprintln!("scrubbaseline: {error}");
            return ExitCode::FAILURE;
        }
    };
    print!("{}", report(&main, &base, budget_ms));
    ExitCode::SUCCESS
}


#[cfg(test)]
mod tests {
    use super::*;

    fn event(name: &str, fields: &[(&str, &str)]) -> String {
        let fields: serde_json::Map<String, serde_json::Value> = fields
            .iter()
            .map(|(key, value)| (key.to_string(), serde_json::Value::String(value.to_string())))
            .collect();
        serde_json::json!({"t": 1.0, "iso": "", "session": "s", "event": name, "fields": fields}).to_string()
    }

    fn snapshot(segment: &str, counts: &str) -> String {
        event("body.counters", &[("segment", segment), ("counts", counts), ("word", "3")])
    }

    #[test]
    fn deltas_attribute_to_later_segment() {
        let text = [
            snapshot("scrubPreview", "readerScreen=1,block.1=2,block.2=0"),
            snapshot("scrubPreview", "readerScreen=2,block.1=3,block.2=4"),
            snapshot("voiceTick", "readerScreen=2,block.1=3,block.2=4,rail=1"),
        ]
        .join("\n");
        let run = analyze(&text, DEFAULT_BUDGET_MS);
        assert_eq!(run.ticks["scrubPreview"]["readerScreen"], vec![1]);
        assert_eq!(run.ticks["scrubPreview"]["blockTotal"], vec![5]);
        assert_eq!(run.ticks["scrubPreview"]["blockMax"], vec![4]);
        assert_eq!(run.ticks["voiceTick"]["rail"], vec![1]);
        assert_eq!(run.snapshots_per_segment["scrubPreview"], 2);
    }

    #[test]
    fn median_and_worst() {
        assert_eq!(median(&[]), 0.0);
        assert_eq!(median(&[7]), 7.0);
        assert_eq!(median(&[1, 9, 3]), 3.0);
        assert_eq!(median(&[1, 2, 3, 4]), 2.5);
        assert_eq!(worst(&[1, 9, 3]), 9);
        assert_eq!(fmt_median(2.5), "2.5");
        assert_eq!(fmt_median(3.0), "3");
    }

    #[test]
    fn hitches_count_gaps_over_budget() {
        let text = [
            event("frame.scrub_window", &[("gapsMs", "10,20,33,16")]),
            event("frame.scrub_window", &[("longestGapMs", "50")]),
            event("frame.scrub_window", &[("gapsMs", "")]),
            event("scrub.commit", &[("word", "1")]),
        ]
        .join("\n");
        let run = analyze(&text, DEFAULT_BUDGET_MS);
        assert_eq!(run.hitches_per_window["frame.scrub_window"], 3);
        assert_eq!(run.windows_per_type["frame.scrub_window"], 3);
        assert_eq!(run.scrub_commits, 1);
    }

    #[test]
    fn report_renders_both_sides() {
        let main = Side {
            runs: vec![analyze(&snapshot("voiceTick", "readerScreen=1,block.1=1"), DEFAULT_BUDGET_MS)],
        };
        let text = [
            snapshot("voiceTick", "readerScreen=1,block.1=1"),
            snapshot("voiceTick", "readerScreen=1,block.1=2"),
        ]
        .join("\n");
        let base = Side {
            runs: vec![analyze(&text, DEFAULT_BUDGET_MS)],
        };
        let rendered = report(&main, &base, DEFAULT_BUDGET_MS);
        assert!(rendered.contains("readerScreen"));
        assert!(rendered.contains("Segment `voiceTick`"));
        assert!(rendered.contains("| main | 1 |"));
    }

    #[test]
    fn parse_args_consumes_all_following_paths_per_flag() {
        let args: Vec<String> = [
            "--main", "m1.jsonl", "m2.jsonl", "m3.jsonl", "--base", "b1.jsonl", "b2.jsonl",
        ]
        .iter()
        .map(|arg| arg.to_string())
        .collect();
        let cli = parse_args(&args).expect("multi-path parse");
        assert_eq!(cli.main_paths, vec!["m1.jsonl", "m2.jsonl", "m3.jsonl"]);
        assert_eq!(cli.base_paths, vec!["b1.jsonl", "b2.jsonl"]);
    }

    #[test]
    fn parse_args_rejects_unknown_and_bare_arguments() {
        assert!(parse_args(&["--main".into(), "m.jsonl".into(), "--bogus".into()]).is_err());
        assert!(parse_args(&["m.jsonl".into()]).is_err());
        assert!(parse_args(&["--main".into()]).is_err());
        assert!(parse_args(&["--budget-ms".into()]).is_err());
        assert!(parse_args(&["--budget-ms".into(), "soon".into()]).is_err());
    }

    #[test]
    fn drag_cycle_sums_begin_preview_commit() {
        let text = [
            snapshot("voiceTick", "block.1=0"),
            snapshot("scrubBegin", "block.1=10"),
            snapshot("scrubPreview", "block.1=10"),
            snapshot("scrubCommit", "block.1=20"),
            snapshot("scrubBegin", "block.1=21"),
            snapshot("scrubCommit", "block.1=22"),
        ]
        .join("\n");
        let run = analyze(&text, DEFAULT_BUDGET_MS);
        assert_eq!(run.cycles.len(), 2);
        assert_eq!(run.cycles[0]["blockTotal"], 20);
        assert_eq!(run.cycles[1]["blockTotal"], 2);
    }

    #[test]
    fn unreadable_input_is_an_error_not_an_empty_run() {
        assert!(load_side(&["/nonexistent/scrubbaseline-run.jsonl".to_string()], DEFAULT_BUDGET_MS).is_err());
    }
}
