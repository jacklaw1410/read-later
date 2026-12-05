use crate::model::Record;

pub fn markdown(current: &Record, baseline: Option<&Record>, outcome: &str) -> String {
    let mut text = String::from("## Native benchmark gate\n\n");
    if let Some(baseline) = baseline {
        let delta = if baseline.samples.mean > 0.0 {
            (current.samples.mean - baseline.samples.mean) / baseline.samples.mean * 100.0
        } else {
            0.0
        };
        text.push_str("| | Baseline | Current |\n");
        text.push_str("| --- | ---: | ---: |\n");
        text.push_str(&format!(
            "| Mean | {:.4} s | {:.4} s ({:+.2}%) |\n",
            baseline.samples.mean, current.samples.mean, delta
        ));
        text.push_str(&format!(
            "| Standard deviation | {:.4} s | {:.4} s |\n",
            baseline.samples.standard_deviation, current.samples.standard_deviation
        ));
        text.push_str(&format!(
            "| Samples | {} | {} |\n",
            baseline.samples.count, current.samples.count
        ));
    } else {
        text.push_str(&format!(
            "| | Current |\n| --- | ---: |\n| Mean | {:.4} s |\n| Standard deviation | {:.4} s |\n| Samples | {} |\n",
            current.samples.mean, current.samples.standard_deviation, current.samples.count
        ));
    }
    text.push_str(&format!(
        "\nFixture: `{}`  \nRunner: `{}` / `{}` / `{}`  \nDestination: `{}` (`{}`)  \nNative gate: **{}**\n",
        current.fixture,
        current.runner.image,
        current.runner.xcode,
        current.runner.architecture,
        current.destination.target_device.model_code,
        current.destination.target_architecture,
        outcome.to_uppercase(),
    ));
    text
}

#[cfg(test)]
mod tests {
    use super::markdown;
    use crate::model::{Destination, LocalComputer, Record, Runner, Samples, TargetDevice};

    fn record(mean: f64) -> Record {
        Record {
            schema: 1,
            test: "ExtractPerformanceTests/testExtract()".to_string(),
            metric: "com.apple.dt.XCTMetric_Clock.time.monotonic".to_string(),
            fixture: "005-great-work.html".to_string(),
            samples: Samples {
                count: 20,
                mean,
                standard_deviation: 0.001,
                values: vec![mean],
            },
            destination: Destination {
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
            },
            runner: Runner {
                image: "macos-15".to_string(),
                xcode: "Xcode 16.4".to_string(),
                os: "macos".to_string(),
                architecture: "arm64".to_string(),
            },
            head_sha: None,
            run_id: None,
            recorded_at: None,
            threshold: None,
        }
    }

    #[test]
    fn reports_the_delta() {
        let text = markdown(&record(0.055), Some(&record(0.05)), "fail");
        assert!(text.contains("(+10.00%)"));
        assert!(text.contains("**FAIL**"));
    }

    #[test]
    fn reports_a_first_run_without_a_baseline() {
        let text = markdown(&record(0.05), None, "measured");
        assert!(text.contains("| Mean | 0.0500 s |"));
    }
}
