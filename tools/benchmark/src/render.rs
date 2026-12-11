use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::fs;
use std::path::{Path, PathBuf};

use crate::model::{Destination, Manifest, Record, Threshold};

/// Xcode only consults a shared baseline for the destination whose UUID is
/// listed in `Info.plist`. One destination is enough for the pinned CI runner.
const DESTINATION_UUID: &str = "A4B5B2D1-1A2E-4A62-9F7A-3C6D5E8B9F01";

/// A baseline is usable only when every gated row in the manifest has a
/// measured row. A partial record would leave the missing tests unbaselined
/// and let XCTest pass them without a comparison.
pub fn ensure_gated_rows(record: &Record, manifest: &Manifest) -> Result<(), String> {
    if manifest.suite != record.suite {
        return Err(format!(
            "manifest suite {} does not match record suite {}",
            manifest.suite, record.suite
        ));
    }
    let missing: Vec<&str> = manifest
        .rows
        .iter()
        .filter(|row| row.gated)
        .filter(|row| {
            !record.rows.iter().any(|measured| {
                measured.gated
                    && measured.test == row.test
                    && measured.arm == row.arm
                    && measured.fixture == row.fixture
            })
        })
        .map(|row| row.test.as_str())
        .collect();
    if missing.is_empty() {
        Ok(())
    } else {
        Err(format!(
            "the baseline has no gated row for: {}",
            missing.join(", ")
        ))
    }
}

pub fn render(
    record: &Record,
    project: &Path,
    target: &str,
    destination: &Destination,
    threshold: &Threshold,
) -> Result<PathBuf, String> {
    let target_uuid = target_uuid(&project.join("project.pbxproj"), target)?;
    let bundle = project
        .join("xcshareddata")
        .join("xcbaselines")
        .join(format!("{target_uuid}.xcbaseline"));
    fs::create_dir_all(&bundle)
        .map_err(|error| format!("cannot create {}: {error}", bundle.display()))?;

    fs::write(bundle.join("Info.plist"), info_plist(destination))
        .map_err(|error| format!("cannot write Info.plist: {error}"))?;
    let baseline = baseline_plist(record, threshold)?;
    let baseline_path = bundle.join(format!("{DESTINATION_UUID}.plist"));
    fs::write(&baseline_path, baseline)
        .map_err(|error| format!("cannot write {}: {error}", baseline_path.display()))?;
    Ok(baseline_path)
}

/// The baseline bundle is named after the target's object ID in the project.
pub fn target_uuid(pbxproj: &Path, target: &str) -> Result<String, String> {
    let text = fs::read_to_string(pbxproj)
        .map_err(|error| format!("cannot read {}: {error}", pbxproj.display()))?;
    let marker = format!("/* {target} */ = {{");
    for line in text.lines() {
        let Some(index) = line.find(&marker) else {
            continue;
        };
        let id = line[..index].trim();
        if id.len() == 24 && id.chars().all(|character| character.is_ascii_hexdigit()) {
            return Ok(id.to_string());
        }
    }
    Err(format!(
        "cannot find target {target} in {}; did xcodegen run?",
        pbxproj.display()
    ))
}

fn info_plist(destination: &Destination) -> String {
    let computer = &destination.local_computer;
    let device = &destination.target_device;
    format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>runDestinationsByUUID</key>
	<dict>
		<key>{uuid}</key>
		<dict>
			<key>localComputer</key>
			<dict>
				<key>busSpeedInMHz</key>
				<integer>{bus_speed}</integer>
				<key>cpuCount</key>
				<integer>{cpu_count}</integer>
				<key>cpuKind</key>
				<string>{cpu_kind}</string>
				<key>cpuSpeedInMHz</key>
				<integer>{cpu_speed}</integer>
				<key>logicalCPUCoresPerPackage</key>
				<integer>{logical}</integer>
				<key>modelCode</key>
				<string>{model}</string>
				<key>physicalCPUCoresPerPackage</key>
				<integer>{physical}</integer>
				<key>platformIdentifier</key>
				<string>{platform}</string>
			</dict>
			<key>targetArchitecture</key>
			<string>{architecture}</string>
			<key>targetDevice</key>
			<dict>
				<key>modelCode</key>
				<string>{device_model}</string>
				<key>platformIdentifier</key>
				<string>{device_platform}</string>
			</dict>
		</dict>
	</dict>
</dict>
</plist>
"#,
        uuid = DESTINATION_UUID,
        bus_speed = computer.bus_speed_mhz,
        cpu_count = computer.cpu_count,
        cpu_kind = escape(&computer.cpu_kind),
        cpu_speed = computer.cpu_speed_mhz,
        logical = computer.logical_cpu_cores_per_package,
        model = escape(&computer.model_code),
        physical = computer.physical_cpu_cores_per_package,
        platform = escape(&computer.platform_identifier),
        architecture = escape(&destination.target_architecture),
        device_model = escape(&device.model_code),
        device_platform = escape(&device.platform_identifier),
    )
}

fn baseline_plist(record: &Record, threshold: &Threshold) -> Result<String, String> {
    let display_name = match record.head_sha.as_deref() {
        Some(sha) => format!("{} main {}", record.suite, &sha[..sha.len().min(12)]),
        None => format!("{} baseline", record.suite),
    };

    let mut classes: BTreeMap<String, BTreeMap<String, BTreeMap<String, f64>>> = BTreeMap::new();
    for row in record.gated_rows() {
        let (class, method) = row.baseline_names()?;
        classes
            .entry(class)
            .or_default()
            .entry(method)
            .or_default()
            .insert(row.metric.clone(), row.samples.mean);
    }

    let mut text = String::from(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>classNames</key>
	<dict>
"#,
    );
    for (class, methods) in classes {
        writeln!(text, "\t\t<key>{}</key>\n\t\t<dict>", escape(&class))
            .map_err(|error| error.to_string())?;
        for (method, metrics) in methods {
            writeln!(text, "\t\t\t<key>{}</key>\n\t\t\t<dict>", escape(&method))
                .map_err(|error| error.to_string())?;
            for (metric, mean) in metrics {
                writeln!(
                    text,
                    "\t\t\t\t<key>{}</key>\n\t\t\t\t<dict>\
                     \n\t\t\t\t\t<key>baselineAverage</key>\
                     \n\t\t\t\t\t<real>{mean:.9}</real>\
                     \n\t\t\t\t\t<key>baselineIntegrationDisplayName</key>\
                     \n\t\t\t\t\t<string>{}</string>\
                     \n\t\t\t\t\t<key>maxPercentRegression</key>\
                     \n\t\t\t\t\t<real>{:.2}</real>\
                     \n\t\t\t\t\t<key>maxPercentRelativeStandardDeviation</key>\
                     \n\t\t\t\t\t<real>{:.2}</real>\
                     \n\t\t\t\t\t<key>maxRegression</key>\
                     \n\t\t\t\t\t<real>{:.9}</real>\
                     \n\t\t\t\t</dict>",
                    escape(&metric),
                    escape(&display_name),
                    threshold.max_percent_regression,
                    threshold.max_percent_relative_standard_deviation,
                    threshold.max_regression_seconds,
                )
                .map_err(|error| error.to_string())?;
            }
            text.push_str("\t\t\t</dict>\n");
        }
        text.push_str("\t\t</dict>\n");
    }
    text.push_str("\t</dict>\n</dict>\n</plist>\n");
    Ok(text)
}

fn escape(value: &str) -> String {
    value
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&apos;")
}

#[cfg(test)]
mod tests {
    use super::{baseline_plist, ensure_gated_rows, info_plist, target_uuid};
    use crate::model::{
        Destination, LocalComputer, Manifest, ManifestRow, Record, Row, Runner, Samples,
        TargetDevice, Threshold,
    };
    use std::fs;

    fn record() -> Record {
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
                samples: Samples {
                    count: 2,
                    mean: 0.052,
                    standard_deviation: 0.001,
                    values: vec![0.051, 0.053],
                },
            }],
            destination: destination(),
            runner: Runner {
                image: "macos-15".to_string(),
                xcode: "Xcode 16.4".to_string(),
                os: "macos".to_string(),
                architecture: "arm64".to_string(),
            },
            head_sha: Some("0123456789abcdef".to_string()),
            run_id: None,
            recorded_at: None,
            regime_version: None,
            key: None,
            threshold: None,
            baseline_records: None,
            median_baseline: None,
        }
    }

    fn manifest() -> Manifest {
        Manifest {
            schema: 1,
            suite: "stage".to_string(),
            configuration: "release".to_string(),
            harness: Default::default(),
            rows: vec![ManifestRow {
                test: "StagePerformanceTests/testAggregateExtract()".to_string(),
                metric: "com.apple.dt.XCTMetric_Clock.time.monotonic".to_string(),
                arm: "extract".to_string(),
                fixture: "aggregate".to_string(),
                gated: true,
            }],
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

    #[test]
    fn renders_the_native_baseline() {
        let plist = baseline_plist(
            &record(),
            &Threshold {
                max_percent_regression: 25.0,
                max_regression_seconds: 0.01,
                max_percent_relative_standard_deviation: 25.0,
            },
        )
        .unwrap();
        assert!(plist.contains("<key>baselineAverage</key>"));
        assert!(plist.contains("<real>0.052000000</real>"));
        assert!(plist.contains("com.apple.dt.XCTMetric_Clock.time.monotonic"));
        assert!(plist.contains("<key>maxRegression</key>"));
        assert!(plist.contains("<key>maxPercentRelativeStandardDeviation</key>"));
        assert!(plist.contains("<real>25.00</real>"));
        assert!(plist.contains("<key>testAggregateExtract()</key>"));
    }

    #[test]
    fn renders_an_effectively_unbounded_but_loadable_gate_baseline() {
        let plist = baseline_plist(
            &record(),
            &Threshold {
                max_percent_regression: 1_000_000_000.0,
                max_regression_seconds: 1_000_000_000.0,
                max_percent_relative_standard_deviation: 1_000_000_000.0,
            },
        )
        .unwrap();
        assert!(plist.contains("<key>baselineAverage</key>"));
        assert!(plist.contains("<real>0.052000000</real>"));
        assert!(plist.contains("<key>maxPercentRegression</key>"));
        assert!(plist.contains("<real>1000000000.00</real>"));
        assert!(plist.contains("<key>maxRegression</key>"));
        assert!(plist.contains("<real>1000000000.000000000</real>"));
        assert!(plist.contains("<key>maxPercentRelativeStandardDeviation</key>"));
        assert!(plist.contains("<real>1000000000.00</real>"));
    }

    #[test]
    fn accepts_a_baseline_with_every_gated_row() {
        ensure_gated_rows(&record(), &manifest()).unwrap();
    }

    #[test]
    fn rejects_a_baseline_missing_a_gated_row() {
        let mut manifest = manifest();
        manifest.rows.push(ManifestRow {
            test: "StagePerformanceTests/testAggregatePlan()".to_string(),
            metric: "com.apple.dt.XCTMetric_Clock.time.monotonic".to_string(),
            arm: "plan".to_string(),
            fixture: "aggregate".to_string(),
            gated: true,
        });
        let error = ensure_gated_rows(&record(), &manifest).unwrap_err();
        assert!(error.contains("StagePerformanceTests/testAggregatePlan()"));
    }

    #[test]
    fn renders_a_destination_fingerprint() {
        let plist = info_plist(&destination());
        assert!(plist.contains("<key>runDestinationsByUUID</key>"));
        assert!(plist.contains("<string>Mac14,2</string>"));
        assert!(plist.contains("<string>arm64</string>"));
    }

    #[test]
    fn finds_the_target_object_id() {
        let directory = std::env::temp_dir().join(format!("benchmark-{}", std::process::id()));
        fs::create_dir_all(&directory).unwrap();
        let pbxproj = directory.join("project.pbxproj");
        fs::write(
            &pbxproj,
            "objects = {\n\tABCDEF0123456789ABCDEF01 /* ReadLaterPerformanceTests */ = {\n\t\tisa = PBXNativeTarget;\n\t};\n};\n",
        )
        .unwrap();
        assert_eq!(
            target_uuid(&pbxproj, "ReadLaterPerformanceTests").unwrap(),
            "ABCDEF0123456789ABCDEF01"
        );
        let _ = fs::remove_dir_all(&directory);
    }
}
