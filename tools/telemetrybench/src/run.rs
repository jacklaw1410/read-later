//! Process launch for the app suites. This is the only place that owns the
//! app's lifetime; the YAML never launches or kills it.
//!
//! The whole module is portable for argument construction. The process work is
//! compiled only on macOS, where `open -n -W` exists.

use std::fs;
use std::path::{Path, PathBuf};

use base64::Engine as _;

use crate::events;
#[cfg(target_os = "macos")]
use std::process::Command;
#[cfg(target_os = "macos")]
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Launch,
    Interactions,
}

#[derive(Debug, Clone)]
pub struct Inputs {
    pub app: PathBuf,
    pub mode: Mode,
    pub text: Option<PathBuf>,
    pub samples: usize,
    pub warmups: usize,
    pub telemetry: PathBuf,
    pub timeout_seconds: u64,
}

pub fn run(inputs: &Inputs) -> Result<(), String> {
    #[cfg(not(target_os = "macos"))]
    {
        let _ = inputs;
        Err("run is only supported on macOS".to_string())
    }
    #[cfg(target_os = "macos")]
    {
        if inputs.samples == 0 {
            return Err("--samples must be at least one".to_string());
        }
        let iterations = inputs.samples + inputs.warmups;
        if inputs.mode == Mode::Interactions && inputs.warmups < 1 {
            return Err("interactions mode needs at least one warm-up".to_string());
        }
        if inputs.mode == Mode::Launch && inputs.samples < 2 {
            return Err("launch mode needs at least two measured launches".to_string());
        }
        if !inputs.app.exists() {
            return Err(format!("app not found at {}", inputs.app.display()));
        }
        fs::create_dir_all(&inputs.telemetry)
            .map_err(|error| format!("create {}: {error}", inputs.telemetry.display()))?;

        match inputs.mode {
            Mode::Interactions => {
                let directory = inputs.telemetry.join("interactions");
                if directory.exists() {
                    fs::remove_dir_all(&directory)
                        .map_err(|error| format!("clear {}: {error}", directory.display()))?;
                }
                run_interactions(inputs, iterations)
            }
            Mode::Launch => {
                clear_launch_dirs(&inputs.telemetry)?;
                run_launches(inputs, iterations)
            }
        }
    }
}

fn clear_launch_dirs(root: &Path) -> Result<(), String> {
    let entries =
        fs::read_dir(root).map_err(|error| format!("read {}: {error}", root.display()))?;
    for entry in entries {
        let entry = entry.map_err(|error| format!("read {}: {error}", root.display()))?;
        let path = entry.path();
        let Some(name) = path.file_name().and_then(|name| name.to_str()) else {
            continue;
        };
        if path.is_dir() && name.starts_with("launch-") {
            fs::remove_dir_all(&path)
                .map_err(|error| format!("clear {}: {error}", path.display()))?;
        }
    }
    Ok(())
}

fn run_interactions(inputs: &Inputs, iterations: usize) -> Result<(), String> {
    let text = inputs
        .text
        .as_ref()
        .ok_or_else(|| "interactions mode needs --text <file>".to_string())?;
    let bytes = fs::read(text).map_err(|error| format!("read {}: {error}", text.display()))?;
    let seed = base64::engine::general_purpose::STANDARD.encode(bytes);
    let directory = inputs.telemetry.join("interactions");
    fs::create_dir_all(&directory)
        .map_err(|error| format!("create {}: {error}", directory.display()))?;
    let arguments = interaction_arguments(inputs, iterations, &seed);
    launch_one(inputs, &arguments)?;
    let events = events::read_dir(&directory)?;
    if !events.iter().any(|event| event.event == "benchmark.done") {
        return Err("interaction launch ended without benchmark.done".to_string());
    }
    Ok(())
}

fn run_launches(inputs: &Inputs, iterations: usize) -> Result<(), String> {
    for index in 1..=iterations {
        let directory = inputs.telemetry.join(format!("launch-{index}"));
        fs::create_dir_all(&directory)
            .map_err(|error| format!("create {}: {error}", directory.display()))?;
        let arguments = launch_invocation(&inputs.app, &directory);
        launch_one(inputs, &arguments)?;
        let events = events::read_dir(&directory)?;
        if !events
            .iter()
            .any(|event| event.event == "launch.first_frame")
        {
            return Err(format!("launch {index} ended without launch.first_frame"));
        }
    }
    Ok(())
}

pub fn interaction_arguments(inputs: &Inputs, iterations: usize, seed: &str) -> Vec<String> {
    let directory = inputs.telemetry.join("interactions");
    vec![
        "-n".to_string(),
        "-W".to_string(),
        inputs.app.display().to_string(),
        "--args".to_string(),
        "--debug.preset=e2e".to_string(),
        format!("--debug.seedTextB64={seed}"),
        format!("--debug.interactions={iterations}"),
        format!("--debug.warmups={}", inputs.warmups),
        format!("--debug.telemetryDir={}", directory.display()),
        format!("--debug.storeDir={}", directory.join("store").display()),
    ]
}

pub fn launch_invocation(app: &Path, directory: &Path) -> Vec<String> {
    vec![
        "-n".to_string(),
        "-W".to_string(),
        app.display().to_string(),
        "--args".to_string(),
        "--debug.benchmarkExit=firstFrame".to_string(),
        format!("--debug.telemetryDir={}", directory.display()),
    ]
}

#[cfg(target_os = "macos")]
fn launch_one(inputs: &Inputs, arguments: &[String]) -> Result<(), String> {
    let mut child = Command::new("open")
        .args(arguments)
        .spawn()
        .map_err(|error| format!("launch open: {error}"))?;
    let deadline = Instant::now() + Duration::from_secs(inputs.timeout_seconds);
    loop {
        match child.try_wait() {
            Ok(Some(status)) if status.success() => return Ok(()),
            Ok(Some(status)) => {
                kill_app(&inputs.app);
                return Err(format!("open exited with {status}"));
            }
            Ok(None) => {}
            Err(error) => return Err(format!("wait for open: {error}")),
        }
        if Instant::now() >= deadline {
            kill_app(&inputs.app);
            let _ = child.kill();
            let _ = child.wait();
            return Err(format!(
                "app did not exit within {} s; stopped it",
                inputs.timeout_seconds
            ));
        }
        std::thread::sleep(Duration::from_millis(100));
    }
}

#[cfg(target_os = "macos")]
fn kill_app(app: &Path) {
    let binary = app.join("Contents/MacOS/ReadLater").display().to_string();
    let pattern = escape_regex(&binary);
    let _ = Command::new("pkill").arg("-f").arg(&pattern).status();
    std::thread::sleep(Duration::from_millis(500));
    let _ = Command::new("pkill")
        .arg("-9")
        .arg("-f")
        .arg(&pattern)
        .status();
}

fn escape_regex(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for ch in value.chars() {
        if "\\.^$|()[]{}*+?".contains(ch) {
            out.push('\\');
        }
        out.push(ch);
    }
    out
}

#[cfg(not(target_os = "macos"))]
fn launch_one(_inputs: &Inputs, _arguments: &[String]) -> Result<(), String> {
    Err("run is only supported on macOS".to_string())
}

#[cfg(test)]
mod tests {
    use super::{Inputs, Mode, interaction_arguments, launch_invocation};
    use std::path::{Path, PathBuf};

    fn inputs() -> Inputs {
        Inputs {
            app: PathBuf::from("/tmp/ReadLater.app"),
            mode: Mode::Interactions,
            text: Some(PathBuf::from("fixtures/bench/interaction.txt")),
            samples: 20,
            warmups: 3,
            telemetry: PathBuf::from("/tmp/bench-telemetry"),
            timeout_seconds: 600,
        }
    }

    #[test]
    fn interaction_arguments_carry_the_seeded_fixture() {
        let args = interaction_arguments(&inputs(), 23, "YWJj");
        assert!(args.contains(&"--debug.preset=e2e".to_string()));
        assert!(args.contains(&"--debug.interactions=23".to_string()));
        assert!(args.contains(&"--debug.seedTextB64=YWJj".to_string()));
        assert!(args.contains(&"--debug.warmups=3".to_string()));
        assert!(
            args.iter()
                .any(|arg| arg == "--debug.telemetryDir=/tmp/bench-telemetry/interactions")
        );
        assert!(
            args.iter()
                .any(|arg| arg == "--debug.storeDir=/tmp/bench-telemetry/interactions/store")
        );
    }

    #[test]
    fn launch_arguments_exit_at_the_first_frame() {
        let args = launch_invocation(
            Path::new("/tmp/ReadLater.app"),
            Path::new("/tmp/out/launch-1"),
        );
        assert_eq!(args[0], "-n");
        assert_eq!(args[2], "/tmp/ReadLater.app");
        assert!(
            args.iter()
                .any(|arg| arg == "--debug.benchmarkExit=firstFrame")
        );
        assert!(
            args.iter()
                .any(|arg| arg == "--debug.telemetryDir=/tmp/out/launch-1")
        );
    }

    #[test]
    fn the_kill_pattern_escapes_regex_characters() {
        assert_eq!(
            super::escape_regex("/tmp/Read.Later[1]/Contents/MacOS/ReadLater"),
            "/tmp/Read\\.Later\\[1\\]/Contents/MacOS/ReadLater"
        );
    }

    #[test]
    fn clearing_launches_keeps_the_other_suite() {
        let root =
            std::env::temp_dir().join(format!("telemetrybench-clear-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(root.join("interactions")).unwrap();
        std::fs::create_dir_all(root.join("launch-1")).unwrap();
        std::fs::write(root.join("interactions/telemetry.jsonl"), "{}").unwrap();
        std::fs::write(root.join("baseline.json"), "{}").unwrap();
        super::clear_launch_dirs(&root).unwrap();
        assert!(root.join("interactions/telemetry.jsonl").exists());
        assert!(root.join("baseline.json").exists());
        assert!(!root.join("launch-1").exists());
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn the_launcher_refuses_off_macos() {
        let error = super::run(&inputs()).unwrap_err();
        assert!(error.contains("macOS"));
    }

    #[cfg(target_os = "macos")]
    #[test]
    #[ignore = "needs a built ReadLater.app on a macOS runner"]
    fn a_launch_collects_telemetry() {
        let app = std::env::var("TELEMETRYBENCH_APP").expect("TELEMETRYBENCH_APP");
        let directory = std::env::temp_dir().join("telemetrybench-launch-smoke");
        let inputs = Inputs {
            app: PathBuf::from(app),
            mode: Mode::Launch,
            text: None,
            samples: 2,
            warmups: 0,
            telemetry: directory.clone(),
            timeout_seconds: 30,
        };
        super::run(&inputs).unwrap();
        let first = events::read_dir(&directory.join("launch-1")).unwrap();
        assert!(
            first
                .iter()
                .any(|event| event.event == "launch.first_frame")
        );
    }
}
