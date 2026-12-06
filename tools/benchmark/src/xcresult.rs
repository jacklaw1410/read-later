use serde_json::Value;

/// One metric selected from the result bundle. `identifier` is the value Xcode
/// writes into a baseline, which can differ from the manifest's selector.
#[derive(Debug)]
pub struct Measurement {
    pub identifier: String,
    pub values: Vec<f64>,
}

/// Read the measurements for one test and metric from
/// `xcrun xcresulttool get test-results metrics --format json`.
///
/// `metric` matches the exact metric identifier, a display name such as
/// `launch`, or the last dotted component of a signpost metric identifier.
pub fn measurements(json: &Value, test_filter: &str, metric: &str) -> Result<Measurement, String> {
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

    let mut identifier = None;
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
    Ok(Measurement {
        identifier: identifier.unwrap_or_else(|| metric.to_string()),
        values,
    })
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
    use super::measurements;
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
    fn rejects_an_unknown_metric() {
        let json = json!([{
            "testIdentifier": "Tests/testOne()",
            "testRuns": [{"metrics": [{"identifier": "other", "measurements": [{"value": 1.0}]}]}]
        }]);
        let error = measurements(&json, "Tests/testOne()", "missing").unwrap_err();
        assert!(error.contains("available metrics: other"));
    }
}
