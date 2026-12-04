//! xctestbench: export XCTest performance metrics to a portable record, render
//! that record as an XCTest baseline, and report the gate.
//!
//! ```text
//! xctestbench export --metrics <json> --test <Class/test> --metric <id>
//!                    --fixture <name> --runner-image <id> --xcode <version>
//!                    [--runner-os <os>] [--architecture <arch>]
//!                    [--head-sha <sha>] [--run-id <id>]
//!                    [--destination <json>] --out <json>
//! xctestbench render --record <json> --project <ReadLater.xcodeproj>
//!                    --target <name> [--destination <json>]
//!                    [--max-percent-regression <percent>]
//!                    [--max-regression-seconds <seconds>]
//!                    [--max-relative-standard-deviation <percent>]
//! xctestbench report --current <json> [--baseline <json>] --outcome <value>
//!                    [--markdown <file>]
//! ```

mod args;
mod host;
mod model;
mod render;
mod report;
mod xcresult;

use std::fs;
use std::path::Path;
use std::process::ExitCode;

use args::Args;
use model::{Record, Runner, Samples, Threshold};
use serde::Serialize;
use serde::de::DeserializeOwned;

const DEFAULT_METRIC: &str = "com.apple.dt.XCTMetric_Clock.time.monotonic";
const DEFAULT_MAX_PERCENT_REGRESSION: f64 = 25.0;
const DEFAULT_MAX_REGRESSION_SECONDS: f64 = 0.01;
const DEFAULT_MAX_PERCENT_RELATIVE_STANDARD_DEVIATION: f64 = 25.0;

const USAGE: &str = "\
usage:
  xctestbench export --metrics <json> --test <Class/test> --metric <id>
                     --fixture <name> --runner-image <id> --xcode <version>
                     [--runner-os <os>] [--architecture <arch>]
                     [--head-sha <sha>] [--run-id <id>]
                     [--destination <json>] --out <json>
  xctestbench render --record <json> --project <ReadLater.xcodeproj>
                     --target <name> [--destination <json>]
                     [--max-percent-regression <percent>]
                     [--max-regression-seconds <seconds>]
                     [--max-relative-standard-deviation <percent>]
  xctestbench report --current <json> [--baseline <json>] --outcome <value>
                     [--markdown <file>]
";

fn main() -> ExitCode {
    let raw: Vec<String> = std::env::args().skip(1).collect();
    let Some((command, rest)) = raw.split_first() else {
        println!("{USAGE}");
        return ExitCode::FAILURE;
    };
    let outcome = match command.as_str() {
        "export" => command_export(rest),
        "render" => command_render(rest),
        "report" => command_report(rest),
        "--help" | "-h" | "help" => {
            println!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        other => Err(format!("unknown command {other}\n{USAGE}")),
    };
    match outcome {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("{message}");
            ExitCode::FAILURE
        }
    }
}

fn command_export(raw: &[String]) -> Result<(), String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(
        &[
            "metrics",
            "test",
            "metric",
            "fixture",
            "runner-image",
            "xcode",
            "runner-os",
            "architecture",
            "head-sha",
            "run-id",
            "destination",
            "out",
        ],
        &[],
    )?;

    let metrics: serde_json::Value = read_json(Path::new(args.required("metrics")?))?;
    let metric = args.value("metric").unwrap_or(DEFAULT_METRIC);
    let test = args.required("test")?;
    let values = xcresult::measurements(&metrics, test, metric)?;
    let samples = Samples::from_values(values)?;

    let destination = match args.value("destination") {
        Some(path) => read_json(Path::new(path))?,
        None => host::destination()?,
    };
    let record = Record {
        schema: 1,
        test: test.to_string(),
        metric: metric.to_string(),
        fixture: args.required("fixture")?.to_string(),
        samples,
        destination,
        runner: Runner {
            image: args.required("runner-image")?.to_string(),
            xcode: args.required("xcode")?.to_string(),
            os: args.value("runner-os").unwrap_or("macos").to_string(),
            architecture: args.value("architecture").unwrap_or("unknown").to_string(),
        },
        head_sha: args.value("head-sha").map(str::to_string),
        run_id: args.value("run-id").map(str::to_string),
        recorded_at: Some(chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true)),
        threshold: Some(Threshold {
            max_percent_regression: DEFAULT_MAX_PERCENT_REGRESSION,
            max_regression_seconds: DEFAULT_MAX_REGRESSION_SECONDS,
            max_percent_relative_standard_deviation:
                DEFAULT_MAX_PERCENT_RELATIVE_STANDARD_DEVIATION,
        }),
    };
    write_json(Path::new(args.required("out")?), &record)?;
    println!(
        "{} samples, mean {:.4} s, standard deviation {:.4} s",
        record.samples.count, record.samples.mean, record.samples.standard_deviation
    );
    Ok(())
}

fn command_render(raw: &[String]) -> Result<(), String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(
        &[
            "record",
            "project",
            "target",
            "destination",
            "max-percent-regression",
            "max-regression-seconds",
            "max-relative-standard-deviation",
        ],
        &[],
    )?;
    let record: Record = read_json(Path::new(args.required("record")?))?;
    let destination: model::Destination = match args.value("destination") {
        Some(path) => read_json(Path::new(path))?,
        None => record.destination.clone(),
    };
    let recorded = record.threshold.clone().unwrap_or(Threshold {
        max_percent_regression: DEFAULT_MAX_PERCENT_REGRESSION,
        max_regression_seconds: DEFAULT_MAX_REGRESSION_SECONDS,
        max_percent_relative_standard_deviation: DEFAULT_MAX_PERCENT_RELATIVE_STANDARD_DEVIATION,
    });
    let threshold = Threshold {
        max_percent_regression: args
            .f64_or("max-percent-regression", recorded.max_percent_regression)?,
        max_regression_seconds: args
            .f64_or("max-regression-seconds", recorded.max_regression_seconds)?,
        max_percent_relative_standard_deviation: args.f64_or(
            "max-relative-standard-deviation",
            recorded.max_percent_relative_standard_deviation,
        )?,
    };
    let path = render::render(
        &record,
        Path::new(args.required("project")?),
        args.required("target")?,
        &destination,
        &threshold,
    )?;
    println!("rendered {}", path.display());
    Ok(())
}

fn command_report(raw: &[String]) -> Result<(), String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(&["current", "baseline", "outcome", "markdown"], &[])?;
    let current: Record = read_json(Path::new(args.required("current")?))?;
    let baseline: Option<Record> = match args.value("baseline") {
        Some(path) if Path::new(path).exists() => Some(read_json(Path::new(path))?),
        _ => None,
    };
    let text = report::markdown(&current, baseline.as_ref(), args.required("outcome")?);
    if let Some(path) = args.value("markdown") {
        fs::write(path, &text).map_err(|error| format!("cannot write {path}: {error}"))?;
    }
    print!("{text}");
    Ok(())
}

fn read_json<T: DeserializeOwned>(path: &Path) -> Result<T, String> {
    let raw = fs::read_to_string(path)
        .map_err(|error| format!("cannot read {}: {error}", path.display()))?;
    serde_json::from_str(&raw).map_err(|error| format!("cannot parse {}: {error}", path.display()))
}

fn write_json<T: Serialize + ?Sized>(path: &Path, value: &T) -> Result<(), String> {
    if let Some(parent) = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
    {
        fs::create_dir_all(parent)
            .map_err(|error| format!("cannot create {}: {error}", parent.display()))?;
    }
    let mut raw = serde_json::to_string_pretty(value)
        .map_err(|error| format!("cannot encode JSON: {error}"))?;
    raw.push('\n');
    fs::write(path, raw).map_err(|error| format!("cannot write {}: {error}", path.display()))
}
