//! #184 scrub-baseline analysis (single-side, harness outputs only).
//!
//! Reads one set of current-run telemetry artifacts (files or
//! directories of `*.jsonl`) and reports, per frame-window type, the
//! two hitch metrics: dropped frames per window (median headline,
//! mean, worst window) and the worst single gap. Windows/total-frames/
//! dropped-% are context only. Counting is warmup-inclusive: every
//! window event in every input file.
//!
//! A dropped frame is a recorded frame gap over the budget
//! (`--budget-ms`, default 16.68). Windows that carry only a longest
//! gap contribute one dropped frame when that gap is over budget,
//! matching the harness frame-counter convention. Historical
//! comparison against a recorded baseline belongs to the benchmark
//! N=20 window once hitch rows are promoted into records; this tool
//! measures current runs only.

use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

const DEFAULT_BUDGET_MS: f64 = 16.68;
const USAGE: &str = "usage: scrubbaseline [--budget-ms N] <telemetry.jsonl-or-dir>... \
     (positional paths only; directories are read recursively for *.jsonl)";

#[derive(Default, Debug)]
struct WindowStats {
    dropped_per_window: Vec<u64>,
    worst_gap_ms: f64,
    total_frames: u64,
}

impl WindowStats {
    fn dropped_total(&self) -> u64 {
        self.dropped_per_window.iter().sum()
    }

    fn median(&self) -> f64 {
        let values = &self.dropped_per_window;
        if values.is_empty() {
            return 0.0;
        }
        let mut sorted = values.clone();
        sorted.sort_unstable();
        let mid = sorted.len() / 2;
        if sorted.len() % 2 == 1 {
            sorted[mid] as f64
        } else {
            (sorted[mid - 1] as f64 + sorted[mid] as f64) / 2.0
        }
    }

    fn mean(&self) -> f64 {
        if self.dropped_per_window.is_empty() {
            return 0.0;
        }
        self.dropped_total() as f64 / self.dropped_per_window.len() as f64
    }

    fn worst_window(&self) -> u64 {
        self.dropped_per_window.iter().copied().max().unwrap_or(0)
    }
}

fn fmt_median(value: f64) -> String {
    if value.fract() == 0.0 {
        format!("{}", value as i64)
    } else {
        format!("{value:.1}")
    }
}

/// One frame-window event -> (dropped frames, frames counted, worst gap ms).
fn window_sample(event: &serde_json::Value, budget_ms: f64) -> Option<(u64, u64, f64)> {
    let fields = event.get("fields")?;
    let frames_field = fields
        .get("frames")
        .and_then(|v| v.as_str())
        .and_then(|v| v.parse::<u64>().ok());
    if let Some(gaps) = fields.get("gapsMs").and_then(|v| v.as_str()) {
        let parsed: Vec<f64> = gaps
            .split(',')
            .filter_map(|gap| gap.trim().parse::<f64>().ok())
            .collect();
        let dropped = parsed.iter().filter(|gap| **gap > budget_ms).count() as u64;
        let worst = parsed.iter().copied().fold(0.0, f64::max);
        let frames = frames_field.unwrap_or(parsed.len() as u64);
        return Some((dropped, frames, worst));
    }
    let longest = fields
        .get("longestGapMs")
        .and_then(|v| v.as_str())
        .and_then(|v| v.parse::<f64>().ok())
        .unwrap_or(0.0);
    Some((
        u64::from(longest > budget_ms),
        frames_field.unwrap_or(0),
        longest,
    ))
}

fn analyze(text: &str, budget_ms: f64) -> BTreeMap<String, WindowStats> {
    let mut windows: BTreeMap<String, WindowStats> = BTreeMap::new();
    for line in text.lines() {
        let Ok(event) = serde_json::from_str::<serde_json::Value>(line) else {
            continue;
        };
        let Some(name) = event.get("event").and_then(|v| v.as_str()) else {
            continue;
        };
        if !(name.starts_with("frame.") && name.ends_with("_window")) {
            continue;
        }
        let Some((dropped, frames, worst_gap)) = window_sample(&event, budget_ms) else {
            continue;
        };
        let stats = windows.entry(name.to_string()).or_default();
        stats.dropped_per_window.push(dropped);
        stats.total_frames += frames;
        if worst_gap > stats.worst_gap_ms {
            stats.worst_gap_ms = worst_gap;
        }
    }
    windows
}

#[derive(Default, Debug, PartialEq)]
struct Cli {
    inputs: Vec<String>,
    budget_ms: f64,
    help: bool,
}

/// Parses argv (without program name). Positional paths are files or
/// directories; `--budget-ms` takes one value. Unknown flags and
/// missing values are errors, never silent drops.
fn parse_args(args: &[String]) -> Result<Cli, String> {
    let mut cli = Cli {
        budget_ms: DEFAULT_BUDGET_MS,
        ..Cli::default()
    };
    let mut iter = args.iter();
    while let Some(arg) = iter.next() {
        match arg.as_str() {
            "--budget-ms" => {
                let value = iter
                    .next()
                    .ok_or_else(|| "--budget-ms needs a value".to_string())?;
                cli.budget_ms = value
                    .parse()
                    .map_err(|_| format!("--budget-ms value {value} is not a number"))?;
            }
            "-h" | "--help" => cli.help = true,
            other if other.starts_with("--") => {
                return Err(format!("unknown argument {other}"));
            }
            path => cli.inputs.push(path.to_string()),
        }
    }
    Ok(cli)
}

/// Expands one input (file or directory) to telemetry files. A
/// directory contributes every `*.jsonl` under it, sorted. Unreadable
/// paths are errors.
fn expand_input(path: &str) -> Result<Vec<PathBuf>, String> {
    let root = Path::new(path);
    if root.is_dir() {
        let mut found = Vec::new();
        collect_jsonl(root, &mut found)
            .map_err(|error| format!("cannot read directory {path}: {error}"))?;
        found.sort();
        Ok(found)
    } else if root.is_file() {
        Ok(vec![root.to_path_buf()])
    } else {
        Err(format!("cannot read {path}: no such file or directory"))
    }
}

fn collect_jsonl(dir: &Path, out: &mut Vec<PathBuf>) -> std::io::Result<()> {
    for entry in fs::read_dir(dir)? {
        let path = entry?.path();
        if path.is_dir() {
            collect_jsonl(&path, out)?;
        } else if path.extension().and_then(|ext| ext.to_str()) == Some("jsonl") {
            out.push(path);
        }
    }
    Ok(())
}

fn load(inputs: &[String], budget_ms: f64) -> Result<BTreeMap<String, WindowStats>, String> {
    let mut files = Vec::new();
    for input in inputs {
        files.extend(expand_input(input)?);
    }
    if files.is_empty() {
        return Err("no telemetry files in inputs".to_string());
    }
    let mut merged: BTreeMap<String, WindowStats> = BTreeMap::new();
    for file in &files {
        let text = fs::read_to_string(file)
            .map_err(|error| format!("cannot read {}: {error}", file.display()))?;
        for (name, stats) in analyze(&text, budget_ms) {
            let slot = merged.entry(name).or_default();
            slot.dropped_per_window.extend(stats.dropped_per_window);
            slot.total_frames += stats.total_frames;
            if stats.worst_gap_ms > slot.worst_gap_ms {
                slot.worst_gap_ms = stats.worst_gap_ms;
            }
        }
    }
    Ok(merged)
}

fn report(windows: &BTreeMap<String, WindowStats>, files: usize, budget_ms: f64) -> String {
    let mut out = String::new();
    out.push_str("# Scrub baseline (#184): frame-window hitch metrics (current runs)\n\n");
    out.push_str(&format!(
        "Inputs: {files} telemetry file(s). A dropped frame is a frame gap over \
         the {:.2} ms budget. Counting is warmup-inclusive. Absolute tiers in \
         docs/benchmark.md are an interpretation guide only, not thresholds.\n\n",
        budget_ms
    ));
    out.push_str(
        "| Window | dropped/window median | dropped/window mean | worst window (dropped) | \
         worst gap ms | windows | total frames | dropped % |\n",
    );
    out.push_str("|---|---:|---:|---:|---:|---:|---:|---:|\n");

    // Scrub window first when present; the rest in name order.
    let mut order: Vec<&String> = windows.keys().collect();
    order.sort_by_key(|name| (name.as_str() != "frame.scrub_window", name.as_str()));
    for name in order {
        let stats = &windows[name];
        let windows_count = stats.dropped_per_window.len();
        let dropped_pct = if stats.total_frames > 0 {
            format!("{:.2}", 100.0 * stats.dropped_total() as f64 / stats.total_frames as f64)
        } else {
            "—".to_string()
        };
        out.push_str(&format!(
            "| {name} | {} | {:.2} | {} | {:.2} | {windows_count} | {} | {dropped_pct} |\n",
            fmt_median(stats.median()),
            stats.mean(),
            stats.worst_window(),
            stats.worst_gap_ms,
            stats.total_frames
        ));
    }
    out.push('\n');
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
    if cli.inputs.is_empty() {
        eprintln!("{USAGE}");
        return ExitCode::FAILURE;
    }
    // Count expanded files for the header without reading twice.
    let mut file_count = 0;
    for input in &cli.inputs {
        match expand_input(input) {
            Ok(files) => file_count += files.len(),
            Err(error) => {
                eprintln!("scrubbaseline: {error}");
                return ExitCode::FAILURE;
            }
        }
    }
    let windows = match load(&cli.inputs, cli.budget_ms) {
        Ok(windows) => windows,
        Err(error) => {
            eprintln!("scrubbaseline: {error}");
            return ExitCode::FAILURE;
        }
    };
    print!("{}", report(&windows, file_count, cli.budget_ms));
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn event(name: &str, fields: &[(&str, &str)]) -> String {
        let fields: serde_json::Map<String, serde_json::Value> = fields
            .iter()
            .map(|(key, value)| (key.to_string(), serde_json::Value::String(value.to_string())))
            .collect();
        serde_json::json!({"t": 1.0, "iso": "", "session": "s", "event": name, "fields": fields})
            .to_string()
    }

    /// Known sample, hand-computed: scrub windows carry dropped counts
    /// [1, 2, 0] over budgets, so median 1, mean 1.00, worst window 2,
    /// worst gap 50 ms, total frames 2+3+1=6, dropped 3 -> 50.00%.
    fn sample() -> String {
        [
            event("frame.scrub_window", &[("gapsMs", "10,20"), ("frames", "2")]),
            event("scrub.begin", &[("state", "speaking")]),
            event("scrub.commit", &[("word", "3")]),
            event("frame.scrub_window", &[("gapsMs", "40,50,10"), ("frames", "3")]),
            event("frame.scrub_window", &[("gapsMs", "10"), ("frames", "1")]),
            event("frame.tap_window", &[("longestGapMs", "50"), ("frames", "4")]),
        ]
        .join("\n")
    }

    #[test]
    fn single_side_metrics_on_known_sample() {
        let windows = analyze(&sample(), DEFAULT_BUDGET_MS);
        let scrub = &windows["frame.scrub_window"];
        assert_eq!(scrub.dropped_per_window.len(), 3);
        assert_eq!(fmt_median(scrub.median()), "1");
        assert_eq!(format!("{:.2}", scrub.mean()), "1.00");
        assert_eq!(scrub.worst_window(), 2);
        assert_eq!(scrub.worst_gap_ms, 50.0);
        assert_eq!(scrub.total_frames, 6);
        assert_eq!(scrub.dropped_total(), 3);
        let tap = &windows["frame.tap_window"];
        assert_eq!(tap.dropped_per_window, vec![1]);
        assert_eq!(tap.worst_gap_ms, 50.0);
    }

    #[test]
    fn reference_shape_matches_scrub_main_1() {
        // Synthetic stand-in with the scrub-main-1 shape (run
        // 48932822731 artifact): 52 windows, 15 dropped frames total.
        // Expected: median 0, mean 0.29 (15/52), worst gap 33.33 ms.
        let mut lines = Vec::new();
        for index in 0..52 {
            let gaps = if index < 15 { "33.33,10" } else { "16.67,10" };
            lines.push(event(
                "frame.scrub_window",
                &[("gapsMs", gaps), ("frames", "2")],
            ));
        }
        let windows = analyze(&lines.join("\n"), DEFAULT_BUDGET_MS);
        let scrub = &windows["frame.scrub_window"];
        assert_eq!(scrub.dropped_per_window.len(), 52);
        assert_eq!(fmt_median(scrub.median()), "0");
        assert_eq!(format!("{:.2}", scrub.mean()), "0.29");
        assert_eq!(scrub.worst_gap_ms, 33.33);
    }

    #[test]
    fn parse_args_positional_multi_file_and_hard_failures() {
        let cli = parse_args(&["a.jsonl".into(), "b.jsonl".into(), "dir".into()])
            .expect("positional parse");
        assert_eq!(cli.inputs, vec!["a.jsonl", "b.jsonl", "dir"]);
        assert!(parse_args(&["--bogus".into()]).is_err());
        assert!(parse_args(&["--budget-ms".into()]).is_err());
        assert!(parse_args(&["--budget-ms".into(), "soon".into()]).is_err());
    }

    #[test]
    fn directory_inputs_expand_and_missing_paths_fail() {
        let dir = std::env::temp_dir().join(format!("scrubbaseline-test-{}", std::process::id()));
        fs::create_dir_all(&dir).expect("temp dir");
        let file = dir.join("run.jsonl");
        fs::write(&file, sample()).expect("write sample");
        let windows = load(&[dir.to_string_lossy().into_owned()], DEFAULT_BUDGET_MS)
            .expect("directory load");
        assert_eq!(windows["frame.scrub_window"].dropped_per_window.len(), 3);
        let _ = fs::remove_dir_all(&dir);
        assert!(load(
            &["/nonexistent/scrubbaseline-run.jsonl".to_string()],
            DEFAULT_BUDGET_MS
        )
        .is_err());
        let _ = std::io::stdout().flush();
    }
}
