//! #184 scrub-baseline analysis (Tier 1: harness outputs only).
//!
//! Reads the artifacts the Developer interaction harness already emits —
//! `interaction-telemetry.jsonl` (frame windows, scrub begin/commit,
//! checkpoint ticks) and, optionally, signpost log excerpts with the
//! `Duration (scrub)` measured lines — and reports hitch counts segmented
//! by scrub state from the telemetry stream itself. No app-side body
//! counters are involved; the one-off body-count exploration that
//! produced the #23 baseline tables was applied on measurement branches
//! and removed, and is not reproduced here.
//!
//! A frame window counts as during-scrub when it appears between a
//! `scrub.begin` and its `scrub.commit`, or immediately after that
//! commit (the frame monitor emits the scrub window just past the
//! commit that ends the interval it measures). Counting is
//! warmup-inclusive: every event in each file, warmup iterations
//! included (the harness's own drop-first frame-counter convention is
//! not applied). Voice wash ticks are counted as `store.write` events
//! with source `tick` (the checkpoint write is the tick's durable
//! record).

use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::process::ExitCode;

const DEFAULT_BUDGET_MS: f64 = 16.68;
const USAGE: &str = "usage: scrubbaseline --main <telemetry.jsonl>... --base <telemetry.jsonl>... \
     [--signpost <log-excerpt>...] [--budget-ms N] \
     (each path flag consumes every following path up to the next flag)";

#[derive(Default, Debug)]
struct Run {
    /// window type -> segment -> (over-budget frames, windows)
    hitches: BTreeMap<String, BTreeMap<String, (usize, usize)>>,
    /// window type -> longest single gap seen (ms).
    worst_gap: BTreeMap<String, f64>,
    scrub_begins: usize,
    scrub_commits: usize,
    voice_ticks: usize,
    lookup_starts: usize,
    lookup_hits: usize,
    lookup_misses: usize,
}

#[derive(Default)]
struct Side {
    runs: Vec<Run>,
}

impl Side {
    fn window(&self, window: &str, segment: &str) -> (usize, usize) {
        self.runs.iter().fold((0, 0), |acc, run| {
            let cell = run
                .hitches
                .get(window)
                .and_then(|segments| segments.get(segment))
                .copied()
                .unwrap_or((0, 0));
            (acc.0 + cell.0, acc.1 + cell.1)
        })
    }

    fn window_total(&self, window: &str) -> (usize, usize) {
        let during = self.window(window, "duringScrub");
        let outside = self.window(window, "outsideScrub");
        (during.0 + outside.0, during.1 + outside.1)
    }

    fn worst_gap(&self, window: &str) -> f64 {
        self.runs
            .iter()
            .filter_map(|run| run.worst_gap.get(window).copied())
            .fold(0.0, f64::max)
    }

    fn window_types(&self) -> Vec<String> {
        let mut types: Vec<String> = Vec::new();
        for run in &self.runs {
            for window in run.hitches.keys() {
                if !types.contains(window) {
                    types.push(window.clone());
                }
            }
        }
        types.sort();
        types
    }
}

fn gaps_over(event: &serde_json::Value, budget_ms: f64) -> (usize, f64) {
    let fields = event.get("fields");
    if let Some(gaps) = fields.and_then(|f| f.get("gapsMs")).and_then(|v| v.as_str()) {
        let parsed: Vec<f64> = gaps
            .split(',')
            .filter_map(|gap| gap.trim().parse::<f64>().ok())
            .collect();
        let over = parsed.iter().filter(|gap| **gap > budget_ms).count();
        let worst = parsed.iter().copied().fold(0.0, f64::max);
        return (over, worst);
    }
    let longest = fields
        .and_then(|f| f.get("longestGapMs"))
        .and_then(|v| v.as_str())
        .and_then(|v| v.parse::<f64>().ok())
        .unwrap_or(0.0);
    (usize::from(longest > budget_ms), longest)
}

fn analyze(text: &str, budget_ms: f64) -> Run {
    let mut run = Run::default();
    let mut in_scrub = false;
    // A scrub frame window is emitted just after its commit; the first
    // window after a commit still belongs to that drag.
    let mut awaiting_window = false;
    for line in text.lines() {
        let Ok(event) = serde_json::from_str::<serde_json::Value>(line) else {
            continue;
        };
        let Some(name) = event.get("event").and_then(|v| v.as_str()) else {
            continue;
        };
        match name {
            "scrub.begin" => {
                run.scrub_begins += 1;
                in_scrub = true;
                awaiting_window = false;
            }
            "scrub.commit" => {
                run.scrub_commits += 1;
                in_scrub = false;
                awaiting_window = true;
            }
            "store.write" => {
                let source = event
                    .get("fields")
                    .and_then(|f| f.get("source"))
                    .and_then(|v| v.as_str());
                if source == Some("tick") {
                    run.voice_ticks += 1;
                }
            }
            "lookup.start" => run.lookup_starts += 1,
            "lookup.hit" => run.lookup_hits += 1,
            "lookup.miss" => run.lookup_misses += 1,
            _ if name.starts_with("frame.") && name.ends_with("_window") => {
                let segment = if in_scrub || awaiting_window {
                    "duringScrub"
                } else {
                    "outsideScrub"
                };
                awaiting_window = false;
                let (over, worst) = gaps_over(&event, budget_ms);
                let cell = run
                    .hitches
                    .entry(name.to_string())
                    .or_default()
                    .entry(segment.to_string())
                    .or_default();
                cell.0 += over;
                cell.1 += 1;
                let slot = run.worst_gap.entry(name.to_string()).or_default();
                if worst > *slot {
                    *slot = worst;
                }
            }
            _ => {}
        }
    }
    run
}

#[derive(Default, Debug, PartialEq)]
struct Cli {
    main_paths: Vec<String>,
    base_paths: Vec<String>,
    signpost_paths: Vec<String>,
    budget_ms: f64,
    help: bool,
}

/// Parses argv (without program name). Each path flag consumes every
/// following non-flag argument and must receive at least one path per
/// occurrence; unknown flags, bare paths, and missing values are
/// errors, never silent drops.
fn parse_args(args: &[String]) -> Result<Cli, String> {
    let mut cli = Cli {
        budget_ms: DEFAULT_BUDGET_MS,
        ..Cli::default()
    };
    let mut iter = args.iter().peekable();
    while let Some(arg) = iter.next() {
        match arg.as_str() {
            "--main" | "--base" | "--signpost" => {
                let flag = arg.clone();
                let target = match arg.as_str() {
                    "--main" => &mut cli.main_paths,
                    "--base" => &mut cli.base_paths,
                    _ => &mut cli.signpost_paths,
                };
                let mut consumed = 0;
                while let Some(next) = iter.peek() {
                    if next.starts_with("--") {
                        break;
                    }
                    target.push(iter.next().unwrap().clone());
                    consumed += 1;
                }
                if consumed == 0 {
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
        let text =
            fs::read_to_string(path).map_err(|error| format!("cannot read {path}: {error}"))?;
        side.runs.push(analyze(&text, budget_ms));
    }
    Ok(side)
}

/// One `Duration (scrub)` measured line from an xcodebuild log excerpt:
/// the commit-handler signpost average and relative standard deviation.
#[derive(Default, Debug, PartialEq)]
struct SignpostRow {
    label: String,
    average_s: f64,
    rsd_percent: f64,
}

fn parse_signposts(label: &str, text: &str) -> Option<SignpostRow> {
    let line = text.lines().find(|line| line.contains("Duration (scrub)"))?;
    let number_after = |marker: &str| -> Option<f64> {
        let rest = line.split(marker).nth(1)?;
        let token: String = rest
            .trim_start()
            .chars()
            .take_while(|ch| ch.is_ascii_digit() || *ch == '.')
            .collect();
        token.parse().ok()
    };
    Some(SignpostRow {
        label: label.to_string(),
        average_s: number_after("average:")?,
        rsd_percent: number_after("relative standard deviation:")?,
    })
}

fn fmt_gap(value: f64) -> String {
    if value == 0.0 {
        "—".to_string()
    } else {
        format!("{value:.2}")
    }
}

fn report(main: &Side, base: &Side, signposts: &[SignpostRow], budget_ms: f64) -> String {
    let mut out = String::new();
    out.push_str("# Scrub baseline (#184, Tier 1): harness frame windows + signposts\n\n");
    out.push_str(&format!(
        "Runs: main {}, base {}. Frames over the {:.2} ms budget count as hitches. \
         Counting is warmup-inclusive (every event in each file). A frame window \
         is during-scrub when it falls between `scrub.begin` and the next \
         `scrub.commit` in the telemetry stream.\n\n",
        main.runs.len(),
        base.runs.len(),
        budget_ms
    ));

    let mut windows: Vec<String> = Vec::new();
    for side in [main, base] {
        for window in side.window_types() {
            if !windows.contains(&window) {
                windows.push(window);
            }
        }
    }
    windows.sort();

    out.push_str("## Hitch counts by window (pooled over runs)\n\n");
    out.push_str("| Window | main over / windows | main worst gap ms | base over / windows | base worst gap ms |\n");
    out.push_str("|---|---:|---:|---:|---:|\n");
    for window in &windows {
        let (m_over, m_wins) = main.window_total(window);
        let (b_over, b_wins) = base.window_total(window);
        out.push_str(&format!(
            "| {window} | {m_over} / {m_wins} | {} | {b_over} / {b_wins} | {} |\n",
            fmt_gap(main.worst_gap(window)),
            fmt_gap(base.worst_gap(window))
        ));
    }
    out.push('\n');

    out.push_str("## Hitch counts segmented by scrub state\n\n");
    out.push_str("| Window | Segment | main over / windows | base over / windows |\n");
    out.push_str("|---|---|---:|---:|\n");
    for window in &windows {
        for segment in ["duringScrub", "outsideScrub"] {
            let (m_over, m_wins) = main.window(window, segment);
            let (b_over, b_wins) = base.window(window, segment);
            out.push_str(&format!(
                "| {window} | {segment} | {m_over} / {m_wins} | {b_over} / {b_wins} |\n"
            ));
        }
    }
    out.push('\n');

    out.push_str("## Event tallies (pooled)\n\n");
    out.push_str("| Side | runs | scrub.begin | scrub.commit | voice ticks (store.write tick) | lookup.start | lookup.hit | lookup.miss |\n");
    out.push_str("|---|---:|---:|---:|---:|---:|---:|---:|\n");
    for (name, side) in [("main", main), ("base", base)] {
        out.push_str(&format!(
            "| {name} | {} | {} | {} | {} | {} | {} | {} |\n",
            side.runs.len(),
            side.runs.iter().map(|run| run.scrub_begins).sum::<usize>(),
            side.runs.iter().map(|run| run.scrub_commits).sum::<usize>(),
            side.runs.iter().map(|run| run.voice_ticks).sum::<usize>(),
            side.runs.iter().map(|run| run.lookup_starts).sum::<usize>(),
            side.runs.iter().map(|run| run.lookup_hits).sum::<usize>(),
            side.runs.iter().map(|run| run.lookup_misses).sum::<usize>()
        ));
    }
    out.push('\n');

    out.push_str("## Per-run frame windows\n\n");
    out.push_str("| Run | scrub windows over / total | tap windows over / total | commits | voice ticks |\n");
    out.push_str("|---|---:|---:|---:|---:|\n");
    for (name, side) in [("main", main), ("base", base)] {
        for (index, run) in side.runs.iter().enumerate() {
            let scrub = run
                .hitches
                .get("frame.scrub_window")
                .map(|segments| {
                    segments
                        .values()
                        .fold((0, 0), |acc, cell| (acc.0 + cell.0, acc.1 + cell.1))
                })
                .unwrap_or((0, 0));
            let tap = run
                .hitches
                .get("frame.tap_window")
                .map(|segments| {
                    segments
                        .values()
                        .fold((0, 0), |acc, cell| (acc.0 + cell.0, acc.1 + cell.1))
                })
                .unwrap_or((0, 0));
            out.push_str(&format!(
                "| {name}-{} | {} / {} | {} / {} | {} | {} |\n",
                index + 1,
                scrub.0,
                scrub.1,
                tap.0,
                tap.1,
                run.scrub_commits,
                run.voice_ticks
            ));
        }
    }
    out.push('\n');

    out.push_str("## Signpost rows (`Duration (scrub)`, commit-handler interval)\n\n");
    if signposts.is_empty() {
        out.push_str(
            "None supplied. Pass `--signpost <log-excerpt>` per run (the xcodebuild \
             log line with the measured `Duration (scrub)` row); signpost values \
             live in the xcresult/logs, not in telemetry.\n\n",
        );
    } else {
        out.push_str("| Label | average s | relative standard deviation |\n");
        out.push_str("|---|---:|---:|\n");
        for row in signposts {
            out.push_str(&format!(
                "| {} | {:.3} | {:.1}% |\n",
                row.label, row.average_s, row.rsd_percent
            ));
        }
        out.push('\n');
    }
    out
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
    if cli.main_paths.is_empty() || cli.base_paths.is_empty() {
        eprintln!("{USAGE}");
        return ExitCode::FAILURE;
    }
    let main = match load_side(&cli.main_paths, cli.budget_ms) {
        Ok(side) => side,
        Err(error) => {
            eprintln!("scrubbaseline: {error}");
            return ExitCode::FAILURE;
        }
    };
    let base = match load_side(&cli.base_paths, cli.budget_ms) {
        Ok(side) => side,
        Err(error) => {
            eprintln!("scrubbaseline: {error}");
            return ExitCode::FAILURE;
        }
    };
    let mut signposts = Vec::new();
    for path in &cli.signpost_paths {
        let text = match fs::read_to_string(path) {
            Ok(text) => text,
            Err(error) => {
                eprintln!("scrubbaseline: cannot read {path}: {error}");
                return ExitCode::FAILURE;
            }
        };
        if let Some(row) = parse_signposts(path, &text) {
            signposts.push(row);
        }
    }
    print!("{}", report(&main, &base, &signposts, cli.budget_ms));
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
        serde_json::json!({"t": 1.0, "iso": "", "session": "s", "event": name, "fields": fields})
            .to_string()
    }

    #[test]
    fn parse_args_consumes_all_following_paths_per_flag() {
        let args: Vec<String> = [
            "--main", "m1.jsonl", "m2.jsonl", "--base", "b1.jsonl", "--signpost", "s1.log",
        ]
        .iter()
        .map(|arg| arg.to_string())
        .collect();
        let cli = parse_args(&args).expect("multi-path parse");
        assert_eq!(cli.main_paths, vec!["m1.jsonl", "m2.jsonl"]);
        assert_eq!(cli.base_paths, vec!["b1.jsonl"]);
        assert_eq!(cli.signpost_paths, vec!["s1.log"]);
    }

    #[test]
    fn parse_args_rejects_unknown_bare_and_valueless_flags() {
        assert!(parse_args(&["--main".into(), "m.jsonl".into(), "--bogus".into()]).is_err());
        assert!(parse_args(&["m.jsonl".into()]).is_err());
        assert!(parse_args(&["--main".into()]).is_err());
        // A repeated flag still owes at least one path of its own.
        assert!(parse_args(&[
            "--main".into(),
            "a.jsonl".into(),
            "--main".into(),
            "--base".into(),
            "b.jsonl".into()
        ])
        .is_err());
        assert!(parse_args(&["--budget-ms".into()]).is_err());
        assert!(parse_args(&["--budget-ms".into(), "soon".into()]).is_err());
    }

    #[test]
    fn hitches_segment_by_scrub_state() {
        // The scrub window is emitted just after its commit (the shape
        // the frame monitor produces); it still belongs to that drag.
        let text = [
            event("frame.scrub_window", &[("gapsMs", "10,20")]),
            event("scrub.begin", &[("state", "speaking")]),
            event("frame.scrub_window", &[("gapsMs", "30,33,10")]),
            event("scrub.commit", &[("word", "3")]),
            event("frame.scrub_window", &[("gapsMs", "40")]),
            event("frame.tap_window", &[("longestGapMs", "50")]),
            event("store.write", &[("source", "tick")]),
            event("store.write", &[("source", "scrub")]),
        ]
        .join("\n");
        let run = analyze(&text, DEFAULT_BUDGET_MS);
        assert_eq!(run.hitches["frame.scrub_window"]["outsideScrub"], (1, 1));
        assert_eq!(run.hitches["frame.scrub_window"]["duringScrub"], (3, 2));
        assert_eq!(run.hitches["frame.tap_window"]["outsideScrub"], (1, 1));
        assert_eq!(run.worst_gap["frame.scrub_window"], 40.0);
        assert_eq!(run.scrub_begins, 1);
        assert_eq!(run.scrub_commits, 1);
        assert_eq!(run.voice_ticks, 1);
    }

    #[test]
    fn signpost_line_parses_average_and_rsd() {
        let text = "noise\nTest Case 'x' measured [Duration (scrub), s] average: 0.003, \
             relative standard deviation: 65.553%, values: [0.006]\n";
        let row = parse_signposts("main-1.log", text).expect("signpost row");
        assert_eq!(row.average_s, 0.003);
        assert_eq!(row.rsd_percent, 65.553);
        assert!(parse_signposts("empty.log", "nothing here\n").is_none());
    }

    #[test]
    fn unreadable_input_is_an_error_not_an_empty_run() {
        assert!(
            load_side(
                &["/nonexistent/scrubbaseline-run.jsonl".to_string()],
                DEFAULT_BUDGET_MS
            )
            .is_err()
        );
    }
}
