use serde::{Deserialize, Serialize};

/// The portable baseline record. It does not depend on Xcode's baseline file
/// layout, so it can travel through R2 and be rendered on another checkout.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Record {
    pub schema: u32,
    pub test: String,
    pub metric: String,
    pub fixture: String,
    pub samples: Samples,
    pub destination: Destination,
    pub runner: Runner,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub head_sha: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub run_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recorded_at: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub threshold: Option<Threshold>,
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

impl Samples {
    pub fn from_values(values: Vec<f64>) -> Result<Self, String> {
        if values.is_empty() {
            return Err("the metric has no measurements".to_string());
        }
        if values
            .iter()
            .any(|value| !value.is_finite() || *value < 0.0)
        {
            return Err("a measurement is not a finite non-negative number".to_string());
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
}

impl Record {
    /// `ExtractPerformanceTests/testExtract()` -> `("ExtractPerformanceTests", "testExtract()")`.
    pub fn baseline_names(&self) -> Result<(String, String), String> {
        let (class, method) = self
            .test
            .split_once('/')
            .ok_or_else(|| format!("test must be Class/testMethod, got {}", self.test))?;
        let class = class
            .rsplit('.')
            .next()
            .filter(|name| !name.is_empty())
            .ok_or_else(|| format!("cannot read a class from {}", self.test))?;
        let method = if method.ends_with("()") {
            method.to_string()
        } else {
            format!("{method}()")
        };
        Ok((class.to_string(), method))
    }
}

#[cfg(test)]
mod tests {
    use super::{Record, Samples};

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
    fn normalises_the_test_method() {
        let record: Record = serde_json::from_str(
            r#"{
              "schema": 1,
              "test": "ExtractPerformanceTests/testExtract",
              "metric": "com.apple.dt.XCTMetric_Clock.time.monotonic",
              "fixture": "005-great-work.html",
              "samples": {"count": 1, "mean": 0.1, "standard_deviation": 0.0, "values": [0.1]},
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
        let (class, method) = record.baseline_names().unwrap();
        assert_eq!(class, "ExtractPerformanceTests");
        assert_eq!(method, "testExtract()");
    }
}
