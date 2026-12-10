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
                       [--result-out <file>] [--force] [--override-key <key>]
telemetrybench verify  --result <json> [--latest <json>] [--override <json>]
                       [--interactions <dir>] --head-sha <sha> [--allow-accept]
telemetrybench accept  --result <json> --accepted-by <login> --reason <text>
                       --run <url> --out <file>
telemetrybench override --result <json> --run-id <id> --run-url <url>
                       --reason <text> --actor <login> --out <file>
telemetrybench schema  [--out <file>]
```

`run` is macOS-only. `result`, `compare`, `verify`, `accept`, `override` and
`schema` build and test on Linux, so parsing and judging stay portable. `run`
owns `open -n -W`, the timeout and the kill; never put process launch in YAML.

## run

| Mode | Launches | Arguments |
|---|---:|---|
| `interactions` | 1 | `--debug.preset=e2e`, `--debug.seedTextB64=<file>`, `--debug.interactions=<samples + warmups>`, `--debug.warmups=<interaction-warmups>`, `--debug.telemetryDir=<dir>/interactions`, `--debug.storeDir=<dir>/interactions/store` |
| `launch` | `samples + warmups` | `--debug.benchmarkExit=firstFrame`, `--debug.telemetryDir=<dir>/launch-<n>` |

The interaction count is the `<samples + warmups>` total and must exceed the
warmup count. `--debug.interactions` accepts 4 to 10000 and
`--debug.warmups` accepts 0 to 1000 (default 3). The warmup count is passed
separately so the driver discards the same leading iterations the result reader
discards. The store lives under `interactions/store`, not Application Support,
so a benchmark run never writes the user store.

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
  `pause`, `scrub`, `speed.apply`, `lookup.hit` and `lookup.miss` carry the
  driver's `ms`.
  The frame cross-checks (`tap.*`, `scrub.longestGap`) and the paired card
  metrics (`lookup.present`, `lookup.resume`) are derived from event stamps.
- Measured tap windows are paired with their measured play/pause row, so the
  extra resume tap and the warm-up taps are not counted. The driver's `ms` is
  cross-checked against the shipped `tap.*`, `lookup.start` and card events;
  the tolerance is 1 ms for play/pause and 50 ms or 75% for lookup, whichever
  is larger. A disagreement marks that row `unstable`.
- `counters` records each measured frame window and the frames inside it whose
  gap is strictly greater than 16.68 ms, one 60 Hz frame period. `n` is the
  measured window count and `over` is the total over-budget frames, so three
  late frames in one window count three. Taps use the same pairing as
  `tap.tapToState`, so warm-ups and the resume tap are excluded; scrub, speed
  and playback windows are counted after the warm-ups. All four counters are
  reference rows: their window count and run-to-run spread are too small for a
  relative limit to decide a pass.
- Frame windows carry `gapsMs`, the ordered adjacent-frame gaps in
  milliseconds. Taps, scrubs, speed changes and sustained playback also carry
  `framesToState` when a state change exists. Telemetry without these fields
  still parses and falls back to `longestGapMs`.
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
                          "unstable": false},
              "total": {"unit": "ms", "n": 20, "p50": 95.8, "p95": 108.0,
                        "min": 92.0, "max": 120.0}},
              "all": {"extract": {"unit": "ms", "n": 4, "p50": 52.4, "p95": 66.1,
                                  "min": 40.0, "max": 108.1, "mad_p50": 0.0,
                                  "unstable": false}}},
  "interactions": {"lookup.present": {"unit": "ms", "n": 40, "p50": 39.0, "p95": 44.0}},
  "counters": {"tap.framesOverBudget": {"n": 20, "over": 3},
               "scrub.framesOverBudget": {"n": 20, "over": 0}},
  "launch": {"first_frame": {"unit": "ms", "n": 10, "p50": 371.2, "p95": 435.9}},
  "baseline": {},
  "history": [{"commit": "abc1234", "scope": "stage", "article": "005-great-work",
               "arm": "extract", "p50": 53.0, "p95": 61.2}],
  "status": "measured",
  "frames": "present",
  "sets": {"arms": ["..."], "events": ["..."], "interactions": ["..."], "launch": ["first_frame"]}
}
```

`sets` is required by `verify`: it lets `compare` note added and removed names
and gives the verifier the observed event names. `baseline` and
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
  `frame.second`, `frame.tap_window`, `frame.scrub_window`,
  `frame.speed_window`, `frame.playback_window`, `speech.heartbeat`
  and `speech.word`. A record that reads only one source therefore has its own
  event fingerprint; run `result` once with all three sources when one record
  must gate all suites. A split stage/app workflow needs a combine step that
  passes the downloaded telemetry to one `result` call.

## CI

`.github/workflows/benchmark-telemetry.yml` runs the stage suite twice on separate
`macos-15` runners and the app suite once. It is retired from pull request and
main-push triggers and runs only by manual `workflow_dispatch` for diagnostics;
the pull-request performance gate is the native XCTest workflow in
`benchmark.yml`. Deletion of this workflow and its acceptance path remains with
the retirement ticket, #130. Each job uploads its raw telemetry and
a `runner.json`, and never compares on its own. A short Ubuntu job keeps the
stage attempt with the lower geometric mean of the gated arm p50s, checks that
the runner metadata agrees, and runs one `result` over the kept stage file,
`interactions/` and the launch directories. That single record is what `compare`
judges. The split exists for wall clock; the combine exists because the event
fingerprint is observed-source specific; the second stage attempt exists
because a shared runner host can be much slower with the same code.

The stage job caches SwiftPM output so a repeat run does not recompile the whole
package graph; `swift test` still rebuilds what the checkout changed. The app is
never cached, and its Debug build runs every time.

GitHub can rotate the macOS image between the stage and app jobs. That is a
context note, not a failure: the record uses the stage values and the comparison
continues, with a workflow warning that names the keys that differ.

The workflow has no write credential. It reads `benchmarks/v1/latest.json` and
`records/accepted/<sha>.json` from the public bucket with `curl`. Only a
`404` means bootstrap or no acceptance; any other HTTP status fails the job
rather than silently turning the gate off. The judge (`result` and `compare`) is
built from the checked-out commit; that checkout supplies the measured code and
the corpus hashes, and its `tools/telemetrybench` tests run in the same job.

A dispatch on `main` sets `BENCH_MODE=record`: regression and rebaseline keep
the new numbers, while unstable and short runs write no pointer. A dispatch on
another branch sets `gate`: a `fail` row is a red check.

On `bootstrap` the summary lists the current stage and app measurements with no
baseline columns, so a first run is readable instead of showing one empty
bootstrap row.

`.github/workflows/benchmark-baseline.yml` runs after a successful `benchmark`
run on `main` (`workflow_run`, event `push` or `workflow_dispatch`). It checks
out `main`, downloads `benchmark-result`, re-judges the record against the
freshest pointer, verifies both files, writes `records/main/<sha>.json` without
overwriting an existing record, and publishes `latest.json` last. It runs in the
`benchmark-write` environment.

The same workflow has a dispatch-only `force-record` path for an owner. It
records one existing successful run for a reviewed head that is an ancestor of
`main`, requires a non-empty reason and `force: true`, re-judges with
`compare --mode record --force`, and writes `records/overrides/<sha>.json`. The
pointer names that sidecar in `override` and is still written last. A pull
request cannot dispatch it or read the R2 token.

`.github/workflows/benchmark-accept.yml` runs on an issue comment starting with
`/benchmark accept`. It checks out `main`, never the pull request, resolves the
current head SHA with `gh pr view`, finds the newest completed `benchmark` run
for that SHA, verifies it with `--allow-accept`, and writes
`records/accepted/<sha>.json` in the `benchmark-accept` environment. An outside
contributor gets a comment saying nothing was written.

`benchmarks/v1/schema.json` is generated by `telemetrybench schema` and published
by the baseline job. The R2 token is readable only from the two environments; a
`pull_request` job references neither.

Owner setup, the lifecycle rule and the seeding runs are in
[`docs/benchmark-telemetry.md`](../../docs/benchmark-telemetry.md).

## Statistics

- Nearest-rank percentiles: p95 is the value at `ceil(0.95 * n) - 1`.
- Median, never mean. Every finite measured sample is kept, so `max` is the
  true maximum and `n` is the measured count.
- `MAD / p50 > 0.5` is `unstable`; over `0.25` warns. `result` relaxes the MAD
  part below a 1 ms p50, where it measures timer quantisation; the threshold
  floor still gates those series.
- A frame cross-check disagreement is also `unstable`.
- `insufficient` counts every measured sample in `n`. Nothing is trimmed, so a
  slow tail cannot make a short run look full.

## compare

```text
limit = max(baseline * factor, baseline + floor)
fail  = current > limit
warn  = not fail and current > baseline * 1.10
```

Only the gate set can fail a run:

- the eight stage arm aggregates under the reserved article `all` (`extract`,
  `plan`, `invariant`, `sha256`, `save`, `seed`, `library`, `total`);
- `lookup.present` p50, the visible card mark that covers both lookup outcomes;
- `first_frame` p50.

Every other row is reference: it still warns above 10% of its baseline, but it
cannot fail the run. That includes every per-article stage row, `record`,
`lookup.resolveHit`, `lookup.resolveMiss`, `lookup.resume`, the taps, the scrubs
and every p95 row. `read` has no row: it proves the probe drives the shipped
path.

Both frames-over-budget counters are diagnostics, not gates (#126); the
speed and playback counters share the same treatment. The tap counter's
hard frames-over-budget gate is removed from the enforced path: its row
never fails a run, whatever the baseline carries. When a baseline has the
counter, the row still prints a reference line of
`max(baseline.over * 1.5, baseline.over + 3)` and warns past it or past a 10%
movement, but the status is at most `warn` and the exit code is unchanged. No
substitute gate replaces it. The recorded rationale in `compare.rs` is that
the window count is too small and the run-to-run spread too wide for a
relative limit to decide a pass. This judge renders both counters as
`over / n` in the retired manual telemetry workflow only; the native
pinned-runner report surfaces no counters yet (follow-up #174).

Comparison has three tiers:

- **Hard format**: the record cannot be read at all. `verify` rejects it, and no
  number is judged.
- **Coverage**: series, journeys or event sets differ. The overlapping series are
  still compared. New series are `missing` rows with a note; removed series keep
  their prior baseline entry. A note alone stays green, and only zero overlap is
  a `rebaseline`.
- **Context**: runner image, OS, arch, hardware, Xcode, build mode, interaction
  text, voice, corpus or sample counts differ. The numbers are still compared.
  A context change alone is `warn`; a context change under an over-limit row is
  `regression`, with the change in the note.

| Status | Meaning | Exit (gate) | Exit (record) |
|---|---|---|---|
| `pass` | every gated row under its limit | 0 | 0 |
| `warn` | a row is above 10% but under its limit, stage p95 is over, or the measurement context changed | 0 | 0 |
| `bootstrap` | no baseline was found | 0 | 0 |
| `regression` | a gated row is over its limit | 1 | 0 |
| `rebaseline` | no gating series overlapped the baseline | 1 | 0 |
| `unstable` | a gate row has MAD ratio over 0.5, or a frame cross-check disagreement | 1 | 1 |
| `insufficient` | fewer measured samples than the configured count | 1 | 1 |
| `accepted` | a matching accepted record suppressed a regression/rebaseline | 0 | 0 |

`bootstrap` is not an error: main records the first baseline from it. In record
mode, `regression` and `rebaseline` still write the new numbers, so main moves
forward. `unstable` and `insufficient` write nothing and leave the old
`latest.json` untouched, unless a forced dispatch passes `--force`.

The Markdown table is written before the process exits, including on failure.

## Baseline and accept
`latest.json` carries `metrics`, `interactions`, `launch`, `config`, `runner`,
`fingerprints`, `frames`, `baseline` and up to ten `history` rows per series.
A history row is `{commit, scope, article, arm, p50, p95}`; a rerun of one
commit replaces that commit's rows. A record mode run recomputes each
`baseline` entry as the median of the last five rows (p50 and p95 separately,
plus the MAD of p50). A config or runner change does not start a fresh history:
the rolling median mixes cohorts until cohort-aware baselines land. A removed
series keeps its prior baseline entry, so a later run can compare against it
again. A pointer with fewer than five aggregate rows derives the missing `all`
history from each commit's per-article rows; if that still leaves the aggregate
short, the judge synthesizes it from the per-article baseline series.

An accepted record is JSON with exactly these fields:

```json
{"head_sha": "abc1234", "status": "regression", "reason": "runner image roll",
 "accepted_by": "reviewer", "accepted_at": "2026-12-02T00:00:00Z",
 "accepted_run": "https://github.com/o/r/actions/runs/2"}
```

`telemetrybench accept` writes it, and only for a `regression` or `rebaseline`
result with a non-empty reason. `compare --accepted` applies it only when
`head_sha` matches the current record, the acceptance's `status` names the same
failure class, and that class is `regression` or `rebaseline`. `--result-out`
keeps the original class in the written record, so `verify --allow-accept` can
validate it. `--accepted` is rejected in record mode: a waiver belongs to one
pull request and must never be folded into the rolling baseline.

The accept job re-judges the artefact against the pointer that exists at
acceptance time, with the tool from `main`. A stale verdict, or a pointer that
moved while the acceptance ran, cannot mint a waiver.

A forced move adds an override sidecar with `schema`, `head_sha`, `run_id`,
`run_url`, `reason`, `actor`, `recorded_at` and the re-judged `status`. The
pointer names it in `override`, and `verify` refuses a pointer whose sidecar is
missing or names another head. The sidecar is first-wins, the main record is
never overwritten, and the pointer is still written last.

## schema

`telemetrybench schema [--out <file>]` prints the published document: the schema
and suite names, every stage arm including the derived `total`, the interaction
driver and derived series, the launch series, the corpus, the event-name pattern,
the environment allowlist, and the acceptance and override shapes. It is
generated from the same constants that `result`, `compare`, `force` and `verify`
use, so it cannot drift.
`benchmark-baseline.yml` publishes it to `benchmarks/v1/schema.json`, outside the
expiring `records/` prefix.

## verify

Checks the size cap (1 MiB) on both `--result` and `--latest`, schema, exact
top-level keys, a real runner image, `head_sha`, status, known arms and
interaction/launch kinds, ordered numeric ranges, fingerprint shape, the
required declared sets, metrics against `config.corpus`, frame status, the
frames-over-budget counters and the baseline/history ranges. When
`--interactions <dir>` is given, `verify` recomputes both counters from the raw
`telemetry.jsonl` and rejects a window or over-budget count that drifts. A
record without `counters`, or an old record that still carries `drops`, still
verifies. `--allow-accept` accepts only a `regression` or
`rebaseline` record; a passing record is rejected. When `--latest` names an
`override` sidecar, `--override` must provide it; `verify` checks the schema,
the head SHA and the key.

## Tests

```bash
cargo test --manifest-path tools/telemetrybench/Cargo.toml
```

Portable tests cover percentile choice, the floor/factor crossover, total
derivation, fingerprint stability, compare statuses (including bootstrap,
accept, record-mode pointer safety) and every verifier rejection. The macOS
launch smoke test is ignored unless `TELEMETRYBENCH_APP` names a built app.
