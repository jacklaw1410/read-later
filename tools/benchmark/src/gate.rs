//! Robust baseline aggregation and failure classification for the native gate.
//!
//! The gate records one immutable sample per `main` run. A single record is too
//! noisy to compare against on a hosted runner, so the gate compares the
//! current measurement against the median of the last few `main` records. The
//! classification separates a measurement whose average moved for every sample
//! (a regression) from a measurement distorted by one outlier sample or a wide
//! relative standard deviation (variance).

use std::cmp::Ordering;
use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::model::{
    DEFAULT_MAX_PERCENT_REGRESSION, DEFAULT_MAX_PERCENT_RELATIVE_STANDARD_DEVIATION,
    DEFAULT_MAX_REGRESSION_SECONDS, Record, Row, Samples, Threshold,
};

/// The gate keeps at most this many recent `main` records.
pub const BASELINE_RECORDS: usize = 3;

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Pass,
    /// One retry is allowed before the gate fails.
    Variance,
    /// Fail without a retry.
    Regression,
    Inconclusive,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Finding {
    pub test: String,
    pub kind: String,
    pub detail: String,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Classification {
    pub kind: Kind,
    pub retry: bool,
    pub summary: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub findings: Vec<Finding>,
}

impl Classification {
    pub fn kind_label(&self) -> &'static str {
        match self.kind {
            Kind::Pass => "pass",
            Kind::Variance => "variance",
            Kind::Regression => "regression",
            Kind::Inconclusive => "inconclusive",
        }
    }
}

/// Aggregate records newest first. Each row in the newest record takes the
/// median of its mean across every record that measured the same test and
/// metric. A missing older row leaves the median of the records that did
/// measure it, so a newly added manifest row does not poison the baseline.
pub fn aggregate(records: &[Record]) -> Result<Record, String> {
    let newest = records
        .first()
        .ok_or_else(|| "no records to aggregate".to_string())?;
    if records.len() > BASELINE_RECORDS {
        return Err(format!(
            "expected at most {BASELINE_RECORDS} records, got {}",
            records.len()
        ));
    }
    for record in records {
        if record.schema != 2 {
            return Err(format!(
                "record schema {} is not readable by this gate",
                record.schema
            ));
        }
        if record.suite != newest.suite {
            return Err(format!(
                "cannot aggregate suites {} and {}",
                newest.suite, record.suite
            ));
        }
    }

    let mut means: BTreeMap<(String, String), Vec<f64>> = BTreeMap::new();
    for record in records {
        for row in &record.rows {
            means
                .entry((row.test.clone(), row.metric.clone()))
                .or_default()
                .push(row.samples.mean);
        }
    }

    let rows = newest
        .rows
        .iter()
        .map(|row| {
            let values = means
                .get(&(row.test.clone(), row.metric.clone()))
                .cloned()
                .unwrap_or_else(|| vec![row.samples.mean]);
            let mean = median(&values)
                .ok_or_else(|| format!("cannot aggregate {}: no measurements", row.test))?;
            Ok(Row {
                samples: Samples {
                    count: values.len(),
                    mean,
                    standard_deviation: sample_standard_deviation(&values),
                    values: Vec::new(),
                },
                ..row.clone()
            })
        })
        .collect::<Result<Vec<_>, String>>()?;

    let mut record = newest.clone();
    record.rows = rows;
    record.run_id = None;
    record.baseline_records = Some(records.len());
    Ok(record)
}

/// Classify the current measurement against the aggregated baseline.
pub fn classify(current: &Record, baseline: &Record) -> Classification {
    let threshold = current.threshold.clone().unwrap_or(Threshold {
        max_percent_regression: DEFAULT_MAX_PERCENT_REGRESSION,
        max_regression_seconds: DEFAULT_MAX_REGRESSION_SECONDS,
        max_percent_relative_standard_deviation: DEFAULT_MAX_PERCENT_RELATIVE_STANDARD_DEVIATION,
    });
    let baseline_rows: BTreeMap<&str, &Row> = baseline
        .rows
        .iter()
        .map(|row| (row.test.as_str(), row))
        .collect();

    let mut findings = Vec::new();
    let mut regression = false;
    let mut variance = false;
    let mut gated = 0usize;

    for row in current.gated_rows() {
        gated += 1;
        let Some(base) = baseline_rows.get(row.test.as_str()) else {
            regression = true;
            findings.push(Finding {
                test: row.test.clone(),
                kind: "missing-baseline".to_string(),
                detail: "no baseline row".to_string(),
            });
            continue;
        };
        if base.samples.mean <= 0.0 {
            regression = true;
            findings.push(Finding {
                test: row.test.clone(),
                kind: "invalid-baseline".to_string(),
                detail: "non-positive baseline".to_string(),
            });
            continue;
        }

        let limit = threshold.limit(base.samples.mean);
        let mean_over = row.samples.mean > limit;
        let rsd = if row.samples.mean > 0.0 {
            row.samples.standard_deviation / row.samples.mean * 100.0
        } else {
            0.0
        };
        let rsd_over = rsd > threshold.max_percent_relative_standard_deviation;

        if mean_over {
            if single_sample_outlier(&row.samples, limit) {
                variance = true;
                findings.push(Finding {
                    test: row.test.clone(),
                    kind: "single-sample-outlier".to_string(),
                    detail: format!(
                        "mean {:.4}s is over the {:.4}s limit from one outlier sample",
                        row.samples.mean, limit
                    ),
                });
            } else {
                regression = true;
                findings.push(Finding {
                    test: row.test.clone(),
                    kind: "mean-regression".to_string(),
                    detail: format!(
                        "mean {:.4}s is over the {:.4}s limit",
                        row.samples.mean, limit
                    ),
                });
            }
        }
        if rsd_over {
            variance = true;
            findings.push(Finding {
                test: row.test.clone(),
                kind: "rsd".to_string(),
                detail: format!(
                    "RSD {:.1}% is over the {:.1}% limit",
                    rsd, threshold.max_percent_relative_standard_deviation
                ),
            });
        }
    }

    let kind = if regression {
        Kind::Regression
    } else if variance {
        Kind::Variance
    } else if gated == 0 {
        Kind::Inconclusive
    } else {
        Kind::Pass
    };
    let retry = kind == Kind::Variance;
    let summary = match kind {
        Kind::Regression => "consistent regression; not retried".to_string(),
        Kind::Variance => "variance-only failure; one retry allowed".to_string(),
        Kind::Pass => "no gated row exceeds the thresholds".to_string(),
        Kind::Inconclusive => "no gated row was available to classify".to_string(),
    };

    Classification {
        kind,
        retry,
        summary,
        findings,
    }
}

/// A mean can cross the limit while only one sample is above it. That is noise
/// from one iteration, not a measured slowdown of the whole run.
fn single_sample_outlier(samples: &Samples, limit: f64) -> bool {
    if samples.values.len() < 2 {
        return false;
    }
    samples
        .values
        .iter()
        .filter(|value| **value > limit)
        .count()
        <= 1
}

/// Median of a small slice. An even count uses the mean of the two middle
/// values. The gate records at most three means, so the odd path is the norm.
pub fn median(values: &[f64]) -> Option<f64> {
    if values.is_empty() {
        return None;
    }
    let mut sorted = values.to_vec();
    sorted.sort_by(|left, right| left.partial_cmp(right).unwrap_or(Ordering::Equal));
    let middle = sorted.len() / 2;
    Some(if sorted.len() % 2 == 0 {
        (sorted[middle - 1] + sorted[middle]) / 2.0
    } else {
        sorted[middle]
    })
}

fn sample_standard_deviation(values: &[f64]) -> f64 {
    if values.len() < 2 {
        return 0.0;
    }
    let mean = values.iter().sum::<f64>() / values.len() as f64;
    let variance = values
        .iter()
        .map(|value| (value - mean).powi(2))
        .sum::<f64>()
        / (values.len() - 1) as f64;
    variance.sqrt()
}

#[cfg(test)]
mod tests {
    use super::{Classification, Kind, aggregate, classify, median};
    use crate::model::{
        Destination, LocalComputer, Record, Row, Runner, Samples, TargetDevice, Threshold,
    };

    fn record(means: &[f64]) -> Record {
        Record {
            schema: 2,
            suite: "stage".to_string(),
            configuration: "release".to_string(),
            rows: vec![Row {
                test: "StagePerformanceTests/testAggregateExtract()".to_string(),
                metric: "com.apple.dt.XCTMetric_Clock.time.monotonic".to_string(),
                arm: "extract".to_string(),
                fixture: "aggregate".to_string(),
                gated: true,
                samples: Samples::from_values(means.to_vec()).unwrap(),
            }],
            destination: destination(),
            runner: Runner {
                image: "xcode-27-20261123.0387.2".to_string(),
                xcode: "Xcode 27.2".to_string(),
                os: "macos".to_string(),
                architecture: "arm64".to_string(),
            },
            head_sha: Some("0123456789abcdef".to_string()),
            run_id: Some("1".to_string()),
            recorded_at: None,
            regime_version: None,
            key: None,
            threshold: Some(threshold()),
            baseline_records: None,
            median_baseline: None,
        }
    }

    fn threshold() -> Threshold {
        Threshold {
            max_percent_regression: 25.0,
            max_regression_seconds: 0.01,
            max_percent_relative_standard_deviation: 25.0,
        }
    }

    fn destination() -> Destination {
        Destination {
            local_computer: LocalComputer {
                bus_speed_mhz: 0,
                cpu_count: 1,
                cpu_kind: "Apple M1 (Virtual)".to_string(),
                cpu_speed_mhz: 0,
                logical_cpu_cores_per_package: 3,
                model_code: "VirtualMac2,1".to_string(),
                physical_cpu_cores_per_package: 3,
                platform_identifier: "com.apple.platform.macosx".to_string(),
            },
            target_device: TargetDevice {
                model_code: "VirtualMac2,1".to_string(),
                platform_identifier: "com.apple.platform.macosx".to_string(),
            },
            target_architecture: "arm64".to_string(),
        }
    }

    #[test]
    fn median_uses_the_middle_value() {
        assert_eq!(median(&[1.355, 0.590, 1.067]), Some(1.067));
        assert_eq!(median(&[2.0, 4.0]), Some(3.0));
        assert_eq!(median(&[]), None);
    }

    #[test]
    fn aggregate_compares_against_the_median_of_record_means() {
        let aggregate = aggregate(&[record(&[1.355]), record(&[0.590]), record(&[1.067])]).unwrap();

        assert_eq!(aggregate.rows[0].samples.mean, 1.067);
        assert_eq!(aggregate.baseline_records, Some(3));
        assert_eq!(aggregate.rows[0].samples.count, 3);
    }

    #[test]
    fn aggregate_accepts_a_single_record_for_an_old_baseline() {
        let aggregate = aggregate(&[record(&[0.060])]).unwrap();

        assert_eq!(aggregate.rows[0].samples.mean, 0.060);
        assert_eq!(aggregate.baseline_records, Some(1));
        assert_eq!(aggregate.rows[0].samples.count, 1);
    }

    #[test]
    fn classifies_an_rsd_breach_as_variance() {
        let baseline = record(&[0.060]);
        let current = record(&[0.060, 0.060, 0.060, 0.100]);

        let classification = classify(&current, &baseline);

        assert_eq!(classification.kind, Kind::Variance);
        assert!(classification.retry);
        assert!(
            classification
                .findings
                .iter()
                .any(|finding| finding.kind == "rsd")
        );
    }

    #[test]
    fn classifies_a_single_sample_outlier_as_variance() {
        let baseline = record(&[0.100]);
        let current = record(&[0.100, 0.100, 0.100, 0.500]);

        let classification = classify(&current, &baseline);

        assert_eq!(classification.kind, Kind::Variance);
        assert!(classification.retry);
        assert!(
            classification
                .findings
                .iter()
                .any(|finding| finding.kind == "single-sample-outlier")
        );
    }

    #[test]
    fn classifies_a_broad_slowdown_as_regression() {
        let baseline = record(&[0.100]);
        let current = record(&[0.200, 0.200, 0.200, 0.200]);

        let classification = classify(&current, &baseline);

        assert_eq!(classification.kind, Kind::Regression);
        assert!(!classification.retry);
        assert!(
            classification
                .findings
                .iter()
                .any(|finding| finding.kind == "mean-regression")
        );
    }

    // Mirrors the enforce step: only these finding kinds describe the 25
    // percent comparison. Any other kind is a structural failure.
    fn enforce_warns(classification: &Classification) -> bool {
        let comparison = ["mean-regression", "single-sample-outlier", "rsd"];
        let structural = classification
            .findings
            .iter()
            .any(|finding| !comparison.contains(&finding.kind.as_str()));
        !structural && matches!(classification.kind, Kind::Regression | Kind::Variance)
    }

    #[test]
    fn a_missing_baseline_is_a_structural_failure_not_a_warning() {
        let baseline = {
            let mut record = record(&[0.100]);
            record.rows.clear();
            record
        };
        let current = record(&[0.200, 0.200, 0.200, 0.200]);

        let classification = classify(&current, &baseline);

        assert_eq!(classification.kind, Kind::Regression);
        assert!(
            classification
                .findings
                .iter()
                .any(|finding| finding.kind == "missing-baseline")
        );
        assert!(!enforce_warns(&classification));
    }

    #[test]
    fn an_invalid_baseline_is_a_structural_failure_not_a_warning() {
        let baseline = record(&[0.0]);
        let current = record(&[0.200, 0.200, 0.200, 0.200]);

        let classification = classify(&current, &baseline);

        assert_eq!(classification.kind, Kind::Regression);
        assert!(
            classification
                .findings
                .iter()
                .any(|finding| finding.kind == "invalid-baseline")
        );
        assert!(!enforce_warns(&classification));
    }

    #[test]
    fn classifies_a_record_without_gated_rows_as_inconclusive() {
        let baseline = record(&[0.100]);
        let mut current = record(&[0.100]);
        current.rows.clear();

        let classification = classify(&current, &baseline);

        assert_eq!(classification.kind, Kind::Inconclusive);
        assert!(!classification.retry);
    }

    #[test]
    fn classifies_a_measurement_inside_the_limits_as_pass() {
        let baseline = record(&[0.100]);
        let current = record(&[0.101, 0.102, 0.103]);

        let classification = classify(&current, &baseline);

        assert_eq!(classification.kind, Kind::Pass);
        assert!(!classification.retry);
    }
}
