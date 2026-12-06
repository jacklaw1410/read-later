//! End-to-end checks on the published pointer.
//!
//! `compare` decides the status, but `main` decides whether `--latest-out` is
//! written and what status it carries. These tests run the real binary so a
//! future refactor cannot skip the write guard or leak an acceptance into the
//! rolling baseline.

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

use serde_json::{Value, json};

const ARMS: [&str; 10] = [
    "extract",
    "invariant",
    "library",
    "plan",
    "read",
    "record",
    "save",
    "seed",
    "sha256",
    "total",
];

fn temp_dir(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!(
        "telemetrybench-pointer-{name}-{}",
        std::process::id()
    ));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn stat(value: f64, drops: usize, unstable: bool) -> Value {
    json!({
        "unit": "ms",
        "n": 20 - drops.min(20),
        "p50": value,
        "p95": value,
        "min": value,
        "max": value,
        "mad_p50": 0.0,
        "drops": drops,
        "unstable": unstable,
    })
}

fn record(head: &str, value: f64, drops: usize, unstable: bool) -> Value {
    let arms: BTreeMap<&str, Value> = ARMS
        .iter()
        .map(|arm| (*arm, stat(value, drops, unstable)))
        .collect();
    let mut article = json!({
        "words": 1, "blocks": 1, "bytes": 1, "nodes": 1, "sentences": 1, "wpb": 1.0,
    });
    for arm in ARMS {
        article[arm] = arms[arm].clone();
    }
    let article = article;
    let mut aggregate = article.clone();
    for field in ["words", "blocks", "bytes", "nodes", "sentences"] {
        aggregate[field] = json!(0);
    }
    aggregate["wpb"] = json!(0.0);
    for arm in ARMS {
        aggregate[arm]["n"] = json!(1);
    }
    json!({
        "schema": "rl-benchmark-2",
        "suite": "apple-telemetry",
        "head_sha": head,
        "recorded_at": "2026-12-02T00:00:00Z",
        "run": {"id": 1, "attempt": 1, "url": "https://github.com/o/r/actions/runs/1"},
        "runner": {"label": "macos-15", "image": "20261201.1", "os": "15.0",
                   "arch": "arm64", "hw_model": "Mac16,1", "xcode": "26.0"},
        "config": {"stage_build": "release", "launch_build": "debug",
                   "stage_samples": 20, "stage_warmups": 2,
                   "interaction_samples": 20, "interaction_warmups": 3,
                   "launch_samples": 10, "launch_warmups": 2,
                   "corpus": ["004-averages"],
                   "interaction_text": "fixtures/bench/interaction.txt",
                   "voice": "scripted"},
        "fingerprints": {"suite": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                         "events": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
        "metrics": {"004-averages": article, "all": aggregate},
        "interactions": {},
        "launch": {},
        "baseline": {},
        "history": [],
        "status": "measured",
        "sets": {"arms": ARMS, "events": ["probe.sample"], "interactions": [], "launch": []},
        "frames": "missing"
    })
}

fn with_baseline(mut record: Value, value: f64) -> Value {
    let mut series = BTreeMap::new();
    for arm in ARMS {
        series.insert(
            arm,
            json!({"p50": value, "p95": value, "runs": 5, "mad_p50": 0.0}),
        );
    }
    record["baseline"] = json!({"004-averages": series.clone(), "all": series});
    record
}

fn write(dir: &Path, name: &str, value: &Value) -> PathBuf {
    let path = dir.join(name);
    fs::write(&path, serde_json::to_string_pretty(value).unwrap()).unwrap();
    path
}

fn compare(dir: &Path, args: &[&str]) -> std::process::Output {
    Command::new(env!("CARGO_BIN_EXE_telemetrybench"))
        .arg("compare")
        .args(args)
        .current_dir(dir)
        .output()
        .unwrap()
}

fn verify(dir: &Path, args: &[&str]) -> std::process::Output {
    Command::new(env!("CARGO_BIN_EXE_telemetrybench"))
        .arg("verify")
        .args(args)
        .current_dir(dir)
        .output()
        .unwrap()
}

#[test]
fn record_mode_writes_the_pointer_with_the_judged_status() {
    let dir = temp_dir("clean");
    let baseline = write(
        &dir,
        "baseline.json",
        &with_baseline(record("old", 10.0, 0, false), 10.0),
    );
    let current = write(&dir, "current.json", &record("new", 10.0, 0, false));
    let output = compare(
        &dir,
        &[
            "--current",
            current.to_str().unwrap(),
            "--baseline",
            baseline.to_str().unwrap(),
            "--mode",
            "record",
            "--latest-out",
            "latest.json",
        ],
    );
    assert!(output.status.success(), "{output:?}");
    let latest: Value =
        serde_json::from_str(&fs::read_to_string(dir.join("latest.json")).unwrap()).unwrap();
    assert_eq!(latest["status"], "pass");
    assert_eq!(latest["head_sha"], "new");
}

#[test]
fn an_unstable_run_does_not_move_the_pointer() {
    let dir = temp_dir("unstable");
    let baseline = write(
        &dir,
        "baseline.json",
        &with_baseline(record("old", 10.0, 0, false), 10.0),
    );
    let current = write(&dir, "current.json", &record("new", 10.0, 0, true));
    let output = compare(
        &dir,
        &[
            "--current",
            current.to_str().unwrap(),
            "--baseline",
            baseline.to_str().unwrap(),
            "--mode",
            "record",
            "--latest-out",
            "latest.json",
            "--result-out",
            "record.json",
        ],
    );
    assert!(!output.status.success());
    assert!(
        !dir.join("latest.json").exists(),
        "an unstable run moved the pointer"
    );
    let record: Value =
        serde_json::from_str(&fs::read_to_string(dir.join("record.json")).unwrap()).unwrap();
    assert_eq!(record["status"], "unstable");
}

#[test]
fn a_forced_unstable_run_moves_the_pointer_and_names_its_sidecar() {
    let dir = temp_dir("forced-unstable");
    let baseline = write(
        &dir,
        "baseline.json",
        &with_baseline(record("old", 10.0, 0, false), 10.0),
    );
    let current = write(&dir, "current.json", &record("new", 10.0, 0, true));
    let output = compare(
        &dir,
        &[
            "--current",
            current.to_str().unwrap(),
            "--baseline",
            baseline.to_str().unwrap(),
            "--mode",
            "record",
            "--latest-out",
            "latest.json",
            "--result-out",
            "record.json",
            "--force",
            "--override-key",
            "benchmarks/v1/records/overrides/new.json",
        ],
    );
    assert!(
        output.status.success(),
        "a forced write failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let latest: Value =
        serde_json::from_str(&fs::read_to_string(dir.join("latest.json")).unwrap()).unwrap();
    assert_eq!(latest["status"], "unstable");
    assert_eq!(
        latest["override"],
        "benchmarks/v1/records/overrides/new.json"
    );
}

#[test]
fn an_insufficient_run_does_not_move_the_pointer() {
    let dir = temp_dir("insufficient");
    let baseline = write(
        &dir,
        "baseline.json",
        &with_baseline(record("old", 10.0, 0, false), 10.0),
    );
    let mut current = record("new", 10.0, 0, false);
    for arm in ARMS {
        current["metrics"]["004-averages"][arm]["n"] = json!(3);
    }
    let current = write(&dir, "current.json", &current);
    let output = compare(
        &dir,
        &[
            "--current",
            current.to_str().unwrap(),
            "--baseline",
            baseline.to_str().unwrap(),
            "--mode",
            "record",
            "--latest-out",
            "latest.json",
        ],
    );
    assert!(!output.status.success());
    assert!(
        !dir.join("latest.json").exists(),
        "a short run moved the pointer"
    );
}

#[test]
fn the_baseline_job_chain_verifies() {
    let dir = temp_dir("baseline-chain");
    let baseline = write(
        &dir,
        "baseline.json",
        &with_baseline(record("old", 10.0, 0, false), 10.0),
    );
    let current = write(&dir, "current.json", &record("new", 10.0, 0, false));
    let output = compare(
        &dir,
        &[
            "--current",
            current.to_str().unwrap(),
            "--baseline",
            baseline.to_str().unwrap(),
            "--mode",
            "record",
            "--result-out",
            "record.json",
            "--latest-out",
            "latest.json",
        ],
    );
    assert!(output.status.success(), "{output:?}");
    let verified = verify(
        &dir,
        &[
            "--result",
            "record.json",
            "--latest",
            "latest.json",
            "--head-sha",
            "new",
        ],
    );
    assert!(
        verified.status.success(),
        "{}",
        String::from_utf8_lossy(&verified.stderr)
    );
}

#[test]
fn a_first_record_seeds_a_verifiable_pointer() {
    let dir = temp_dir("bootstrap-chain");
    let current = write(&dir, "current.json", &record("first", 10.0, 0, false));
    let output = compare(
        &dir,
        &[
            "--current",
            current.to_str().unwrap(),
            "--mode",
            "record",
            "--result-out",
            "record.json",
            "--latest-out",
            "latest.json",
        ],
    );
    assert!(output.status.success(), "{output:?}");
    let verified = verify(
        &dir,
        &[
            "--result",
            "record.json",
            "--latest",
            "latest.json",
            "--head-sha",
            "first",
        ],
    );
    assert!(
        verified.status.success(),
        "{}",
        String::from_utf8_lossy(&verified.stderr)
    );
}

#[test]
fn record_mode_refuses_an_acceptance() {
    let dir = temp_dir("acceptance-in-record");
    let current = write(&dir, "current.json", &record("abc", 20.0, 0, false));
    let accepted = write(
        &dir,
        "accepted.json",
        &json!({
            "head_sha": "abc",
            "status": "regression",
            "reason": "runner image roll",
            "accepted_by": "reviewer",
            "accepted_at": "2026-12-02T00:00:00Z",
            "accepted_run": "https://github.com/o/r/actions/runs/2"
        }),
    );
    let output = compare(
        &dir,
        &[
            "--current",
            current.to_str().unwrap(),
            "--accepted",
            accepted.to_str().unwrap(),
            "--mode",
            "record",
            "--latest-out",
            "latest.json",
        ],
    );
    assert!(!output.status.success());
    assert!(
        !dir.join("latest.json").exists(),
        "a waiver moved the pointer"
    );
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        stderr.contains("--accepted is only valid in gate mode"),
        "{stderr}"
    );
}
