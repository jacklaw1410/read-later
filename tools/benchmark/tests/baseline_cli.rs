//! CLI seam for the `baseline` command: JSON records in, a JSON baseline
//! record and classification out, exit code and printed report visible.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

const REGIME: &str = "sha256:regime-a";
const FIXTURES: [&str; 4] = [
    "027-hn",
    "095-sciencedaily",
    "004-averages",
    "005-great-work",
];

fn symmetric(center: f64, spread: f64) -> Vec<f64> {
    vec![
        center - spread,
        center - spread / 2.0,
        center,
        center + spread / 2.0,
        center + spread,
    ]
}

fn record(run_id: u64, minute: u64, regime: &str, centers: &[f64; 4], spread: f64) -> String {
    let rows: Vec<_> = FIXTURES
        .iter()
        .zip(centers.iter())
        .map(|(fixture, center)| {
            let values = symmetric(*center, spread);
            let mean = values.iter().sum::<f64>() / values.len() as f64;
            serde_json::json!({
                "test": format!("JourneyPerformanceTests/testJourney{fixture}()"),
                "metric": "clock",
                "arm": "total",
                "fixture": fixture,
                "gated": true,
                "samples": {"count": values.len(), "mean": mean, "standard_deviation": 0.001, "values": values},
            })
        })
        .collect();
    let sha = format!("{run_id:040x}");
    serde_json::json!({
        "schema": 2,
        "suite": "journey",
        "configuration": "release",
        "rows": rows,
        "destination": {
            "local_computer": {
                "bus_speed_mhz": 0, "cpu_count": 1, "cpu_kind": "Apple M1",
                "cpu_speed_mhz": 0, "logical_cpu_cores_per_package": 3,
                "model_code": "Mac14,2", "physical_cpu_cores_per_package": 3,
                "platform_identifier": "com.apple.platform.macosx"
            },
            "target_device": {"model_code": "Mac14,2", "platform_identifier": "com.apple.platform.macosx"},
            "target_architecture": "arm64"
        },
        "runner": {"image": "macos-15", "xcode": "Xcode 27.2", "os": "macos", "architecture": "arm64"},
        "head_sha": sha,
        "run_id": run_id.to_string(),
        "recorded_at": format!("2026-12-01T00:{minute:02}:00Z"),
        "regime_version": regime,
        "key": format!("records/main/{sha}-{run_id}.json"),
    })
    .to_string()
}

struct Fixture {
    dir: PathBuf,
}

impl Fixture {
    fn new(name: &str) -> Self {
        let dir = std::env::temp_dir().join(format!(
            "benchmark-baseline-cli-{}-{}",
            std::process::id(),
            name
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        Self { dir }
    }

    fn write(&self, name: &str, contents: &str) -> PathBuf {
        let path = self.dir.join(name);
        fs::write(&path, contents).unwrap();
        path
    }

    /// Writes `count` clean window records (centers cycling 98..102 ms) and
    /// one current record, then runs the command.
    fn run(
        &self,
        name: &str,
        window_count: u64,
        current_centers: [f64; 4],
        current_spread: f64,
    ) -> (Output, PathBuf, PathBuf) {
        let mut paths = Vec::new();
        for index in 0..window_count {
            let offset = ((index % 5) as f64 - 2.0) * 0.001;
            let path = self.write(
                &format!("{name}-window-{index}.json"),
                &record(1000 + index, index + 1, REGIME, &[0.100 + offset; 4], 0.002),
            );
            paths.push(path.to_string_lossy().into_owned());
        }
        let current = self.write(
            &format!("{name}-current.json"),
            &record(9999, 59, REGIME, &current_centers, current_spread),
        );
        let baseline_out = self.dir.join(format!("{name}-baseline.json"));
        let classification_out = self.dir.join(format!("{name}-classification.json"));
        let output = Command::new(env!("CARGO_BIN_EXE_benchmark"))
            .arg("baseline")
            .arg("--records")
            .arg(paths.join(","))
            .arg("--current")
            .arg(&current)
            .arg("--out-baseline")
            .arg(&baseline_out)
            .arg("--out-classification")
            .arg(&classification_out)
            .output()
            .unwrap();
        (output, baseline_out, classification_out)
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

fn read_json(path: &Path) -> serde_json::Value {
    serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap()
}

fn verdict(classification: &Path) -> String {
    read_json(classification)["kind"]
        .as_str()
        .unwrap()
        .to_string()
}

#[test]
fn writes_a_baseline_and_classification_and_prints_the_report() {
    let fixture = Fixture::new("pass");
    let (output, baseline, classification) = fixture.run("pass", 20, [0.100; 4], 0.002);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(verdict(&classification), "pass");

    let baseline = read_json(&baseline);
    let stats = &baseline["median_baseline"];
    assert_eq!(stats["window_count"], 20);
    assert_eq!(stats["regime_version"], REGIME);
    let aggregate = &stats["aggregate"];
    assert!((aggregate["center"].as_f64().unwrap() - 0.100).abs() < 1e-9);
    assert!(aggregate["within_scale"].as_f64().unwrap() > 0.0);
    assert!(aggregate["between_scale"].as_f64().unwrap() > 0.0);
    assert!(aggregate["multiplier"].as_f64().unwrap() > 3.0);
    assert!((aggregate["effect_floor"].as_f64().unwrap() - 0.005).abs() < 1e-12);
    assert!(aggregate["threshold"].as_f64().unwrap() >= 0.005);
    assert!(aggregate["p95"].as_f64().unwrap() > aggregate["center"].as_f64().unwrap());
    // The portable record renders through the existing render path: the
    // center rides in the row mean and the limits stay unbounded.
    assert!((baseline["rows"][0]["samples"]["mean"].as_f64().unwrap() - 0.100).abs() < 1e-9);
    assert_eq!(
        baseline["threshold"]["max_percent_regression"],
        1_000_000_000.0
    );

    let stdout = String::from_utf8_lossy(&output.stdout);
    for field in [
        "window_count=20",
        "regime_version=sha256:regime-a",
        "within_scale=",
        "between_scale=",
        "multiplier=",
        "effect_floor=",
        "threshold=",
        "delta=",
        "verdict=pass",
    ] {
        assert!(stdout.contains(field), "stdout missing {field}:\n{stdout}");
    }
}

#[test]
fn every_verdict_is_reachable_from_the_cli() {
    let fixture = Fixture::new("verdicts");

    let (_, _, classification) = fixture.run("regression", 20, [0.130; 4], 0.002);
    assert_eq!(verdict(&classification), "regression");
    let classification = read_json(&classification);
    assert_eq!(classification["retry"], false);
    assert!(
        classification["delta"].as_f64().unwrap() > classification["threshold"].as_f64().unwrap()
    );
    assert_eq!(
        classification["provenance"]["window_keys"]
            .as_array()
            .unwrap()
            .len(),
        20
    );

    let (_, _, classification) = fixture.run("variance", 20, [0.160, 0.100, 0.100, 0.100], 0.002);
    assert_eq!(verdict(&classification), "variance");
    let classification = read_json(&classification);
    assert_eq!(classification["retry"], true);
    let moved: Vec<&str> = classification["fixtures"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|fixture| fixture["drives_aggregate"] == true)
        .map(|fixture| fixture["fixture"].as_str().unwrap())
        .collect();
    assert_eq!(moved, [FIXTURES[0]], "the moved fixture is named");

    let (_, _, classification) = fixture.run("noisy", 20, [0.100; 4], 0.040);
    assert_eq!(verdict(&classification), "variance");

    let (_, _, classification) = fixture.run("small", 9, [0.200; 4], 0.002);
    assert_eq!(verdict(&classification), "inconclusive");
}

fn truncated(text: &str, keep_rows: usize) -> String {
    let mut value: serde_json::Value = serde_json::from_str(text).unwrap();
    value["rows"] = serde_json::json!(
        value["rows"]
            .as_array()
            .unwrap()
            .iter()
            .take(keep_rows)
            .collect::<Vec<_>>()
    );
    value.to_string()
}

#[test]
fn incomplete_inputs_fail_the_command() {
    let fixture = Fixture::new("incomplete");
    let window_paths = |name: &str, mutate: &dyn Fn(&str) -> String| {
        let mut paths = Vec::new();
        for index in 0..12u64 {
            let offset = ((index % 5) as f64 - 2.0) * 0.001;
            let text = record(1000 + index, index + 1, REGIME, &[0.100 + offset; 4], 0.002);
            let text = if index == 3 { mutate(&text) } else { text };
            let path = fixture.write(&format!("{name}-w{index}.json"), &text);
            paths.push(path.to_string_lossy().into_owned());
        }
        paths.join(",")
    };
    let run = |records: &str, current: &Path| {
        Command::new(env!("CARGO_BIN_EXE_benchmark"))
            .arg("baseline")
            .arg("--records")
            .arg(records)
            .arg("--current")
            .arg(current)
            .arg("--out-baseline")
            .arg(fixture.dir.join("b.json"))
            .arg("--out-classification")
            .arg(fixture.dir.join("c.json"))
            .output()
            .unwrap()
    };

    // A current record with only three journey fixtures.
    let clean = window_paths("clean", &|text| text.to_string());
    let current3 = fixture.write(
        "current-3.json",
        &truncated(&record(9999, 59, REGIME, &[0.100; 4], 0.002), 3),
    );
    let output = run(&clean, &current3);
    assert!(!output.status.success(), "3-fixture current must fail");
    assert!(
        String::from_utf8_lossy(&output.stderr).contains("exactly 4"),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );

    // A window record missing gated rows.
    let partial = window_paths("partial", &|text| truncated(text, 2));
    let current = fixture.write(
        "current-ok.json",
        &record(9999, 59, REGIME, &[0.100; 4], 0.002),
    );
    let output = run(&partial, &current);
    assert!(
        !output.status.success(),
        "incomplete window record must fail"
    );
    assert!(
        String::from_utf8_lossy(&output.stderr).contains("missing gated row"),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );

    // An empty current record is a missing measurement, not inconclusive.
    let empty = fixture.write(
        "current-empty.json",
        &truncated(&record(9999, 59, REGIME, &[0.100; 4], 0.002), 0),
    );
    let output = run(&clean, &empty);
    assert!(!output.status.success(), "empty current must fail");
}

#[test]
fn hard_error_paths_fail_the_command() {
    let fixture = Fixture::new("errors");
    let run = |args: &[String]| {
        Command::new(env!("CARGO_BIN_EXE_benchmark"))
            .arg("baseline")
            .args(args)
            .output()
            .unwrap()
    };
    let out_baseline = fixture.dir.join("b.json").to_string_lossy().into_owned();
    let out_classification = fixture.dir.join("c.json").to_string_lossy().into_owned();
    let current = fixture.write(
        "current.json",
        &record(9999, 59, REGIME, &[0.100; 4], 0.002),
    );
    let current = current.to_string_lossy().into_owned();
    let window = fixture.write("window.json", &record(1000, 1, REGIME, &[0.100; 4], 0.002));
    let window = window.to_string_lossy().into_owned();

    // Missing record file.
    let output = run(&[
        "--records".into(),
        fixture
            .dir
            .join("missing.json")
            .to_string_lossy()
            .into_owned(),
        "--current".into(),
        current.clone(),
        "--out-baseline".into(),
        out_baseline.clone(),
        "--out-classification".into(),
        out_classification.clone(),
    ]);
    assert!(!output.status.success());

    // Malformed record file.
    let malformed = fixture.write("malformed.json", "not json");
    let output = run(&[
        "--records".into(),
        malformed.to_string_lossy().into_owned(),
        "--current".into(),
        current.clone(),
        "--out-baseline".into(),
        out_baseline.clone(),
        "--out-classification".into(),
        out_classification.clone(),
    ]);
    assert!(!output.status.success());

    // Missing --current.
    let output = run(&[
        "--records".into(),
        window.clone(),
        "--out-baseline".into(),
        out_baseline.clone(),
        "--out-classification".into(),
        out_classification.clone(),
    ]);
    assert!(!output.status.success());

    // Unknown flag.
    let output = run(&[
        "--records".into(),
        window.clone(),
        "--current".into(),
        current.clone(),
        "--out-baseline".into(),
        out_baseline.clone(),
        "--out-classification".into(),
        out_classification.clone(),
        "--bogus".into(),
        "1".into(),
    ]);
    assert!(!output.status.success());

    // Empty records list: no window recorded yet. The command succeeds with
    // an inconclusive classification over a zero-run window.
    let output = run(&[
        "--records".into(),
        String::new(),
        "--current".into(),
        current,
        "--out-baseline".into(),
        out_baseline.clone(),
        "--out-classification".into(),
        out_classification.clone(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let classification = read_json(Path::new(&out_classification));
    assert_eq!(classification["kind"], "inconclusive");
    assert_eq!(classification["window_count"], 0);
    let baseline = read_json(Path::new(&out_baseline));
    assert_eq!(baseline["median_baseline"]["window_count"], 0);
}
