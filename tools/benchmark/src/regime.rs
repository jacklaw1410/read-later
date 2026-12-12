//! The conditions that change what a benchmark number means.
//!
//! A code change must not change the regime. Touching the harness, its
//! manifest, the gate statistic, the toolchain or the destination does.
use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::model::{Destination, Manifest, Runner};

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
pub struct Regime {
    pub harness_schema: String,
    pub statistic: String,
    pub iterations: BTreeMap<String, u32>,
    pub warmup: String,
    pub manifest_schema: u32,
    pub xcode: String,
    pub runner_image: String,
    pub destination_architecture: String,
}

impl Regime {
    pub fn for_record(manifest: &Manifest, runner: &Runner, destination: &Destination) -> Self {
        Self {
            harness_schema: manifest.harness.schema.clone(),
            statistic: manifest.harness.statistic.clone(),
            iterations: manifest.harness.iterations.clone(),
            warmup: manifest.harness.warmup.clone(),
            manifest_schema: manifest.schema,
            xcode: runner.xcode.clone(),
            runner_image: runner.image.clone(),
            destination_architecture: destination.target_architecture.clone(),
        }
    }

    /// Stable, canonical hash of the regime declaration. Field order comes from
    /// the struct and map order from `BTreeMap`, so equal regimes hash equal.
    pub fn version(&self) -> String {
        let bytes = serde_json::to_vec(self).expect("a regime serialises");
        format!("sha256:{}", hex(Sha256::digest(bytes)))
    }
}

/// The immutable object key for a main run. Two dispatches on one commit have
/// different run IDs, so they get different keys.
pub fn record_key(head_sha: &str, run_id: &str) -> Result<String, String> {
    if !safe_component(head_sha) {
        return Err(format!("invalid head SHA for a record key: {head_sha:?}"));
    }
    if !safe_component(run_id) {
        return Err(format!("invalid run ID for a record key: {run_id:?}"));
    }
    Ok(format!("records/main/{head_sha}-{run_id}.json"))
}

/// Records written before this change were keyed by commit only.
pub fn legacy_record_key(head_sha: &str) -> String {
    format!("records/main/{head_sha}.json")
}

fn safe_component(value: &str) -> bool {
    !value.is_empty()
        && value
            .chars()
            .all(|ch| ch.is_ascii_alphanumeric() || ch == '-' || ch == '_')
}

fn hex(bytes: impl AsRef<[u8]>) -> String {
    bytes
        .as_ref()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::{Regime, record_key};
    use crate::model::{
        Destination, HarnessRegime, LocalComputer, Manifest, ManifestRow, Runner, TargetDevice,
    };
    use std::collections::BTreeMap;

    fn manifest() -> Manifest {
        Manifest {
            schema: 1,
            suite: "stage".to_string(),
            configuration: "release".to_string(),
            harness: HarnessRegime {
                schema: "stage-performance-harness/1".to_string(),
                // Synthetic fixture value: any string other than "median"
                // proves the statistic feeds the regime hash. Not a real
                // manifest declaration.
                statistic: "synthetic-other-statistic".to_string(),
                iterations: BTreeMap::from([
                    ("default".to_string(), 20),
                    ("record".to_string(), 200),
                ]),
                warmup: "untimed-pass-for:record".to_string(),
            },
            rows: vec![ManifestRow {
                test: "StagePerformanceTests/testRecord027Hn()".to_string(),
                metric: "com.apple.dt.XCTMetric_Clock.time.monotonic".to_string(),
                arm: "record".to_string(),
                fixture: "027-hn".to_string(),
                gated: false,
            }],
        }
    }

    fn runner() -> Runner {
        Runner {
            image: "macos-15".to_string(),
            xcode: "Xcode 16.4".to_string(),
            os: "macos".to_string(),
            architecture: "arm64".to_string(),
        }
    }

    fn destination() -> Destination {
        Destination {
            local_computer: LocalComputer {
                bus_speed_mhz: 0,
                cpu_count: 1,
                cpu_kind: "Apple M1".to_string(),
                cpu_speed_mhz: 0,
                logical_cpu_cores_per_package: 3,
                model_code: "Mac14,2".to_string(),
                physical_cpu_cores_per_package: 3,
                platform_identifier: "com.apple.platform.macosx".to_string(),
            },
            target_device: TargetDevice {
                model_code: "Mac14,2".to_string(),
                platform_identifier: "com.apple.platform.macosx".to_string(),
            },
            target_architecture: "arm64".to_string(),
        }
    }

    fn version(manifest: &Manifest, runner: &Runner, destination: &Destination) -> String {
        Regime::for_record(manifest, runner, destination).version()
    }

    #[test]
    fn the_same_code_and_harness_keep_the_same_version() {
        let first = version(&manifest(), &runner(), &destination());

        let same = version(&manifest(), &runner(), &destination());

        assert_eq!(first, same);
        assert!(first.starts_with("sha256:"));
    }

    #[test]
    fn an_application_row_change_keeps_the_version() {
        let mut changed = manifest();
        changed.rows[0].fixture = "004-averages".to_string();
        changed.rows.push(ManifestRow {
            test: "StagePerformanceTests/testRecord004Averages()".to_string(),
            metric: "com.apple.dt.XCTMetric_Clock.time.monotonic".to_string(),
            arm: "record".to_string(),
            fixture: "004-averages".to_string(),
            gated: false,
        });

        assert_eq!(
            version(&manifest(), &runner(), &destination()),
            version(&changed, &runner(), &destination())
        );
    }

    #[test]
    fn each_declared_condition_changes_the_version() {
        let base = version(&manifest(), &runner(), &destination());

        let mut harness_schema = manifest();
        harness_schema.harness.schema = "stage-performance-harness/2".to_string();
        let mut statistic = manifest();
        statistic.harness.statistic = "median".to_string();
        let mut iterations = manifest();
        iterations
            .harness
            .iterations
            .insert("record".to_string(), 400);
        let mut warmup = manifest();
        warmup.harness.warmup = "none".to_string();
        let mut manifest_schema = manifest();
        manifest_schema.schema = 2;

        let mut xcode = runner();
        xcode.xcode = "Xcode 16.5".to_string();
        let mut image = runner();
        image.image = "macos-26".to_string();
        let mut architecture = destination();
        architecture.target_architecture = "x86_64".to_string();

        for (label, changed) in [
            (
                "harness schema",
                version(&harness_schema, &runner(), &destination()),
            ),
            ("statistic", version(&statistic, &runner(), &destination())),
            (
                "iterations",
                version(&iterations, &runner(), &destination()),
            ),
            ("warmup", version(&warmup, &runner(), &destination())),
            (
                "manifest schema",
                version(&manifest_schema, &runner(), &destination()),
            ),
            ("xcode", version(&manifest(), &xcode, &destination())),
            ("runner image", version(&manifest(), &image, &destination())),
            (
                "destination",
                version(&manifest(), &runner(), &architecture),
            ),
        ] {
            assert_ne!(base, changed, "{label} must change the regime version");
        }
    }

    #[test]
    fn record_keys_separate_runs_on_one_commit() {
        let first = record_key("0123456789abcdef", "111").unwrap();
        let second = record_key("0123456789abcdef", "222").unwrap();

        assert_eq!(first, "records/main/0123456789abcdef-111.json");
        assert_eq!(second, "records/main/0123456789abcdef-222.json");
        assert_ne!(first, second);
    }

    #[test]
    fn record_keys_reject_paths() {
        assert!(record_key("../sha", "1").is_err());
        assert!(record_key("sha", "a/b").is_err());
    }
}
