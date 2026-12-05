use std::process::Command;

use crate::model::{Destination, LocalComputer, TargetDevice};

/// Fingerprint the machine the way Xcode keys an XCTest baseline. The
/// renderer uses the same values for its `Info.plist`, so the baseline is
/// selected on this destination.
pub fn destination() -> Result<Destination, String> {
    if !cfg!(target_os = "macos") {
        return Err(
            "cannot fingerprint a destination on this platform; pass --destination".to_string(),
        );
    }
    let model_code = sysctl("hw.model").unwrap_or_else(|| "unknown".to_string());
    let architecture = if cfg!(target_arch = "aarch64") {
        "arm64".to_string()
    } else if cfg!(target_arch = "x86_64") {
        "x86_64".to_string()
    } else {
        std::env::consts::ARCH.to_string()
    };
    Ok(Destination {
        local_computer: LocalComputer {
            bus_speed_mhz: sysctl_u64("hw.busfrequency_max")
                .or_else(|| sysctl_u64("hw.busfrequency"))
                .unwrap_or(0),
            cpu_count: sysctl_u64("hw.packages").unwrap_or(1),
            cpu_kind: sysctl("machdep.cpu.brand_string")
                .filter(|value| !value.is_empty())
                .unwrap_or_else(|| model_code.clone()),
            cpu_speed_mhz: sysctl_u64("hw.cpufrequency_max")
                .or_else(|| sysctl_u64("hw.cpufrequency"))
                .unwrap_or(0),
            logical_cpu_cores_per_package: sysctl_u64("hw.logicalcpu").unwrap_or(1),
            model_code: model_code.clone(),
            physical_cpu_cores_per_package: sysctl_u64("hw.physicalcpu").unwrap_or(1),
            platform_identifier: "com.apple.platform.macosx".to_string(),
        },
        target_device: TargetDevice {
            model_code,
            platform_identifier: "com.apple.platform.macosx".to_string(),
        },
        target_architecture: architecture,
    })
}

fn sysctl(name: &str) -> Option<String> {
    let output = Command::new("sysctl").args(["-n", name]).output().ok()?;
    if !output.status.success() {
        return None;
    }
    let value = String::from_utf8(output.stdout).ok()?;
    Some(value.trim().to_string())
}

fn sysctl_u64(name: &str) -> Option<u64> {
    sysctl(name)?.parse().ok()
}
