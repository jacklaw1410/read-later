use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

fn bin() -> Command {
    Command::new(env!("CARGO_BIN_EXE_benchmark"))
}

fn run(args: &[String]) -> Output {
    bin().args(args).output().unwrap()
}

fn write(dir: &Path, name: &str, value: &serde_json::Value) -> PathBuf {
    let path = dir.join(name);
    fs::write(&path, value.to_string()).unwrap();
    path
}

fn manifest() -> serde_json::Value {
    serde_json::json!({
        "schema": 2,
        "benchmark": "interaction",
        "configuration": "developer",
        "rows": [
            {
                "test": "InteractionPerformanceTests/testScrubPerformance()",
                "metric": "app.readlater.scrub",
                "arm": "scrub",
                "fixture": "long-article-480",
                "gated": true
            },
            {
                "test": "InteractionPerformanceTests/testSpeedPerformance()",
                "metric": "app.readlater.speed",
                "arm": "speed",
                "fixture": "long-article-480",
                "gated": true
            }
        ]
    })
}

fn metrics(test: &str, metric: &str, values: &[f64]) -> serde_json::Value {
    serde_json::json!([{
        "testIdentifier": format!("ReadLaterInteractionPerformanceTests.{test}"),
        "testRuns": [{
            "metrics": [{"identifier": metric, "measurements": values}]
        }]
    }])
}

fn export(dir: &Path, name: &str, metrics: &serde_json::Value, manifest: &Path, out: &Path) {
    let metrics_path = write(dir, &format!("{name}-metrics.json"), metrics);
    let summary_path = write(
        dir,
        &format!("{name}-summary.json"),
        &serde_json::json!({"totalTestCount": 1, "passedTests": 1, "failedTests": 0}),
    );
    let destination = write(
        dir,
        "destination.json",
        &serde_json::json!({
            "local_computer": {
                "bus_speed_mhz": 0, "cpu_count": 1, "cpu_kind": "Apple M1",
                "cpu_speed_mhz": 0, "logical_cpu_cores_per_package": 3,
                "model_code": "Mac14,2", "physical_cpu_cores_per_package": 3,
                "platform_identifier": "com.apple.platform.macosx"
            },
            "target_device": {"model_code": "Mac14,2", "platform_identifier": "com.apple.platform.macosx"},
            "target_architecture": "arm64"
        }),
    );
    let output = run(&[
        "export".into(),
        "--metrics".into(),
        metrics_path.to_string_lossy().into_owned(),
        "--manifest".into(),
        manifest.to_string_lossy().into_owned(),
        "--summary".into(),
        summary_path.to_string_lossy().into_owned(),
        "--destination".into(),
        destination.to_string_lossy().into_owned(),
        "--runner-image".into(),
        "xcode-27".into(),
        "--xcode".into(),
        "Xcode 27.2".into(),
        "--head-sha".into(),
        "abc123".into(),
        "--run-id".into(),
        "42".into(),
        "--partial".into(),
        "--out".into(),
        out.to_string_lossy().into_owned(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[test]
fn partial_exports_merge_into_a_complete_manifest_order_record() {
    let dir = std::env::temp_dir().join(format!("benchmark-merge-cli-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let manifest_path = write(&dir, "manifest.json", &manifest());
    let first = dir.join("first.json");
    let second = dir.join("second.json");
    export(
        &dir,
        "first",
        &metrics(
            "InteractionPerformanceTests/testSpeedPerformance()",
            "app.readlater.speed",
            &[0.4, 0.5, 0.6],
        ),
        &manifest_path,
        &first,
    );
    export(
        &dir,
        "second",
        &metrics(
            "InteractionPerformanceTests/testScrubPerformance()",
            "app.readlater.scrub",
            &[0.1, 0.2, 0.3],
        ),
        &manifest_path,
        &second,
    );
    let merged = dir.join("merged.json");
    let output = run(&[
        "merge".into(),
        "--manifest".into(),
        manifest_path.to_string_lossy().into_owned(),
        "--records".into(),
        format!("{},{}", first.to_string_lossy(), second.to_string_lossy()),
        "--out".into(),
        merged.to_string_lossy().into_owned(),
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let record: serde_json::Value =
        serde_json::from_str(&fs::read_to_string(&merged).unwrap()).unwrap();
    let rows = record["rows"].as_array().unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0]["arm"], "scrub");
    assert_eq!(rows[1]["arm"], "speed");
    assert_eq!(record["key"], "records/main/abc123-42.json");
}

#[test]
fn merge_rejects_missing_rows_and_duplicate_rows() {
    let dir =
        std::env::temp_dir().join(format!("benchmark-merge-cli-errors-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let manifest_path = write(&dir, "manifest.json", &manifest());
    let first = dir.join("first.json");
    export(
        &dir,
        "only",
        &metrics(
            "InteractionPerformanceTests/testSpeedPerformance()",
            "app.readlater.speed",
            &[0.4, 0.5, 0.6],
        ),
        &manifest_path,
        &first,
    );
    let out = dir.join("out.json");
    let missing = run(&[
        "merge".into(),
        "--manifest".into(),
        manifest_path.to_string_lossy().into_owned(),
        "--records".into(),
        first.to_string_lossy().into_owned(),
        "--out".into(),
        out.to_string_lossy().into_owned(),
    ]);
    assert!(!missing.status.success());
    assert!(String::from_utf8_lossy(&missing.stderr).contains("missing row"));

    let duplicate = run(&[
        "merge".into(),
        "--manifest".into(),
        manifest_path.to_string_lossy().into_owned(),
        "--records".into(),
        format!("{},{}", first.to_string_lossy(), first.to_string_lossy()),
        "--out".into(),
        out.to_string_lossy().into_owned(),
    ]);
    assert!(!duplicate.status.success());
    assert!(String::from_utf8_lossy(&duplicate.stderr).contains("duplicate row"));
}
