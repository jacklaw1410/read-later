# telemetrybench

Turns read-later telemetry into one benchmark record, compares it with a rolling
baseline, and verifies an artefact that came from a privileged workflow. This is
the only code that reads a baseline or decides pass/fail.

```text
telemetrybench run     --app <ReadLater.app> --mode launch|interactions [--text <file>]
                       [--samples N] [--warmups N] --telemetry <dir> [--timeout S]
telemetrybench result  --probe <jsonl> [--interactions <dir>] [--launch <dir>]
                       --runner-image <id> --head-sha <sha> [--json] [--out <file>]
telemetrybench compare --current <json> [--baseline <json>] [--accepted <json>]
                       [--mode gate|record] [--markdown <file>] [--latest-out <file>]
                       [--result-out <file>]
telemetrybench verify  --result <json> [--latest <json>] --head-sha <sha> [--allow-accept]
```

`run` is macOS-only. `result`, `compare` and `verify` build and test on Linux,
so parsing and judging stay portable. `run` owns `open -n -W`, the timeout and
the kill; never put process launch in YAML.

## run

| Mode | Launches | Arguments |
|---|---:|---|
| `interactions` | 1 | `--debug.preset=e2e`, `--debug.seedTextB64=<file>`, `--debug.interactions=<samples + warmups>`, `--debug.telemetryDir=<dir>/interactions` |
| `launch` | `samples + warmups` | `--debug.benchmarkExit=firstFrame`, `--debug.telemetryDir=<dir>/launch-<n>` |

The mode's own output is cleared first: `interactions/` or every `launch-*`
directory. A baseline or the other suite beside it is left alone. A launch that
does not write its expected mark is an error, and an app that overruns
`--timeout` (default 600 s for interactions, 30 s for one launch) is stopped
with SIGTERM then SIGKILL before the command fails.

## result

Reads `probe.sample` events from the stage JSONL, `benchmark.interaction` rows
and frame events from `<interactions>/telemetry.jsonl`, and each
`<launch>/telemetry.jsonl`. `--runner-image` is required. It fails when
sessions disagree on build, configuration, architecture, OS or commit, when an
explicitly named source has no telemetry, and when a build has no commit.

- Stage statistics are the probe's own p50/p95/min/max (`n = reps`).
- `config` keeps the requested sample counts (`--stage-samples`,
  `--interaction-samples`, `--launch-samples`). The observed count is each
  statistic's `n`; `compare` decides `insufficient`. A short artefact cannot
  lower its own requirement.
- `total` is derived from `extract + plan + sha256 + save + seed`; no probe
  `total` field is read. `library`, `record` and `read` are not summed.
- Interaction statistics are computed once from the measured rows. `play`,
  `pause`, `scrub`, `lookup.hit` and `lookup.miss` carry the driver's `ms`.
  The frame cross-checks (`tap.*`, `scrub.longestGap`) and the paired card
  metrics (`lookup.present`, `lookup.resume`) are derived from event stamps.
- Measured tap windows are paired with their measured play/pause row, so the
  extra resume tap and the warm-up taps are not counted. The driver's `ms` is
  cross-checked against the shipped `tap.*`, `lookup.start` and card events;
  the tolerance is 1 ms for play/pause and 50 ms or 75% for lookup, whichever
  is larger. A disagreement marks that row `unstable`.
- `launch.first_frame` is `launch.first_frame.t - launch.process_start.t`, with
  the first `launch_warmups` launches dropped.
- Every statistic is in milliseconds. Telemetry `t` is seconds and is converted
  once, here.

`current.json` is one record:

```json
{
  "schema": "rl-benchmark-2",
  "suite": "apple-telemetry",
  "head_sha": "abc1234",
  "recorded_at": "2026-11-30T16:00:00Z",
  "run": {"id": 1, "attempt": 1, "url": "..."},
  "runner": {"label": "macos-15", "image": "...", "os": "...", "arch": "arm64",
             "hw_model": "...", "xcode": "..."},
  "config": {"stage_build": "release", "launch_build": "debug", "stage_samples": 20,
             "stage_warmups": 2, "interaction_samples": 20, "interaction_warmups": 3,
             "launch_samples": 10, "launch_warmups": 2, "corpus": ["..."],
             "interaction_text": "fixtures/bench/interaction.txt", "voice": "scripted"},
  "fingerprints": {"suite": "sha256:...", "events": "sha256:..."},
  "metrics": {"005-great-work": {"words": 11822, "blocks": 235, "bytes": 77912,
              "nodes": 1830, "sentences": 400, "wpb": 50.3,
              "extract": {"unit": "ms", "n": 20, "p50": 53.0, "p95": 61.2,
                          "min": 50.1, "max": 70.4, "mad_p50": 0.0,
                          "drops": 0, "unstable": false},
              "total": {"unit": "ms", "n": 20, "p50": 95.8, "p95": 108.0,
                        "min": 92.0, "max": 120.0}}},
  "interactions": {"lookup.present": {"unit": "ms", "n": 40, "p50": 39.0, "p95": 44.0}},
  "launch": {"first_frame": {"unit": "ms", "n": 10, "p50": 371.2, "p95": 435.9}},
  "baseline": {},
  "history": [{"commit": "abc1234", "scope": "stage", "article": "005-great-work",
               "arm": "extract", "p50": 53.0, "p95": 61.2}],
  "status": "measured",
  "frames": "present",
  "sets": {"arms": ["..."], "events": ["..."], "interactions": ["..."], "launch": ["first_frame"]}
}
```

`sets` is required by `verify`: it lets `compare` print added and removed names
on a rebaseline and gives the verifier the observed event names. `baseline` and
`history` are filled by `compare` in record mode. `frames` is `present`,
`missing`, `partial` or `unknown`; a missing display link is a warning, not a
set change.

Fingerprints:

- `suite` covers the tool and derivation version, arms, components, the fixed
  interaction/launch series, sample counts, corpus page hashes, build
  configuration, fixture path and voice. It is the same for a stage-only and a
  full record, so separate jobs can share a baseline.
- `events` covers the observed event names and their field keys, minus
  `app.hide`, `app.return`, `audio.interruption`, `marker.request`,
  `frame.second`, `frame.tap_window`, `frame.scrub_window`, `speech.heartbeat`
  and `speech.word`. A record that reads only one source therefore has its own
  event fingerprint; run `result` once with all three sources when one record
  must gate all suites. A split stage/app workflow needs a combine step that
  passes the downloaded telemetry to one `result` call.

## CI

`.github/workflows/benchmark.yml` measures in two parallel `macos-15` jobs. Each
job uploads its raw telemetry and a `runner.json`, and never compares on its own.
A short Ubuntu job downloads both, checks that the runner metadata agrees, and
runs one `result` over the stage file, `interactions/` and the launch directories.
That single record is what `compare` judges. The split exists for wall clock; the
combine exists because the event fingerprint is observed-source specific.

The stage job caches SwiftPM output so a repeat run does not recompile the whole
package graph; `swift test` still rebuilds what the checkout changed. The app is
never cached, and its Debug build runs every time.

On `bootstrap` the summary lists the current stage and app measurements with no
baseline columns, so a first run is readable instead of showing one empty
bootstrap row. `compare` is `continue-on-error` for the report-only week: a
`fail` row appears in the step summary but does not turn the job red. The
workflow has no write credential. It reads `benchmarks/v1/latest.json` and
`records/accepted/<head-sha>.json` from the public bucket with `curl`, and a 404
is a normal `bootstrap`, not an error.

## Statistics

- Nearest-rank percentiles: p95 is the value at `ceil(0.95 * n) - 1`.
- Median, never mean.
- Drop a sample only when it is more than `3 * median`; report `drops`.
- More than two drops is `unstable`.
- `MAD / p50 > 0.5` is `unstable`; over `0.25` warns. `result` relaxes the MAD
  part below a 1 ms p50, where it measures timer quantisation; the threshold
  floor still gates those series.
- `n` is the kept count. `insufficient` counts `n + drops`, so two outliers in
  twenty measured samples are not mistaken for a short run.

## compare

```text
limit = max(baseline * factor, baseline + floor)
fail  = current > limit
warn  = not fail and current > baseline * 1.10
```

Stage p50 and every interaction/launch row gate. Stage p95 is warning-only.
`read` has no row: it proves the probe drives the shipped path.

| Status | Meaning | Exit (gate) | Exit (record) |
|---|---|---|---|
| `pass` | every gated row under its limit | 0 | 0 |
| `warn` | a row is above 10% but under its limit, or stage p95 is over | 0 | 0 |
| `bootstrap` | no baseline, or the runner/config changed | 0 | 0 |
| `regression` | a gated row is over its limit | 1 | 0 |
| `rebaseline` | a fingerprint, a baseline series, or a per-article arm changed | 1 | 0 |
| `unstable` | > 2 drops, MAD ratio over 0.5, or a cross-check disagreement | 1 | 1 |
| `insufficient` | fewer measured samples than the configured count | 1 | 1 |
| `accepted` | a matching accepted record suppressed a regression/rebaseline | 0 | 0 |

`bootstrap` is not an error: main records the first baseline from it. In record
mode, `regression` and `rebaseline` still write the new numbers, so main moves
forward. `unstable` and `insufficient` write nothing and leave the old
`latest.json` untouched.

The Markdown table is written before the process exits, including on failure.

## Baseline and accept

`latest.json` carries `metrics`, `interactions`, `launch`, `config`, `runner`,
`fingerprints`, `frames`, `baseline` and up to ten `history` rows per series.
A history row is `{commit, scope, article, arm, p50, p95}`; a rerun of one
commit replaces that commit's rows. A record mode run recomputes each
`baseline` entry as the median of the last five rows (p50 and p95 separately,
plus the MAD of p50). A config or runner change starts a fresh history.

An accepted record is JSON with at least:

```json
{"head_sha": "abc1234", "status": "regression", "reason": "runner image roll",
 "accepted_by": "reviewer"}
```

`compare --accepted` applies it only when `head_sha` matches the current record,
and only to `regression` or `rebaseline`. `--result-out` keeps that original
class in the written record, so `verify --allow-accept` can validate it.

## verify

Checks the size cap (1 MiB) on both `--result` and `--latest`, schema, exact
top-level keys, a real runner image, `head_sha`, status, known arms and
interaction/launch kinds, ordered numeric ranges, fingerprint shape, the
required declared sets, metrics against `config.corpus`, frame status and the
baseline/history ranges. `--allow-accept` accepts only a `regression` or
`rebaseline` record; a passing record is rejected.

## Tests

```bash
cargo test --manifest-path tools/telemetrybench/Cargo.toml
```

Portable tests cover percentile choice, the floor/factor crossover, total
derivation, fingerprint stability, compare statuses (including bootstrap,
accept, record-mode pointer safety) and every verifier rejection. The macOS
launch smoke test is ignored unless `TELEMETRYBENCH_APP` names a built app.
