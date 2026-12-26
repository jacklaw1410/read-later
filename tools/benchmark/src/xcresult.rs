use std::collections::BTreeSet;

use serde_json::Value;

#[derive(Debug)]
pub struct Measurement {
    pub identifier: String,
    pub values: Vec<f64>,
}

/// Failed tests named by an xcresult summary (`get test-results summary`).
/// The metrics document carries no pass/fail field, so a failed run's
/// samples are indistinguishable there: the summary is the only place a
/// failure is recorded, and the exporter must not ingest it.
pub fn measurements_excluding(
    json: &Value,
    test_filter: &str,
    metric: &str,
    failed_tests: &BTreeSet<String>,
) -> Result<Measurement, String> {
    match measurements_if_present(json, test_filter, metric, failed_tests)? {
        Some(measurement) => Ok(measurement),
        None => {
            let tests = metrics_tests(json)?;
            let seen: Vec<&str> = tests
                .iter()
                .filter_map(|test| test.get("testIdentifier").and_then(Value::as_str))
                .collect();
            Err(format!(
                "no test matched {test_filter}; available tests: {}",
                if seen.is_empty() {
                    "(none)".to_string()
                } else {
                    seen.join(", ")
                }
            ))
        }
    }
}

/// Like [`measurements_excluding`], but returns `None` when no test in
/// the metrics document matches the filter. Sharded exports use this to
/// keep only the rows whose tests ran in their shard.
pub fn measurements_if_present(
    json: &Value,
    test_filter: &str,
    metric: &str,
    failed_tests: &BTreeSet<String>,
) -> Result<Option<Measurement>, String> {
    let tests = metrics_tests(json)?;

    let matching: Vec<&Value> = tests
        .iter()
        .filter(|test| {
            !failure_marker(test)
                && test
                    .get("testIdentifier")
                    .and_then(Value::as_str)
                    .is_some_and(|identifier| {
                        test_matches(identifier, test_filter)
                            && !failed_tests
                                .iter()
                                .any(|failed| test_matches(identifier, failed))
                    })
        })
        .collect();

    if matching.is_empty() {
        return Ok(None);
    }

    let mut identifier = None;
    let mut values = Vec::new();
    for test in matching {
        let runs = test
            .get("testRuns")
            .and_then(Value::as_array)
            .ok_or_else(|| "the matched test has no testRuns".to_string())?;
        for run in runs {
            if failure_marker(run) {
                continue;
            }
            let Some(metrics) = run.get("metrics").and_then(Value::as_array) else {
                continue;
            };
            for value in metrics {
                if !metric_matches(value, metric) {
                    continue;
                }
                if identifier.is_none() {
                    identifier = value
                        .get("identifier")
                        .and_then(Value::as_str)
                        .map(str::to_string);
                }
                if let Some(measurements) = value.get("measurements").and_then(Value::as_array) {
                    for measurement in measurements {
                        if let Some(number) = measurement.as_f64() {
                            values.push(number);
                        } else if let Some(number) =
                            measurement.get("value").and_then(Value::as_f64)
                        {
                            values.push(number);
                        }
                    }
                }
                if let Some(numbers) = value.get("values").and_then(Value::as_array) {
                    values.extend(numbers.iter().filter_map(Value::as_f64));
                }
            }
        }
    }

    if values.is_empty() {
        let seen: Vec<&str> = tests
            .iter()
            .flat_map(|test| {
                test.get("testRuns")
                    .and_then(Value::as_array)
                    .into_iter()
                    .flatten()
                    .filter_map(|run| run.get("metrics").and_then(Value::as_array))
                    .flatten()
                    .filter_map(|metric| metric.get("identifier").and_then(Value::as_str))
            })
            .collect();
        return Err(format!(
            "metric {metric} has no measurements; available metrics: {}",
            if seen.is_empty() {
                "(none)".to_string()
            } else {
                seen.join(", ")
            }
        ));
    }
    Ok(Some(Measurement {
        identifier: identifier.unwrap_or_else(|| metric.to_string()),
        values,
    }))
}

fn metrics_tests(json: &Value) -> Result<&[Value], String> {
    json.as_array()
        .map(Vec::as_slice)
        .or_else(|| {
            json.get("tests")
                .and_then(Value::as_array)
                .map(Vec::as_slice)
        })
        .ok_or_else(|| "the metrics file is not a list of tests".to_string())
}

fn failure_marker(value: &Value) -> bool {
    if value.get("failed").and_then(Value::as_bool) == Some(true) {
        return true;
    }
    ["result", "status", "state", "outcome", "testRunResult"]
        .iter()
        .filter_map(|key| value.get(*key).and_then(Value::as_str))
        .any(|text| text.to_ascii_lowercase().contains("fail"))
}

pub fn failed_tests(summary: &Value) -> BTreeSet<String> {
    let mut failed = BTreeSet::new();
    for key in ["testFailures", "failures"] {
        if let Some(failures) = summary.get(key).and_then(Value::as_array) {
            for failure in failures {
                if let Some(identifier) = failure_identifier(failure) {
                    failed.insert(identifier);
                }
            }
        }
    }
    collect_failures(summary, &mut failed);
    failed
}

/// Identity of one failed test in a summary record, in the schema's own
/// priority: `testIdentifierString` is the required string identity; the
/// integer `testIdentifier` is deprecated and must never be read as one.
/// Fallbacks: the class/method path of `testIdentifierURL`, then
/// `targetName`/`testName`, then — for documents written before the string
/// field existed — a string `testIdentifier`.
fn failure_identifier(failure: &Value) -> Option<String> {
    if let Some(identifier) = failure.get("testIdentifierString").and_then(Value::as_str) {
        return Some(identifier.to_string());
    }
    if let Some(url) = failure.get("testIdentifierURL").and_then(Value::as_str) {
        let path = url.split("://").nth(1).unwrap_or(url);
        let segments: Vec<&str> = path.split('/').filter(|s| !s.is_empty()).collect();
        if segments.len() >= 2 {
            return Some(format!(
                "{}/{}",
                segments[segments.len() - 2],
                segments[segments.len() - 1]
            ));
        }
        if let Some(segment) = segments.last() {
            return Some(segment.to_string());
        }
    }
    if let Some(name) = failure.get("testName").and_then(Value::as_str) {
        if name.contains('/') {
            return Some(name.to_string());
        }
        if let Some(target) = failure.get("targetName").and_then(Value::as_str) {
            return Some(format!("{target}/{name}"));
        }
        return Some(name.to_string());
    }
    failure
        .get("testIdentifier")
        .and_then(Value::as_str)
        .map(str::to_string)
}

fn collect_failures(value: &Value, failed: &mut BTreeSet<String>) {
    match value {
        Value::Object(map) => {
            let is_failure = map.contains_key("failureText")
                || map.contains_key("failureMessage")
                || map.contains_key("failure");
            if is_failure && let Some(identifier) = failure_identifier(value) {
                failed.insert(identifier);
            }
            for child in map.values() {
                collect_failures(child, failed);
            }
        }
        Value::Array(items) => {
            for item in items {
                collect_failures(item, failed);
            }
        }
        _ => {}
    }
}

fn metric_matches(metric: &Value, selector: &str) -> bool {
    let identifier = metric.get("identifier").and_then(Value::as_str);
    if identifier == Some(selector) {
        return true;
    }
    let named = metric
        .get("displayName")
        .and_then(Value::as_str)
        .or_else(|| metric.get("name").and_then(Value::as_str));
    if named == Some(selector) {
        return true;
    }
    identifier.is_some_and(|identifier| identifier.rsplit('.').next() == Some(selector))
}

fn test_matches(identifier: &str, filter: &str) -> bool {
    let identifier = identifier.trim_end_matches("()");
    let filter = filter.trim_end_matches("()");
    identifier == filter
        || identifier.ends_with(&format!("/{filter}"))
        || identifier.rsplit('.').next() == Some(filter)
}

#[cfg(test)]
mod tests {
    use super::measurements_excluding;
    use std::collections::BTreeSet;

    fn measurements(
        json: &serde_json::Value,
        test: &str,
        metric: &str,
    ) -> Result<super::Measurement, String> {
        measurements_excluding(json, test, metric, &BTreeSet::new())
    }
    use serde_json::json;

    #[test]
    fn reads_values_across_test_runs() {
        let json = json!([
            {
                "testIdentifier": "StagePerformanceTests/testAggregateExtract()",
                "testRuns": [
                    {"metrics": [{
                        "identifier": "com.apple.dt.XCTMetric_Clock.time.monotonic",
                        "measurements": [0.02, 0.03]
                    }]},
                    {"metrics": [{
                        "identifier": "com.apple.dt.XCTMetric_Clock.time.monotonic",
                        "measurements": [0.04]
                    }]}
                ]
            }
        ]);
        let measurement = measurements(
            &json,
            "StagePerformanceTests/testAggregateExtract",
            "com.apple.dt.XCTMetric_Clock.time.monotonic",
        )
        .unwrap();
        assert_eq!(
            measurement.identifier,
            "com.apple.dt.XCTMetric_Clock.time.monotonic"
        );
        assert_eq!(measurement.values, vec![0.02, 0.03, 0.04]);
    }

    #[test]
    fn matches_a_signpost_by_display_name() {
        let json = json!([{
            "testIdentifier": "LaunchPerformanceTests/testLaunchPerformance()",
            "testRuns": [{"metrics": [{
                "identifier": "com.apple.dt.XCTMetric_OSSignpost",
                "displayName": "launch",
                "measurements": [0.5]
            }]}]
        }]);
        let measurement = measurements(
            &json,
            "LaunchPerformanceTests/testLaunchPerformance()",
            "launch",
        )
        .unwrap();
        assert_eq!(measurement.identifier, "com.apple.dt.XCTMetric_OSSignpost");
        assert_eq!(measurement.values, vec![0.5]);
    }

    #[test]
    fn a_failed_test_named_by_the_summary_is_not_ingested() {
        use super::{failed_tests, measurements_excluding};
        let metrics = json!([{
            "testIdentifier": "JourneyPerformanceTests/testJourney027Hn()",
            "testRuns": [{"metrics": [{
                "identifier": "com.apple.dt.XCTMetric_Clock.time.monotonic",
                "measurements": [0.02, 0.03]
            }]}]
        }]);
        let summary = json!({
            "result": "Failed",
            "failedTests": 1,
            "testFailures": [{
                "testIdentifier": 14,
                "testIdentifierString": "JourneyPerformanceTests/testJourney027Hn()",
                "testName": "testJourney027Hn()",
                "targetName": "ReadLaterPerformanceTests",
                "failureText": "journey failed on 027-hn: extract produced no blocks",
                "testIdentifierURL": "test://com.apple.dt.xctest.toolchain.signature/foo/JourneyPerformanceTests/testJourney027Hn()"
            }]
        });
        let failed = failed_tests(&summary);
        assert_eq!(
            failed,
            ["JourneyPerformanceTests/testJourney027Hn()"]
                .into_iter()
                .map(str::to_string)
                .collect()
        );
        let error = measurements_excluding(
            &metrics,
            "JourneyPerformanceTests/testJourney027Hn()",
            "com.apple.dt.XCTMetric_Clock.time.monotonic",
            &failed,
        )
        .unwrap_err();
        assert!(error.contains("no test matched"), "{error}");
    }

    #[test]
    fn a_run_marked_failed_is_skipped() {
        let json = json!([{
            "testIdentifier": "StagePerformanceTests/testAggregateExtract()",
            "testRuns": [
                {"result": "Failed", "metrics": [{
                    "identifier": "com.apple.dt.XCTMetric_Clock.time.monotonic",
                    "measurements": [9.9]
                }]},
                {"metrics": [{
                    "identifier": "com.apple.dt.XCTMetric_Clock.time.monotonic",
                    "measurements": [0.04]
                }]}
            ]
        }]);
        let measurement = measurements(
            &json,
            "StagePerformanceTests/testAggregateExtract",
            "com.apple.dt.XCTMetric_Clock.time.monotonic",
        )
        .unwrap();
        assert_eq!(measurement.values, vec![0.04]);
    }

    #[test]
    fn rejects_an_unknown_metric() {
        let json = json!([{
            "testIdentifier": "Tests/testOne()",
            "testRuns": [{"metrics": [{"identifier": "other", "measurements": [{"value": 1.0}]}]}]
        }]);
        let error = measurements(&json, "Tests/testOne()", "missing").unwrap_err();
        assert!(error.contains("available metrics: other"));
    }
}
