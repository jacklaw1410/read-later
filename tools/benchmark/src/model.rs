use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

/// The portable baseline record. It does not depend on Xcode's baseline file
/// layout, so it can travel through R2 and be rendered on another checkout.
///
/// Schema 2 records carry one row per measured test. A suite can mix gated
/// aggregate rows with report-only per-article and reference rows.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Record {
    pub schema: u32,
    pub suite: String,
    pub configuration: String,
    pub rows: Vec<Row>,
    pub destination: Destination,
    pub runner: Runner,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub head_sha: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub run_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recorded_at: Option<String>,
    /// Hash of the conditions that change what a measurement means. Missing on
    /// records written before regimes existed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub regime_version: Option<String>,
    /// Run-keyed location under the suite prefix, for example
    /// `records/main/<sha>-<run_id>.json`. Missing on old records.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub key: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub threshold: Option<Threshold>,
    /// Number of `main` records this record was aggregated from. Missing on a
    /// record written before aggregation existed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub baseline_records: Option<usize>,
    /// Robust median/MAD statistics over a window of `main` runs. Present
    /// only on a baseline record written by the `baseline` command; a measured
    /// run never carries it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub median_baseline: Option<MedianBaseline>,
}

/// Window statistics for one gated row, in the units the row was measured in
/// (seconds for the clock metric). `center` is the median of the window's run
/// medians. The mean is never the center statistic.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct RowBaseline {
    pub test: String,
    pub metric: String,
    pub arm: String,
    pub fixture: String,
    /// Runs in the window that measured this row.
    pub window_count: usize,
    pub center: f64,
    /// `1.4826 * MAD` of all samples around their own run median.
    pub within_scale: f64,
    /// `1.4826 * MAD` of the run medians around `center`.
    pub between_scale: f64,
    /// `3 * sqrt(1 + 2 / (N - 1))`. `None` below two runs, where the formula
    /// has no value and the verdict is inconclusive anyway.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub multiplier: Option<f64>,
    /// `max(0.05 * center, 5 ms)`.
    pub effect_floor: f64,
    /// `max(multiplier * between_scale, effect_floor)`.
    pub threshold: f64,
    /// Median of the window's per-run p95 values. Recorded, never gated.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub p95: Option<f64>,
}

/// Window statistics for the gated aggregate: the geometric mean of the
/// fixture journey medians of each run in the window.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct AggregateBaseline {
    /// Fixtures whose journey totals form the aggregate, sorted.
    pub fixtures: Vec<String>,
    pub window_count: usize,
    pub center: f64,
    pub within_scale: f64,
    pub between_scale: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub multiplier: Option<f64>,
    pub effect_floor: f64,
    pub threshold: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub p95: Option<f64>,
}

/// The robust baseline over a window of clean `main` runs. One command owns
/// every statistic here, so the workflow only downloads, calls, and reports.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct MedianBaseline {
    pub window_count: usize,
    /// Regime the window was filtered to. `None` when the current record
    /// carries no regime, so no record could match it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub regime_version: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub rows: Vec<RowBaseline>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub aggregate: Option<AggregateBaseline>,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Row {
    pub test: String,
    pub metric: String,
    pub arm: String,
    pub fixture: String,
    pub gated: bool,
    pub samples: Samples,
}

/// The rows an export run should measure. The manifest keeps fixture and arm
/// identity reviewable instead of hiding it in test names.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Manifest {
    /// Identity of the manifest shape itself, independent of the harness.
    #[serde(default = "default_manifest_schema")]
    pub schema: u32,
    pub suite: String,
    pub configuration: String,
    /// What the harness does to produce a sample. Declared here so a regime
    /// change is reviewable next to the rows it affects.
    #[serde(default)]
    pub harness: HarnessRegime,
    pub rows: Vec<ManifestRow>,
}

pub const DEFAULT_MANIFEST_SCHEMA: u32 = 1;

fn default_manifest_schema() -> u32 {
    DEFAULT_MANIFEST_SCHEMA
}

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
pub struct HarnessRegime {
    #[serde(default)]
    pub schema: String,
    #[serde(default)]
    pub statistic: String,
    /// Iteration count per harness arm, plus `default` for any arm not listed.
    #[serde(default)]
    pub iterations: BTreeMap<String, u32>,
    /// Warmup policy name, for example `untimed-pass-for:record,invariant`.
    #[serde(default)]
    pub warmup: String,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct ManifestRow {
    pub test: String,
    pub metric: String,
    pub arm: String,
    pub fixture: String,
    #[serde(default)]
    pub gated: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Samples {
    pub count: usize,
    pub mean: f64,
    pub standard_deviation: f64,
    pub values: Vec<f64>,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Destination {
    pub local_computer: LocalComputer,
    pub target_device: TargetDevice,
    pub target_architecture: String,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct LocalComputer {
    pub bus_speed_mhz: u64,
    pub cpu_count: u64,
    pub cpu_kind: String,
    pub cpu_speed_mhz: u64,
    pub logical_cpu_cores_per_package: u64,
    pub model_code: String,
    pub physical_cpu_cores_per_package: u64,
    pub platform_identifier: String,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct TargetDevice {
    pub model_code: String,
    pub platform_identifier: String,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Runner {
    pub image: String,
    pub xcode: String,
    pub os: String,
    pub architecture: String,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Threshold {
    pub max_percent_regression: f64,
    pub max_regression_seconds: f64,
    #[serde(default = "default_max_percent_relative_standard_deviation")]
    pub max_percent_relative_standard_deviation: f64,
}

fn default_max_percent_relative_standard_deviation() -> f64 {
    25.0
}

pub const DEFAULT_MAX_PERCENT_REGRESSION: f64 = 25.0;
pub const DEFAULT_MAX_REGRESSION_SECONDS: f64 = 0.01;
pub const DEFAULT_MAX_PERCENT_RELATIVE_STANDARD_DEVIATION: f64 = 25.0;

impl Threshold {
    /// The gate fails when the mean exceeds the larger of the percentage
    /// budget and the absolute budget.
    pub fn limit(&self, baseline: f64) -> f64 {
        baseline + (baseline * self.max_percent_regression / 100.0).max(self.max_regression_seconds)
    }
}

impl Samples {
    pub fn from_values(values: Vec<f64>) -> Result<Self, String> {
        if values.is_empty() {
            return Err("the metric has no measurements".to_string());
        }
        if values
            .iter()
            .any(|value| !value.is_finite() || *value < 0.0)
        {
            return Err("the metric has a non-finite or negative measurement".to_string());
        }
        let count = values.len();
        let mean = values.iter().sum::<f64>() / count as f64;
        let variance = if count > 1 {
            values
                .iter()
                .map(|value| (value - mean).powi(2))
                .sum::<f64>()
                / (count - 1) as f64
        } else {
            0.0
        };
        Ok(Self {
            count,
            mean,
            standard_deviation: variance.sqrt(),
            values,
        })
    }

    /// A derived row has no raw samples to replay, so it carries the summary
    /// that the component rows already established.
    pub fn derived(count: usize, mean: f64, standard_deviation: f64) -> Self {
        Self {
            count,
            mean,
            standard_deviation,
            values: Vec::new(),
        }
    }

    /// Nearest-rank p95. It is recorded for the trend and never gated.
    pub fn p95(&self) -> Option<f64> {
        if self.values.is_empty() {
            return None;
        }
        let mut sorted = self.values.clone();
        sorted.sort_by(f64::total_cmp);
        let rank = (0.95 * sorted.len() as f64).ceil() as usize;
        sorted.get(rank.saturating_sub(1)).copied()
    }
}

impl Row {
    /// `StagePerformanceTests/testAggregateExtract()` ->
    /// `("StagePerformanceTests", "testAggregateExtract()")`.
    pub fn baseline_names(&self) -> Result<(String, String), String> {
        let (class, method) = self
            .test
            .split_once('/')
            .ok_or_else(|| format!("test must be Class/testMethod, got {}", self.test))?;
        if class.is_empty() || method.is_empty() {
            return Err(format!("test must be Class/testMethod, got {}", self.test));
        }
        let method = if method.ends_with("()") {
            method.to_string()
        } else {
            format!("{method}()")
        };
        Ok((class.to_string(), method))
    }

    pub fn is_aggregate(&self) -> bool {
        self.fixture == "aggregate"
    }
}

impl Record {
    pub fn gated_rows(&self) -> impl Iterator<Item = &Row> {
        self.rows.iter().filter(|row| row.gated)
    }

    pub fn has_gated_rows(&self) -> bool {
        self.rows.iter().any(|row| row.gated)
    }
}

#[cfg(test)]
mod tests {
    use super::{Manifest, Record, Samples};

    #[test]
    fn computes_mean_and_sample_deviation() {
        let samples = Samples::from_values(vec![0.01, 0.02, 0.03]).unwrap();
        assert_eq!(samples.count, 3);
        assert!((samples.mean - 0.02).abs() < 1e-12);
        assert!((samples.standard_deviation - 0.01).abs() < 1e-12);
    }

    #[test]
    fn rejects_empty_measurements() {
        assert!(Samples::from_values(Vec::new()).is_err());
    }

    #[test]
    fn records_nearest_rank_p95() {
        let samples = Samples::from_values((1..=100).map(f64::from).collect()).unwrap();
        assert_eq!(samples.p95(), Some(95.0));
        assert_eq!(Samples::derived(20, 1.0, 0.1).p95(), None);
    }

    #[test]
    fn normalises_the_test_method() {
        let row: super::Row = serde_json::from_str(
            r#"{
              "test": "StagePerformanceTests/testAggregateExtract",
              "metric": "com.apple.dt.XCTMetric_Clock.time.monotonic",
              "arm": "extract",
              "fixture": "aggregate",
              "gated": true,
              "samples": {"count": 1, "mean": 0.1, "standard_deviation": 0.0, "values": [0.1]}
            }"#,
        )
        .unwrap();
        assert_eq!(
            row.baseline_names().unwrap(),
            (
                "StagePerformanceTests".to_string(),
                "testAggregateExtract()".to_string()
            )
        );
    }

    #[test]
    fn reads_a_manifest() {
        let manifest: Manifest = serde_json::from_str(
            r#"{
              "suite": "stage",
              "configuration": "release",
              "rows": [{
                "test": "StagePerformanceTests/testAggregateExtract()",
                "metric": "com.apple.dt.XCTMetric_Clock.time.monotonic",
                "arm": "extract",
                "fixture": "aggregate",
                "gated": true
              }]
            }"#,
        )
        .unwrap();
        assert_eq!(manifest.rows.len(), 1);
    }

    #[test]
    fn record_keeps_gated_and_reference_rows() {
        let record: Record = serde_json::from_str(
            r#"{
              "schema": 2,
              "suite": "stage",
              "configuration": "release",
              "rows": [
                {
                  "test": "StagePerformanceTests/testAggregateExtract()",
                  "metric": "clock",
                  "arm": "extract",
                  "fixture": "aggregate",
                  "gated": true,
                  "samples": {"count": 1, "mean": 0.1, "standard_deviation": 0.0, "values": [0.1]}
                },
                {
                  "test": "StagePerformanceTests/testRead027Hn()",
                  "metric": "clock",
                  "arm": "read",
                  "fixture": "027-hn",
                  "gated": false,
                  "samples": {"count": 1, "mean": 0.2, "standard_deviation": 0.0, "values": [0.2]}
                }
              ],
              "destination": {
                "local_computer": {
                  "bus_speed_mhz": 0,
                  "cpu_count": 1,
                  "cpu_kind": "Apple M1",
                  "cpu_speed_mhz": 0,
                  "logical_cpu_cores_per_package": 3,
                  "model_code": "Mac14,2",
                  "physical_cpu_cores_per_package": 3,
                  "platform_identifier": "com.apple.platform.macosx"
                },
                "target_device": {
                  "model_code": "Mac14,2",
                  "platform_identifier": "com.apple.platform.macosx"
                },
                "target_architecture": "arm64"
              },
              "runner": {"image": "macos-15", "xcode": "Xcode 16.4", "os": "macos", "architecture": "arm64"}
            }"#,
        )
        .unwrap();
        assert_eq!(record.rows.len(), 2);
        assert_eq!(record.gated_rows().count(), 1);
    }
}
