mod args;
mod baseline;
mod gate;
mod generate;
mod history;
mod host;
mod model;
mod regime;
mod render;
mod report;
mod xcresult;

use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::process::ExitCode;

use args::Args;
use history::History;
use model::{
    DEFAULT_MAX_PERCENT_REGRESSION, DEFAULT_MAX_PERCENT_RELATIVE_STANDARD_DEVIATION,
    DEFAULT_MAX_REGRESSION_SECONDS, Manifest, Record, Row, Runner, Samples, Threshold,
};
use regime::{Regime, record_key};
use serde::Serialize;
use serde::de::DeserializeOwned;

const USAGE: &str = "\
usage:
  benchmark export --metrics <json> --manifest <json> --runner-image <id>
                   --xcode <version> [--destination <json>] --summary <json>
                   [--runner-os <name>] [--architecture <name>]
                   [--head-sha <sha>] [--run-id <id>]
                   [--max-percent-regression <percent>]
                   [--max-regression-seconds <seconds>]
                   [--max-relative-standard-deviation <percent>] [--partial] --out <json>
  benchmark merge --manifest <json> --records <a.json,b.json> --out <json>
  benchmark render --record <json> --manifest <json>
                   --project <ReadLater.xcodeproj> --target <name>
                   [--destination <json>]
                   [--max-percent-regression <percent>]
                   [--max-regression-seconds <seconds>]
                   [--max-relative-standard-deviation <percent>]
  benchmark report --current <json> [--baseline <json>] --outcome <value>
                   [--classification <json>] [--retry-classification <json>]
                   [--journey-classification <json>]
                   [--journey-retry-classification <json>]
                   [--markdown <file>]
  benchmark aggregate --records <a.json,b.json,c.json> --out <json>
  benchmark classify --current <json> --baseline <json> --out <json>
  benchmark baseline --records <a.json,b.json> --current <json>
                   --out-baseline <json> --out-classification <json>
  benchmark history --record <json> [--history <json>] [--latest <json>]
                    --out <json>
  benchmark generate --manifest <json> --out <swift> [--classes <Class,Class>] [--check]";

fn main() -> ExitCode {
    let raw: Vec<String> = std::env::args().skip(1).collect();
    let Some((command, rest)) = raw.split_first() else {
        eprintln!("{USAGE}");
        return ExitCode::FAILURE;
    };
    let outcome = match command.as_str() {
        "export" => command_export(rest),
        "render" => command_render(rest),
        "report" => command_report(rest),
        "aggregate" => command_aggregate(rest),
        "merge" => command_merge(rest),
        "classify" => command_classify(rest),
        "baseline" => command_baseline(rest),
        "history" => command_history(rest),
        "generate" => command_generate(rest),
        "-h" | "--help" | "help" => {
            println!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        other => Err(format!("unknown command {other}\n{USAGE}")),
    };
    match outcome {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("benchmark: {error}");
            ExitCode::FAILURE
        }
    }
}

fn command_export(raw: &[String]) -> Result<(), String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(
        &[
            "metrics",
            "manifest",
            "runner-image",
            "xcode",
            "runner-os",
            "architecture",
            "head-sha",
            "run-id",
            "destination",
            "summary",
            "max-percent-regression",
            "max-regression-seconds",
            "max-relative-standard-deviation",
            "out",
        ],
        &["partial"],
    )?;

    let metrics: serde_json::Value = read_json(Path::new(args.required("metrics")?))?;
    let manifest: Manifest = read_json(Path::new(args.required("manifest")?))?;
    if manifest.rows.is_empty() {
        return Err("the manifest has no rows".to_string());
    }

    let summary: serde_json::Value = read_json(Path::new(args.required("summary")?))?;
    let failed_tests = xcresult::failed_tests(&summary);
    let partial = args.flag("partial");

    let mut rows = Vec::with_capacity(manifest.rows.len());
    for row in &manifest.rows {
        let measurement = if partial {
            let Some(measurement) =
                xcresult::measurements_if_present(&metrics, &row.test, &row.metric, &failed_tests)?
            else {
                continue;
            };
            measurement
        } else {
            xcresult::measurements_excluding(&metrics, &row.test, &row.metric, &failed_tests)?
        };
        rows.push(Row {
            test: row.test.clone(),
            metric: measurement.identifier,
            arm: row.arm.clone(),
            fixture: row.fixture.clone(),
            gated: row.gated,
            samples: Samples::from_values(measurement.values)?,
        });
    }
    if rows.is_empty() {
        return Err("no manifest row produced a measurement".to_string());
    }

    let destination = match args.value("destination") {
        Some(path) => read_json(Path::new(path))?,
        None => host::destination()?,
    };
    let runner = Runner {
        image: args.required("runner-image")?.to_string(),
        xcode: args.required("xcode")?.to_string(),
        os: args.value("runner-os").unwrap_or("macos").to_string(),
        architecture: args.value("architecture").unwrap_or("unknown").to_string(),
    };
    let regime = Regime::for_record(&manifest, &runner, &destination);
    let head_sha = args.value("head-sha").map(str::to_string);
    let run_id = args.value("run-id").map(str::to_string);
    let key = match (head_sha.as_deref(), run_id.as_deref()) {
        (Some(head_sha), Some(run_id)) => Some(record_key(head_sha, run_id)?),
        _ => None,
    };
    let record = Record {
        schema: 3,
        benchmark: manifest.benchmark,
        configuration: manifest.configuration,
        rows,
        destination,
        runner,
        head_sha,
        run_id,
        recorded_at: Some(chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true)),
        regime_version: Some(regime.version()),
        key,
        threshold: Some(Threshold {
            max_percent_regression: args
                .f64_or("max-percent-regression", DEFAULT_MAX_PERCENT_REGRESSION)?,
            max_regression_seconds: args
                .f64_or("max-regression-seconds", DEFAULT_MAX_REGRESSION_SECONDS)?,
            max_percent_relative_standard_deviation: args.f64_or(
                "max-relative-standard-deviation",
                DEFAULT_MAX_PERCENT_RELATIVE_STANDARD_DEVIATION,
            )?,
        }),
        baseline_records: None,
        median_baseline: None,
    };
    write_json(Path::new(args.required("out")?), &record)?;
    println!(
        "{} rows over {} fixtures, {} gated",
        record.rows.len(),
        record.rows.iter().filter(|row| row.is_aggregate()).count(),
        record.gated_rows().count(),
    );
    Ok(())
}

fn command_render(raw: &[String]) -> Result<(), String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(
        &[
            "record",
            "manifest",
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
    if !record.has_gated_rows() {
        return Err("the record has no gated rows to render".to_string());
    }
    let manifest: Manifest = read_json(Path::new(args.required("manifest")?))?;
    render::ensure_gated_rows(&record, &manifest)?;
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
    args.reject_unknown(
        &[
            "current",
            "baseline",
            "outcome",
            "classification",
            "retry-classification",
            "journey-classification",
            "journey-retry-classification",
            "markdown",
        ],
        &[],
    )?;
    let current: Record = read_json(Path::new(args.required("current")?))?;
    let baseline: Option<Record> = match args.value("baseline") {
        Some(path) if Path::new(path).exists() => Some(read_json(Path::new(path))?),
        _ => None,
    };
    let journey_classification: Option<baseline::JourneyClassification> =
        read_optional(args.value("journey-classification"))?;
    let journey_retry_classification: Option<baseline::JourneyClassification> =
        read_optional(args.value("journey-retry-classification"))?;
    let text = if journey_classification.is_some() || journey_retry_classification.is_some() {
        report::markdown_journey(
            &current,
            baseline.as_ref(),
            journey_classification.as_ref(),
            journey_retry_classification.as_ref(),
            args.required("outcome")?,
        )
    } else {
        let classification = read_optional(args.value("classification"))?;
        let retry_classification = read_optional(args.value("retry-classification"))?;
        report::markdown_with(
            &current,
            baseline.as_ref(),
            classification.as_ref(),
            retry_classification.as_ref(),
            args.required("outcome")?,
        )
    };
    if let Some(path) = args.value("markdown") {
        fs::write(path, &text).map_err(|error| format!("cannot write {path}: {error}"))?;
    }
    print!("{text}");
    Ok(())
}

fn read_optional<T: DeserializeOwned>(path: Option<&str>) -> Result<Option<T>, String> {
    match path {
        Some(path) if Path::new(path).exists() => Ok(Some(read_json(Path::new(path))?)),
        _ => Ok(None),
    }
}

fn command_aggregate(raw: &[String]) -> Result<(), String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(&["records", "out"], &[])?;
    let paths: Vec<&str> = args
        .required("records")?
        .split(',')
        .map(str::trim)
        .filter(|path| !path.is_empty())
        .collect();
    if paths.is_empty() {
        return Err("aggregate needs at least one --records path".to_string());
    }
    let mut records = Vec::with_capacity(paths.len());
    for path in paths {
        records.push(read_json::<Record>(Path::new(path))?);
    }
    let aggregate = gate::aggregate(&records)?;
    write_json(Path::new(args.required("out")?), &aggregate)?;
    println!("aggregated {} record(s)", records.len());
    Ok(())
}

fn command_merge(raw: &[String]) -> Result<(), String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(&["manifest", "records", "out"], &[])?;
    let manifest: Manifest = read_json(Path::new(args.required("manifest")?))?;
    if manifest.rows.is_empty() {
        return Err("the manifest has no rows".to_string());
    }
    let paths: Vec<&str> = args
        .required("records")?
        .split(',')
        .map(str::trim)
        .filter(|path| !path.is_empty())
        .collect();
    if paths.is_empty() {
        return Err("merge needs at least one --records path".to_string());
    }
    let mut records = Vec::with_capacity(paths.len());
    for path in &paths {
        records.push(read_json::<Record>(Path::new(path))?);
    }
    let first = &records[0];
    let mut canonical = first.clone();
    canonical.rows.clear();
    canonical.recorded_at = None;
    for (index, record) in records.iter().enumerate().skip(1) {
        let mut other = record.clone();
        other.rows.clear();
        other.recorded_at = None;
        if other != canonical {
            return Err(format!(
                "merged record {} does not match the metadata of {}",
                paths[index], paths[0]
            ));
        }
    }

    let mut by_key: BTreeMap<(String, String, String), Row> = BTreeMap::new();
    for record in &records {
        for row in &record.rows {
            let key = (row.test.clone(), row.arm.clone(), row.fixture.clone());
            if by_key.insert(key.clone(), row.clone()).is_some() {
                return Err(format!(
                    "merged records contain duplicate row {} / {} / {}",
                    row.test, row.arm, row.fixture
                ));
            }
        }
    }
    let mut rows = Vec::with_capacity(manifest.rows.len());
    for expected in &manifest.rows {
        let key = (
            expected.test.clone(),
            expected.arm.clone(),
            expected.fixture.clone(),
        );
        let row = by_key.remove(&key).ok_or_else(|| {
            format!(
                "merged records are missing row {} / {} / {}",
                expected.test, expected.arm, expected.fixture
            )
        })?;
        rows.push(row);
    }
    if let Some(((test, arm, fixture), _)) = by_key.into_iter().next() {
        return Err(format!(
            "merged records contain a row not in the manifest: {test} / {arm} / {fixture}"
        ));
    }

    let mut merged = first.clone();
    merged.rows = rows;
    merged.recorded_at = records
        .iter()
        .filter_map(|record| record.recorded_at.as_ref())
        .max()
        .cloned();
    write_json(Path::new(args.required("out")?), &merged)?;
    println!(
        "merged {} record(s) into {} rows",
        records.len(),
        merged.rows.len()
    );
    Ok(())
}

fn command_classify(raw: &[String]) -> Result<(), String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(&["current", "baseline", "out"], &[])?;
    let current: Record = read_json(Path::new(args.required("current")?))?;
    let baseline: Record = read_json(Path::new(args.required("baseline")?))?;
    let classification = gate::classify(&current, &baseline);
    write_json(Path::new(args.required("out")?), &classification)?;
    println!(
        "{}: {}",
        classification.kind_label(),
        classification.summary
    );
    for finding in &classification.findings {
        println!("- {}: {}", finding.test, finding.detail);
    }
    Ok(())
}

fn command_baseline(raw: &[String]) -> Result<(), String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(
        &["records", "current", "out-baseline", "out-classification"],
        &[],
    )?;
    let paths: Vec<&str> = args
        .required("records")?
        .split(',')
        .map(str::trim)
        .filter(|path| !path.is_empty())
        .collect();
    let mut records = Vec::with_capacity(paths.len());
    for path in paths {
        records.push(read_json::<Record>(Path::new(path))?);
    }
    let current: Record = read_json(Path::new(args.required("current")?))?;
    let output = baseline::build(&records, &current)?;
    write_json(Path::new(args.required("out-baseline")?), &output.record)?;
    write_json(
        Path::new(args.required("out-classification")?),
        &output.classification,
    )?;
    print!("{}", baseline::report(&output));
    Ok(())
}

fn command_history(raw: &[String]) -> Result<(), String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(&["record", "history", "latest", "out"], &[])?;
    let record: Record = read_json(Path::new(args.required("record")?))?;

    let mut history = match args.value("history") {
        Some(path) if Path::new(path).exists() => {
            let text =
                fs::read_to_string(path).map_err(|error| format!("cannot read {path}: {error}"))?;
            History::parse(&text, &record.benchmark)?
        }
        _ => History::empty(&record.benchmark),
    };
    if history.records.is_empty()
        && let Some(path) = args.value("latest")
        && Path::new(path).exists()
    {
        let latest: Record = read_json(Path::new(path))?;
        history.add(&latest)?;
    }
    history.add(&record)?;
    write_json(Path::new(args.required("out")?), &history)?;
    println!(
        "{} record(s), newest {}",
        history.records.len(),
        history.records[0].key
    );
    Ok(())
}

fn command_generate(raw: &[String]) -> Result<(), String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(&["manifest", "out", "classes"], &["check"])?;
    let manifest_path = args.required("manifest")?;
    let manifest: Manifest = read_json(Path::new(manifest_path))?;
    let classes: Option<Vec<String>> = args
        .value("classes")
        .map(|raw| {
            raw.split(',')
                .map(str::trim)
                .filter(|name| !name.is_empty())
                .map(str::to_string)
                .collect::<Vec<_>>()
        })
        .filter(|names| !names.is_empty());
    let text = generate::source(&manifest, manifest_path, classes.as_deref())?;
    let out = Path::new(args.required("out")?);
    if args.flag("check") {
        let current = fs::read_to_string(out)
            .map_err(|error| format!("cannot read {}: {error}", out.display()))?;
        if current != text {
            return Err(format!(
                "{} is stale; run benchmark generate",
                out.display()
            ));
        }
        return Ok(());
    }
    if let Some(parent) = out.parent().filter(|parent| !parent.as_os_str().is_empty()) {
        fs::create_dir_all(parent)
            .map_err(|error| format!("cannot create {}: {error}", parent.display()))?;
    }
    fs::write(out, &text).map_err(|error| format!("cannot write {}: {error}", out.display()))?;
    println!("{}", out.display());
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
