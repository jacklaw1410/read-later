mod align;
mod detect;
mod record;

use std::path::{Path, PathBuf};
use std::process::ExitCode;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let result = match args.first().map(String::as_str) {
        Some("record") => cmd_record(&args[1..]),
        Some("onsets") => cmd_onsets(&args[1..]),
        Some("align") => cmd_align(&args[1..]),
        Some("gen") => cmd_gen(&args[1..]),
        _ => Err(USAGE.to_string()),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("{message}");
            ExitCode::FAILURE
        }
    }
}

const USAGE: &str = "usage:
  devicebench record --seconds S --out FILE.wav [--device NAME]
  devicebench onsets --wav FILE.wav [--min 0.01]
  devicebench align --telemetry FILE.jsonl --wav FILE.wav [--session ID] [--silence 0.3] [--clock-session ID] [--click-factor 8] [--quiet-factor 1.5] [--wall] [--stop-window 0.5]
  devicebench align --oplog FILE.jsonl ...        (legacy alias for --telemetry)
  devicebench gen --out FILE.wav --times 1.0,2.0 --seconds S [--rate 48000]";

const SPACING_TOLERANCE: f64 = 0.03;

const CLUSTER_GAP: f64 = 0.05;

const QUIET_WINDOW: f64 = 6.0;

const SCRUB_QUIET_S: f64 = 0.05;

const SCRUB_STOP_WINDOW_S: f64 = 0.5;

const UTTERANCE_QUIET_S: f64 = 0.05;
const UTTERANCE_WINDOW_S: f64 = 0.5;

#[derive(Clone, Copy)]
struct Levels {
    click: f32,
    silence: f32,
    silence_s: f64,
    quiet_factor: f32,
    stop_window_s: f64,
}

fn flag<'a>(args: &'a [String], name: &str) -> Option<&'a str> {
    args.windows(2).find(|w| w[0] == name).map(|w| w[1].as_str())
}

fn required<'a>(args: &'a [String], name: &str) -> Result<&'a str, String> {
    flag(args, name).ok_or_else(|| format!("missing {name}\n{USAGE}"))
}

fn number(args: &[String], name: &str, default: f64) -> Result<f64, String> {
    match flag(args, name) {
        None => Ok(default),
        Some(raw) => raw.parse().map_err(|_| format!("{name} must be a number, got {raw}")),
    }
}

fn cmd_record(args: &[String]) -> Result<(), String> {
    let seconds = number(args, "--seconds", 0.0)?;
    if seconds <= 0.0 {
        return Err(format!("--seconds must be above zero\n{USAGE}"));
    }
    let out = PathBuf::from(required(args, "--out")?);
    let started = record::record(seconds, &out, flag(args, "--device"))?;
    println!("recorded {seconds} s to {} started_unix {started:.3}", out.display());
    Ok(())
}

fn cmd_onsets(args: &[String]) -> Result<(), String> {
    let (samples, rate) = record::read_wav(Path::new(required(args, "--wav")?))?;
    let env = detect::Envelope::new(&samples, rate, 1.0);
    let floor = detect::noise_floor(&env, 0.5);
    let min = number(args, "--min", 0.01)? as f32;
    let thr = detect::threshold(floor, min);
    println!("# noise floor {floor:.6}, threshold {thr:.6}");
    for t in detect::onsets(&env, thr) {
        println!("{t:.4}");
    }
    Ok(())
}

fn cmd_align(args: &[String]) -> Result<(), String> {
    let telemetry_path = flag(args, "--telemetry")
        .or_else(|| flag(args, "--oplog"))
        .ok_or_else(|| format!("missing --telemetry\n{USAGE}"))?;
    let telemetry = std::fs::read_to_string(telemetry_path).map_err(|e| e.to_string())?;
    let events = align::parse_telemetry(&telemetry);
    let (samples, rate) = record::read_wav(Path::new(required(args, "--wav")?))?;
    let env = detect::Envelope::new(&samples, rate, 1.0);
    let floor = detect::noise_floor(&env, 0.5);
    let click_factor = number(args, "--click-factor", 8.0)? as f32;
    let levels = Levels {
        click: detect::threshold_factor(floor, click_factor, 0.01),
        silence: detect::silence_level(floor),
        silence_s: number(args, "--silence", 0.3)?,
        quiet_factor: number(args, "--quiet-factor", 1.5)? as f32,
        stop_window_s: number(args, "--stop-window", SCRUB_STOP_WINDOW_S)?,
    };
    eprintln!(
        "# noise floor {floor:.6}, click threshold {:.6}, silence floor level {:.6}, quiet factor {}",
        levels.click, levels.silence, levels.quiet_factor
    );
    let all_onsets = detect::collapse(&detect::onsets(&env, levels.click), CLUSTER_GAP);
    if let Some(clock) = flag(args, "--clock-session") {
        return align_by_wall(&events, &env, &all_onsets, clock, flag(args, "--session"), levels);
    }

    let sessions: Vec<String> = match flag(args, "--session") {
        Some(id) => vec![id.to_string()],
        None => align::sessions_with_markers(&events),
    };
    if sessions.is_empty() {
        return Err("no marker.request events in the telemetry log".into());
    }

    println!("session,event,phone_t,rec_t,response_ms,silence_level");
    let started = recording_start(Path::new(required(args, "--wav")?));
    let wall_only = args.iter().any(|a| a == "--wall");
    for session in sessions {
        let offset = if wall_only {
            started
                .and_then(|s| align::wall_offset(&events, &session, s))
                .ok_or_else(|| format!("session {session}: --wall needs the recording start stamp and one stamped event"))?
        } else {
            let markers = align::markers_for(&events, &session);
            let spacing = markers.windows(2).map(|w| w[1].0 - w[0].0).collect::<Vec<_>>();
            let clicks = align::match_clicks(&markers, &all_onsets, SPACING_TOLERANCE)
                .ok_or_else(|| format!("session {session}: clicks not found in the recording (spacing {spacing:?})"))?;
            let fit = align::align(&markers, &clicks)?;
            if let Some(predicted) = started.and_then(|s| align::wall_offset(&events, &session, s)) {
                eprintln!(
                    "# session {session}: wall-clock offset {predicted:.4} s, click fit differs by {:+.1} ms",
                    (fit.offset - predicted) * 1000.0
                );
            }
            eprintln!(
                "# session {session}: offset {:.4} s (phone to recording), clock error {:.1} ms over clicks 2 to {}, click 1 residual {:+.1} ms",
                fit.offset,
                fit.spread * 1000.0,
                fit.clicks,
                fit.first_residual * 1000.0
            );
            print_residuals(&markers, &clicks, fit.offset, false);
            fit.offset
        };
        eprintln!("# session {session}: using offset {offset:.4} s ({})", if wall_only { "wall clock" } else { "clicks" });

        for e in events.iter().filter(|e| e.session == session) {
            if !matches!(e.event.as_str(), "tap.play" | "tap.pause" | "scrub.begin" | "scrub.commit" | "speech.utterance_start") {
                continue;
            }
            let rec_t = e.t + offset;
            print_event(&env, &session, e, rec_t, levels);
        }
    }
    Ok(())
}

fn align_by_wall(
    events: &[align::TelemetryEvent],
    env: &detect::Envelope,
    onsets: &[f64],
    clock: &str,
    only: Option<&str>,
    levels: Levels,
) -> Result<(), String> {
    let markers = align::markers_wall_for(events, clock);
    if markers.is_empty() {
        return Err(format!("clock session {clock}: no marker.request events with a stamp"));
    }
    let spacing = markers.windows(2).map(|w| w[1].0 - w[0].0).collect::<Vec<_>>();
    let clicks = align::match_clicks(&markers, onsets, SPACING_TOLERANCE)
        .ok_or_else(|| format!("clock session {clock}: clicks not found in the recording (spacing {spacing:?})"))?;
    let fit = align::align(&markers, &clicks)?;
    eprintln!(
        "# clock session {clock}: offset {:.4} s (wall clock to recording), clock error {:.1} ms over clicks 2 to {}, click 1 residual {:+.1} ms",
        fit.offset,
        fit.spread * 1000.0,
        fit.clicks,
        fit.first_residual * 1000.0
    );
    print_residuals(&markers, &clicks, fit.offset, true);

    println!("session,event,phone_t,rec_t,response_ms,silence_level");
    let sessions: Vec<String> = match only {
        Some(id) => vec![id.to_string()],
        None => align::sessions_in(events),
    };
    for session in sessions {
        for e in events.iter().filter(|e| e.session == session) {
            if !matches!(e.event.as_str(), "tap.play" | "tap.pause" | "scrub.begin" | "scrub.commit" | "speech.utterance_start") {
                continue;
            }
            let Some(wall) = align::wall_seconds(&e.iso) else {
                continue;
            };
            let rec_t = wall + fit.offset;
            print_event(env, &session, e, rec_t, levels);
        }
    }
    Ok(())
}

fn recording_start(wav: &Path) -> Option<f64> {
    let text = std::fs::read_to_string(wav.with_extension("json")).ok()?;
    serde_json::from_str::<serde_json::Value>(&text)
        .ok()?
        .get("started_unix")?
        .as_f64()
}

fn print_residuals(markers: &[(f64, f64)], clicks: &[f64], offset: f64, wall: bool) {
    for (i, (marker, onset)) in markers.iter().zip(clicks.iter()).enumerate() {
        let (time, latency) = *marker;
        let residual = (*onset - (time + latency + offset)) * 1000.0;
        let label = if wall { "wall" } else { "phone" };
        eprintln!("# click {} ({label} clock): residual {residual:+.1} ms", i + 1);
    }
}

fn print_event(env: &detect::Envelope, session: &str, e: &align::TelemetryEvent, rec_t: f64, levels: Levels) {
    let (response, level) = respond(env, &e.event, rec_t, levels);
    if e.event == "scrub.commit" && response.is_none() {
        explain_scrub(env, rec_t, levels);
    }
    let response_ms = response.map(|r| format!("{:.1}", (r - rec_t) * 1000.0)).unwrap_or_else(|| "none".into());
    println!("{session},{},{:.4},{rec_t:.4},{response_ms},{level}", e.event, e.t);
}

fn explain_scrub(env: &detect::Envelope, rec_t: f64, levels: Levels) {
    let level = quiet_level(env, rec_t, levels);
    let note = match detect::silence_after(env, rec_t, level, SCRUB_QUIET_S) {
        None => "no quiet run of at least 0.05 s after the commit".to_string(),
        Some(stop) => {
            let after = format!(
                "first quiet run starts {:.3} s after the commit",
                stop - rec_t
            );
            match detect::sound_after(env, stop, level) {
                Some(_) => after,
                None => format!("{after}; no sound follows it"),
            }
        }
    };
    eprintln!("# scrub at {rec_t:.4} s: no restart within {} s; {note}", levels.stop_window_s);
}

fn respond(env: &detect::Envelope, event: &str, rec_t: f64, levels: Levels) -> (Option<f64>, String) {
    match event {
        "tap.pause" => {
            let level = quiet_level(env, rec_t, levels);
            (detect::silence_after(env, rec_t, level, levels.silence_s), format!("{level:.6}"))
        }
        "scrub.commit" => {
            let level = quiet_level(env, rec_t, levels);
            (
                detect::resumed_after(env, rec_t, level, SCRUB_QUIET_S, levels.stop_window_s),
                format!("{level:.6}"),
            )
        }
        "scrub.begin" => {
            let level = quiet_level(env, rec_t, levels);
            (
                detect::silence_after(env, rec_t, level, SCRUB_QUIET_S),
                format!("{level:.6}"),
            )
        }
        "speech.utterance_start" => {
            let level = quiet_level(env, rec_t, levels);
            (
                detect::onset_after_quiet(env, rec_t, UTTERANCE_WINDOW_S, level, UTTERANCE_QUIET_S),
                format!("{level:.6}"),
            )
        }
        _ => (detect::sound_after(env, rec_t, levels.click), String::new()),
    }
}

fn quiet_level(env: &detect::Envelope, rec_t: f64, levels: Levels) -> f32 {
    let quiet = detect::quantile(env, rec_t, QUIET_WINDOW, 0.10);
    (quiet * levels.quiet_factor).max(levels.silence)
}

fn cmd_gen(args: &[String]) -> Result<(), String> {
    let out = PathBuf::from(required(args, "--out")?);
    let seconds = number(args, "--seconds", 5.0)?;
    let rate = number(args, "--rate", 48_000.0)? as u32;
    let times: Vec<f64> = required(args, "--times")?
        .split(',')
        .map(|t| t.trim().parse::<f64>().map_err(|_| format!("bad time {t}")))
        .collect::<Result<_, _>>()?;
    let mut samples = vec![0.0f32; (seconds * rate as f64) as usize];
    for at in times {
        let start = (at * rate as f64) as usize;
        let len = rate as usize / 100;
        for i in 0..len {
            if let Some(slot) = samples.get_mut(start + i) {
                *slot = (0.8 * (2.0 * std::f64::consts::PI * 1000.0 * i as f64 / rate as f64).sin()) as f32;
            }
        }
    }
    record::write_wav(&out, &samples, rate)?;
    println!("wrote {} ({seconds} s)", out.display());
    Ok(())
}

#[cfg(test)]
mod baseline_repro_tests {

    use super::*;
    use std::path::Path;

    struct Case {
        wav: &'static str,
        csv: &'static str,
        click_factor: f32,
        strict_play: bool,
    }

    fn median(values: &[f64]) -> f64 {
        let mut sorted = values.to_vec();
        sorted.sort_by(|v: &f64, w: &f64| v.partial_cmp(w).unwrap());
        (sorted[sorted.len() / 2 - 1] + sorted[sorted.len() / 2]) / 2.0
    }

    fn check_case(case: &Case) -> bool {
        if !Path::new(case.wav).exists() || !Path::new(case.csv).exists() {
            eprintln!("baseline_repro: skip {} (files absent)", case.csv);
            return false;
        }
        let (samples, rate) = record::read_wav(Path::new(case.wav)).expect("wav");
        let env = detect::Envelope::new(&samples, rate, 1.0);
        let floor = detect::noise_floor(&env, 0.5);
        let levels = Levels {
            click: detect::threshold_factor(floor, case.click_factor, 0.01),
            silence: detect::silence_level(floor),
            silence_s: 0.3,
            quiet_factor: 1.5,
            stop_window_s: SCRUB_STOP_WINDOW_S,
        };
        eprintln!(
            "baseline_repro: {} floor {floor:.6} click {:.6} silence {:.6}",
            case.wav, levels.click, levels.silence
        );
        let text = std::fs::read_to_string(case.csv).expect("csv");
        let mut bad = 0;
        let mut pauses = Vec::new();
        for (n, line) in text.lines().enumerate() {
            if n == 0 {
                continue;
            }
            let col: Vec<&str> = line.split(',').collect();
            let (event, rec_t, filed_ms, filed_level) =
                (col[1], col[3].parse::<f64>().unwrap(), col[4], col[5]);
            let (response, level) = respond(&env, event, rec_t, levels);
            if event != "tap.play" {
                assert_eq!(level, filed_level, "{} row {n}: silence level", case.csv);
            }
            let filed = if filed_ms == "none" {
                None
            } else {
                Some(filed_ms.parse::<f64>().unwrap())
            };
            let got = response.map(|r| (r - rec_t) * 1000.0);
            let ok = match (got, filed) {
                (None, None) => true,
                (Some(g), Some(f)) => (g - f).abs() <= 0.06,
                _ => false,
            };
            let strict = event != "tap.play" || case.strict_play;
            if event == "tap.pause" {
                if let Some(f) = filed {
                    pauses.push(f);
                }
            }
            if !ok && strict {
                bad += 1;
                eprintln!(
                    "baseline_repro: {} row {n} {event} rec_t {rec_t}: filed {filed_ms}, got {got:?}",
                    case.csv
                );
            } else if event == "tap.play" && !case.strict_play {
                eprintln!(
                    "baseline_repro: {} row {n} play rec_t {rec_t}: filed {filed_ms}, got {got:?} (info only)",
                    case.csv
                );
            }
        }
        if !pauses.is_empty() {
            eprintln!(
                "baseline_repro: {} pause median {:.1} ms over {} pauses",
                case.csv,
                median(&pauses),
                pauses.len()
            );
        }
        assert_eq!(bad, 0, "{} mismatches in {}", bad, case.csv);
        true
    }

    #[test]
    fn baseline_numbers_reproduce_from_recordings() {
        let cases = [
            Case {
                wav: "/tmp/m2-rerun.wav",
                csv: "/tmp/rr4-43C4625A.csv",
                click_factor: 8.0,
                strict_play: false,
            },
            Case {
                wav: "/tmp/m2-rerun.wav",
                csv: "/tmp/rr-3.csv",
                click_factor: 8.0,
                strict_play: false,
            },
            Case {
                wav: "/tmp/m4-rerun6.wav",
                csv: "/tmp/m4-rerun6-final.csv",
                click_factor: 8.0,
                strict_play: true,
            },
            Case {
                wav: "/tmp/m4-rerun4.wav",
                csv: "/tmp/m4-rerun4-f2.csv",
                click_factor: 2.0,
                strict_play: true,
            },
        ];
        let mut ran = 0;
        for case in &cases {
            if check_case(case) {
                ran += 1;
            }
        }
        eprintln!("baseline_repro: {ran} of {} cases ran", cases.len());
    }

    #[test]
    fn filed_m2_medians_match_the_csvs() {
        for (csv, want) in [("/tmp/rr-3.csv", 133.4), ("/tmp/rr4-43C4625A.csv", 172.9)] {
            if !Path::new(csv).exists() {
                eprintln!("baseline_repro: skip median check for {csv}");
                continue;
            }
            let text = std::fs::read_to_string(csv).unwrap();
            let pauses: Vec<f64> = text
                .lines()
                .skip(1)
                .filter_map(|line| {
                    let col: Vec<&str> = line.split(',').collect();
                    (col[1] == "tap.pause").then(|| col[4].parse().unwrap())
                })
                .collect();
            assert_eq!(pauses.len(), 12, "{csv} must hold one 12-pause batch");
            assert!((median(&pauses) - want).abs() < 0.05, "{csv} median");
        }
    }
}
