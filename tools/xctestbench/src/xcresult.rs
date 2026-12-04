use serde_json::Value;

/// Read the measurements for one test and metric from
/// `xcrun xcresulttool get test-results metrics --format json`.
pub fn measurements(json: &Value, test_filter: &str, metric: &str) -> Result<Vec<f64>, String> {
    let tests = json
        .as_array()
        .or_else(|| json.get("tests").and_then(Value::as_array))
        .ok_or_else(|| "the metrics file is not a list of tests".to_string())?;

    let matching: Vec<&Value> = tests
        .iter()
        .filter(|test| {
            test.get("testIdentifier")
                .and_then(Value::as_str)
                .is_some_and(|identifier| test_matches(identifier, test_filter))
        })
        .collect();

    if matching.is_empty() {
        let seen: Vec<&str> = tests
            .iter()
            .filter_map(|test| test.get("testIdentifier").and_then(Value::as_str))
            .collect();
        return Err(format!(
            "no test matched {test_filter}; available tests: {}",
            if seen.is_empty() {
                "(none)".to_string()
            } else {
                seen.join(", ")
            }
        ));
    }

    let mut values = Vec::new();
    for test in matching {
        let runs = test
            .get("testRuns")
            .and_then(Value::as_array)
            .ok_or_else(|| "the matched test has no testRuns".to_string())?;
        for run in runs {
            let Some(metrics) = run.get("metrics").and_then(Value::as_array) else {
                continue;
            };
            for value in metrics {
                if value.get("identifier").and_then(Value::as_str) != Some(metric) {
                    continue;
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
    Ok(values)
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
    use super::measurements;
    use serde_json::json;

    #[test]
    fn reads_values_across_test_runs() {
        let json = json!([
            {
                "testIdentifier": "ExtractPerformanceTests/testExtract()",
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
        let values = measurements(
            &json,
            "ExtractPerformanceTests/testExtract",
            "com.apple.dt.XCTMetric_Clock.time.monotonic",
        )
        .unwrap();
        assert_eq!(values, vec![0.02, 0.03, 0.04]);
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
