//! telemetrybench: the only code that reads the baseline or judges a result.
//!
//! ```text
//! telemetrybench run     --app <ReadLater.app> --mode launch|interactions [--text <file>]
//!                        --samples N --warmups N --telemetry <dir> --timeout S
//! telemetrybench result  --probe <jsonl> [--interactions <dir>] [--launch <dir>]
//!                        --runner-image <id> --head-sha <sha> [--json] [--out <file>]
//! telemetrybench compare --current <json> [--baseline <json>] [--accepted <json>]
//!                        --mode gate|record [--markdown <file>] [--summary <file>]
//!                        [--latest-out <file>]
//!                        [--result-out <file>] [--force] [--override-key <key>]
//! telemetrybench verify  --result <json> [--latest <json>] [--override <json>]
//!                        [--interactions <dir>] --head-sha <sha> [--allow-accept]
//! telemetrybench accept  --result <json> --accepted-by <login> --reason <text>
//!                        --run <url> --out <file>
//! telemetrybench override --result <json> --run-id <id> --run-url <url>
//!                        --reason <text> --actor <login> --out <file>
//! telemetrybench schema  [--out <file>]
//! ```

mod accept;
mod args;
mod compare;
mod events;
mod fingerprint;
mod force;
mod result;
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
mod run;
mod schema;
mod stats;
mod verify;

use std::path::PathBuf;
use std::process::ExitCode;

use args::Args;
use compare::{Mode, Status};
use result::{Config, ResultInputs, RunInfo, Runner};

const USAGE: &str = "\
usage:
  telemetrybench run --app <ReadLater.app> --mode launch|interactions [--text <file>]
                     [--samples N] [--warmups N] --telemetry <dir> [--timeout S]
  telemetrybench result --probe <jsonl> [--interactions <dir>] [--launch <dir>]
                     --runner-image <id> --head-sha <sha> [--json] [--out <file>]
  telemetrybench compare --current <json> [--baseline <json>] [--accepted <json>]
                     [--mode gate|record] [--markdown <file>] [--summary <file>]
                     [--latest-out <file>] [--result-out <file>] [--force]
                     [--override-key <key>]
  telemetrybench verify --result <json> [--latest <json>] [--override <json>]
                     --head-sha <sha> [--allow-accept]
  telemetrybench accept --result <json> --accepted-by <login> --reason <text>
                     --run <url> --out <file>
  telemetrybench override --result <json> --run-id <id> --run-url <url>
                     --reason <text> --actor <login> --out <file>
  telemetrybench schema [--out <file>]
";

fn main() -> ExitCode {
    let raw: Vec<String> = std::env::args().skip(1).collect();
    let Some((command, rest)) = raw.split_first() else {
        println!("{USAGE}");
        return ExitCode::FAILURE;
    };
    let outcome = match command.as_str() {
        "run" => command_run(rest),
        "result" => command_result(rest),
        "compare" => command_compare(rest),
        "verify" => command_verify(rest),
        "accept" => command_accept(rest),
        "override" => command_override(rest),
        "schema" => command_schema(rest),
        "--help" | "-h" | "help" => {
            println!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        other => Err(format!("unknown command {other}\n{USAGE}")),
    };
    match outcome {
        Ok(code) => ExitCode::from(code),
        Err(message) => {
            eprintln!("{message}");
            ExitCode::FAILURE
        }
    }
}

fn command_run(raw: &[String]) -> Result<u8, String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(
        &[
            "app",
            "mode",
            "text",
            "samples",
            "warmups",
            "telemetry",
            "timeout",
        ],
        &[],
    )?;
    let mode = match args.required("mode")? {
        "launch" => run::Mode::Launch,
        "interactions" => run::Mode::Interactions,
        other => {
            return Err(format!(
                "--mode must be launch or interactions, got {other}"
            ));
        }
    };
    let default_samples = if mode == run::Mode::Launch { 10 } else { 20 };
    let default_warmups = if mode == run::Mode::Launch { 2 } else { 3 };
    let inputs = run::Inputs {
        app: PathBuf::from(args.required("app")?),
        mode,
        text: args.value("text").map(PathBuf::from),
        samples: args.usize_or("samples", default_samples)?,
        warmups: args.usize_or("warmups", default_warmups)?,
        telemetry: PathBuf::from(args.required("telemetry")?),
        timeout_seconds: args
            .usize_or("timeout", if mode == run::Mode::Launch { 30 } else { 600 })?
            as u64,
    };
    run::run(&inputs)?;
    println!(
        "collected {:?} telemetry in {}",
        mode,
        inputs.telemetry.display()
    );
    Ok(0)
}

fn command_result(raw: &[String]) -> Result<u8, String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(
        &[
            "probe",
            "interactions",
            "launch",
            "runner-image",
            "runner-label",
            "head-sha",
            "corpus",
            "interaction-text",
            "voice",
            "stage-samples",
            "stage-warmups",
            "interaction-samples",
            "interaction-warmups",
            "launch-samples",
            "launch-warmups",
            "out",
            "run-id",
            "run-attempt",
            "run-url",
            "os",
            "arch",
            "hw-model",
            "xcode",
            "repo-root",
        ],
        &["json"],
    )?;
    let defaults = Config::default();
    let corpus = args.list_or("corpus", &result::CORPUS);
    if args.value("corpus").is_some() && corpus.is_empty() {
        return Err("--corpus must not be empty".to_string());
    }
    let config = Config {
        corpus,
        interaction_text: args
            .value("interaction-text")
            .unwrap_or(&defaults.interaction_text)
            .to_string(),
        stage_samples: args.usize_or("stage-samples", defaults.stage_samples)?,
        stage_warmups: args.usize_or("stage-warmups", defaults.stage_warmups)?,
        interaction_samples: args.usize_or("interaction-samples", defaults.interaction_samples)?,
        interaction_warmups: args.usize_or("interaction-warmups", defaults.interaction_warmups)?,
        launch_samples: args.usize_or("launch-samples", defaults.launch_samples)?,
        launch_warmups: args.usize_or("launch-warmups", defaults.launch_warmups)?,
        ..defaults
    };

    let run_id = args
        .value("run-id")
        .map(str::parse)
        .transpose()
        .map_err(|_| "--run-id must be an integer")?
        .or_else(|| env_number("GITHUB_RUN_ID"))
        .unwrap_or(0);
    let run_attempt = args
        .value("run-attempt")
        .map(str::parse)
        .transpose()
        .map_err(|_| "--run-attempt must be an integer")?
        .or_else(|| {
            std::env::var("GITHUB_RUN_ATTEMPT")
                .ok()
                .and_then(|value| value.parse().ok())
        })
        .unwrap_or(0);
    let run_url = args
        .value("run-url")
        .map(str::to_string)
        .or_else(default_run_url)
        .unwrap_or_default();

    let runner = Runner {
        label: args.value("runner-label").unwrap_or("macos-15").to_string(),
        image: args.required("runner-image")?.to_string(),
        os: args.value("os").unwrap_or("unknown").to_string(),
        arch: args.value("arch").unwrap_or("unknown").to_string(),
        hw_model: args
            .value("hw-model")
            .map(str::to_string)
            .or_else(detect_hw_model)
            .unwrap_or_else(|| "unknown".to_string()),
        xcode: args
            .value("xcode")
            .map(str::to_string)
            .or_else(|| std::env::var("XCODE_VERSION").ok())
            .unwrap_or_else(|| "unknown".to_string()),
    };

    let record = result::build(&ResultInputs {
        probe: args.value("probe").map(str::to_string),
        interactions: args.value("interactions").map(str::to_string),
        launch: args.value("launch").map(str::to_string),
        head_sha: args.required("head-sha")?.to_string(),
        runner_image: runner.image.clone(),
        runner_label: runner.label.clone(),
        corpus: config.corpus.clone(),
        interaction_text: config.interaction_text.clone(),
        voice: args.value("voice").map(str::to_string),
        config,
        run: RunInfo {
            id: run_id,
            attempt: run_attempt,
            url: run_url,
        },
        runner,
        repo_root: args.value("repo-root").unwrap_or(".").to_string(),
    })?;

    let text = serde_json::to_string_pretty(&record)
        .map_err(|error| format!("serialise record: {error}"))?
        + "\n";
    if let Some(path) = args.value("out") {
        record.write(&PathBuf::from(path))?;
    }
    if args.flag("json") || args.value("out").is_none() {
        print!("{text}");
    }
    Ok(0)
}

fn command_compare(raw: &[String]) -> Result<u8, String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(
        &[
            "current",
            "baseline",
            "accepted",
            "mode",
            "markdown",
            "summary",
            "latest-out",
            "result-out",
            "override-key",
        ],
        &["force"],
    )?;
    let mode = Mode::parse(args.value("mode").unwrap_or("gate"))?;
    let force = args.flag("force");
    if force && mode != Mode::Record {
        return Err("--force is only valid in record mode".to_string());
    }
    if args.value("override-key").is_some() && !force {
        return Err("--override-key requires --force".to_string());
    }
    if mode == Mode::Record && args.value("accepted").is_some() {
        // An acceptance waives one pull-request failure. Record mode folds
        // numbers into the rolling baseline, so a waiver there would poison it.
        return Err("--accepted is only valid in gate mode".to_string());
    }
    let current = result::Record::load(&PathBuf::from(args.required("current")?))?;
    let baseline = args
        .value("baseline")
        .map(PathBuf::from)
        .filter(|path| path.exists())
        .map(|path| result::Record::load(&path))
        .transpose()?;
    let accepted = args
        .value("accepted")
        .map(PathBuf::from)
        .map(|path| compare::load_accepted(&path))
        .transpose()?
        .flatten();
    let outcome = compare::judge(&current, baseline.as_ref(), accepted.as_ref());
    let table = compare::markdown(&outcome, mode, &current);

    if let Some(path) = args.value("markdown") {
        let path = PathBuf::from(path);
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|error| format!("create {}: {error}", parent.display()))?;
        }
        std::fs::write(&path, &table)
            .map_err(|error| format!("write {}: {error}", path.display()))?;
    } else {
        print!("{table}");
    }

    if let Some(path) = args.value("summary") {
        let path = PathBuf::from(path);
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|error| format!("create {}: {error}", parent.display()))?;
        }
        let summary = compare::summary_markdown(&outcome, mode, &current);
        std::fs::write(&path, summary)
            .map_err(|error| format!("write {}: {error}", path.display()))?;
    }

    if let Some(path) = args.value("result-out") {
        let mut judged = current.clone();
        judged.status = outcome.record_status.as_str().to_string();
        judged.write(&PathBuf::from(path))?;
    }

    if mode == Mode::Record && (outcome.status.is_clean() || force) {
        let path = args
            .value("latest-out")
            .ok_or_else(|| "record mode needs --latest-out".to_string())?;
        let append = baseline.is_some() && outcome.status != Status::Bootstrap;
        let mut latest = compare::latest_after(&current, baseline.as_ref(), append);
        // The pointer describes the numbers, not the waiver. An acceptance is
        // scoped to one head SHA; writing `accepted` here would let the next
        // reader mistake a suppressed regression for the baseline's state.
        latest.status = outcome.record_status.as_str().to_string();
        if let Some(key) = args.value("override-key") {
            latest.override_key = Some(key.to_string());
        }
        latest.write(&PathBuf::from(path))?;
    }

    if force && !outcome.status.is_clean() {
        // A forced write is deliberate; a red annotation would make the run
        // look accidental. The run summary records the status.
        println!("::notice::forced record: {}", outcome.note);
    } else {
        announce(&outcome);
    }
    Ok(if !force && outcome.status.exits_non_zero(mode) {
        1
    } else {
        0
    })
}

fn command_verify(raw: &[String]) -> Result<u8, String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(
        &["result", "latest", "override", "head-sha", "interactions"],
        &["allow-accept"],
    )?;
    let result = PathBuf::from(args.required("result")?);
    let latest = args.value("latest").map(PathBuf::from);
    let override_path = args.value("override").map(PathBuf::from);
    let head_sha = args.required("head-sha")?;
    let allow_accept = args.flag("allow-accept");
    if let Some(interactions) = args.value("interactions").map(PathBuf::from) {
        verify::verify_with_telemetry(
            &result,
            latest.as_deref(),
            override_path.as_deref(),
            head_sha,
            allow_accept,
            Some(&interactions),
        )?;
    } else {
        verify::verify(
            &result,
            latest.as_deref(),
            override_path.as_deref(),
            head_sha,
            allow_accept,
        )?;
    }
    println!("verified");
    Ok(0)
}

fn command_accept(raw: &[String]) -> Result<u8, String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(&["result", "accepted-by", "reason", "run", "out"], &[])?;
    let result = result::Record::load(&PathBuf::from(args.required("result")?))?;
    let acceptance = accept::build(
        &result,
        args.required("accepted-by")?,
        args.required("reason")?,
        args.required("run")?,
    )?;
    let path = PathBuf::from(args.required("out")?);
    acceptance.write(&path)?;
    println!("accepted {}", acceptance.head_sha);
    Ok(0)
}

fn command_override(raw: &[String]) -> Result<u8, String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(
        &["result", "run-id", "run-url", "reason", "actor", "out"],
        &[],
    )?;
    let result = result::Record::load(&PathBuf::from(args.required("result")?))?;
    let run_id: u64 = args
        .required("run-id")?
        .parse()
        .map_err(|_| "--run-id must be a positive integer".to_string())?;
    let sidecar = force::build(
        &result,
        run_id,
        args.required("run-url")?,
        args.required("reason")?,
        args.required("actor")?,
    )?;
    let path = PathBuf::from(args.required("out")?);
    sidecar.write(&path)?;
    println!("override written for {}", sidecar.head_sha);
    Ok(0)
}

fn command_schema(raw: &[String]) -> Result<u8, String> {
    let args = Args::parse(raw)?;
    args.reject_unknown(&["out"], &[])?;
    match args.value("out") {
        Some(path) => schema::write(&PathBuf::from(path))?,
        None => {
            let text = serde_json::to_string_pretty(&schema::document())
                .map_err(|error| format!("serialise schema: {error}"))?;
            println!("{text}");
        }
    }
    Ok(0)
}

fn announce(outcome: &compare::Outcome) {
    match outcome.status {
        Status::Bootstrap => println!("::notice::benchmark bootstrap: {}", outcome.note),
        Status::Regression => eprintln!("::error::benchmark regression: {}", outcome.note),
        Status::Rebaseline => {
            eprintln!("::error::benchmark coverage is empty: {}", outcome.note)
        }
        Status::Unstable => eprintln!("::error::benchmark unstable: {}", outcome.note),
        Status::Insufficient => eprintln!("::error::{}", outcome.note),
        Status::Accepted => println!("::notice::benchmark accepted: {}", outcome.note),
        Status::Pass | Status::Warn => println!("benchmark {}", outcome.status.as_str()),
    }
}

fn env_number(key: &str) -> Option<u64> {
    std::env::var(key).ok()?.parse().ok()
}

fn default_run_url() -> Option<String> {
    let id = std::env::var("GITHUB_RUN_ID").ok()?;
    let server =
        std::env::var("GITHUB_SERVER_URL").unwrap_or_else(|_| "https://github.com".to_string());
    let repo = std::env::var("GITHUB_REPOSITORY").ok()?;
    Some(format!("{server}/{repo}/actions/runs/{id}"))
}

#[cfg(target_os = "macos")]
fn detect_hw_model() -> Option<String> {
    let output = std::process::Command::new("sysctl")
        .args(["-n", "hw.model"])
        .output()
        .ok()?;
    let value = String::from_utf8(output.stdout).ok()?.trim().to_string();
    (!value.is_empty()).then_some(value)
}

#[cfg(not(target_os = "macos"))]
fn detect_hw_model() -> Option<String> {
    None
}
