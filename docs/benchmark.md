# Native benchmark gate

The native performance gate. Release XCTest performance tests measure the
shipped stage arms over the committed corpus and the Release app launch
interval. Main records travel through R2; CI downloads the recent records,
and the Rust `benchmark baseline` command owns the comparison.
No XCTest baseline is rendered, embedded, or loaded in the workflow.

The old telemetry judge is separate: retired from pull-request and main-push
triggers, diagnostics by manual dispatch only, with its own `benchmarks/v1`
baseline. See [`benchmark-telemetry.md`](benchmark-telemetry.md).

## What runs

### Stage

- Target: `ReadLaterPerformanceTests` in `apps/apple`.
- Scheme: `ReadLater-Performance`, test action pinned to Release.
- Tests: `StagePerformanceTests`.
- Corpus: `027-hn`, `095-sciencedaily`, `004-averages`, `005-great-work`, all
  from `fixtures/pages/` and bundled as test resources.
- Metric: `com.apple.dt.XCTMetric_Clock.time.monotonic`, 20 iterations for most
  arms. `invariant`, `sha256`, and `save` use 100, `library` uses 50, and
  `record` uses 200. Those arms also run one untimed warmup pass over the
  selected fixtures, so a sub-millisecond operation is not judged by scheduler
  or cache noise in the first sample.

Every gated arm (`extract`, `plan`, `invariant`, `sha256`, `save`, `seed`,
`library`, `record`) has one aggregate test over the four fixtures and one test
per fixture. The aggregate tests are the gated arm rows in the stage
manifest; the per-article rows are reference rows, exported for the report
and never gated. The `read` aggregate and per-article rows are reference
rows too.

`JourneyPerformanceTests` adds one journey test per fixture on the same
Release target. Each journey runs the segment arms in sequence on one
fixture — extract, plan, invariant, save, record, read, library — after one
untimed warmup journey, at 50 measured iterations for every fixture. Each
segment emits one matched signpost interval per iteration under
`app.readlater` / `ttfw`, measured with its own `XCTOSSignpostMetric`. A
segment that fails fails the journey test. The stage manifest carries the
journey rows: one gated clock-measured `total` row per
fixture plus one reference signpost row per segment. The report derives a
`total` only for pre-journey records that carry no measured total.

Stage p95 is recorded in the median baseline, never gated. The report
carries, per row, the scope, kind, mean, median, sample count, baseline,
delta, threshold and status.

### Launch

- Target: `ReadLaterLaunchPerformanceTests` in `apps/apple`.
- Scheme: `ReadLater-LaunchPerformance`, test action pinned to Release.
- Test: `LaunchPerformanceTests/testLaunchPerformance`, 10 iterations.
- Metric: the existing `app.readlater` / `ttfw` / `launch` signpost interval,
  measured with `XCTOSSignpostMetric`.

The UI benchmark launches a fresh Release app for each iteration, waits for the
app to reach the foreground and present a window, then terminates it. It does
not use the Debug launch exit hook. The baseline record states
`"configuration": "release"`.

### Interaction

- Target: `ReadLaterInteractionPerformanceTests` in `apps/apple`.
- Scheme: `ReadLater-InteractionPerformance`, test action pinned to Developer.
- Test: `InteractionPerformanceTests/testPlayPerformance` and its eight siblings,
  one test method per interaction kind (XCTest records one metric set per
  method, so each kind launches once in `setUp`).
- Fixture: the reader presentation fixture
  (`--debug.article=reader-presentation-fixture`), seeded into an isolated
  store. Its linked block carries one deterministic hit word (`susurrus`)
  and one miss word (`zxqv`), so lookup taps are offline and repeatable.
- Driver: XCUITest taps the real reader controls (play/pause, speed
  steppers, the progress rail, words in the wash, the card scrim). The app
  emits `os_signpost` intervals on `app.readlater` / `interaction` for
  `play`, `pause`, `scrub`, `speed`, `lookup.hit`, `lookup.miss`,
  `lookup.present`, `lookup.resume` and `card.close`, each wrapping only
  product work from handler entry to the observed state change. Each kind gets one
  `measure(metrics:)` block with manual start/stop, and calibration plus
  warm-ups run before `manualStart`, outside every sample set.
- Metric: `lookup.present` (lookup start through card paint) is the gated
  row. The other eight kinds are exported and reported until stable.
  `lookup.hit` and `lookup.miss` are handling-only intervals (telemetry
  plus card-state assignment around the resolution): the interval name
  is the outcome, which is known only when the provider returns, so no
  signpost can span tap → resolve under those names. The tap-to-paint
  resolve duration is `lookup.present`. The
  manifest is `benchmarks/native/interaction-rows.json`; the suite runs
  in the same native gate as stage and launch, on the Developer
  configuration. Stage and launch stay on Production Release. Tap/scrub
  frame counters are published from this run as diagnostics; see
  "Frame counters and `XCTHitchMetric`" below.

Lookup ground truth is telemetry, not the card element: the harness
polls `lookup.start` (word) paired with the following `lookup.hit` or
`lookup.miss` event. Warm-up calibration taps bounded candidate points
on the known word lines until telemetry confirms each word, and the
measured iterations reuse that one point. The test then asserts at
least one hit start and one miss start landed.

`READ_LATER_BENCH_WARMUPS` (default 2) and `READ_LATER_BENCH_ITERATIONS`
(default 10) set the counts; the scripted voice pace is 2000 (the tick rate only; handler intervals are unaffected). A focused
`LaunchOptions` unit test parses a non-default pace of 120 so dropping
that key fails separately from the end-to-end run.

The device latency legs (M2–M16) are an extension of the same test
class in the same target: a separate manual run on a device
destination, skipped unless `TEST_RUNNER_LATENCY_DEVICE_RUN=1`. They
are not part of the macOS guarded baseline.

#### Frame counters and `XCTHitchMetric`

Resolution: the hard tap frames-over-budget gate is removed from the
enforced path, and the tap and scrub frame counters are diagnostics, not
gates. The speed and playback counters carry the same diagnostic treatment
in the legacy judge; this resolution is scoped to tap and scrub. The legacy
judge already judged the counters reference-only (a row can warn, never
fail, and never change the exit code); the `tools/telemetrybench` README
still described the tap counter as gating at
`max(baseline.over * 1.5, baseline.over + 3)`. That description is corrected
to match the enforced behavior.

The counters **are surfaced from the native pinned run**. The
interaction harness publishes cumulative tap/scrub (plus speed/playback)
frames-over-budget counts after every harness method, before class
tearDown deletes the shared telemetry directory: kept XCTest attachments
(`frame-counters.json`, `interaction-telemetry.jsonl`) plus env-path
copies when forwarding delivers them. The gate job's runner-facts step
(`suite == interaction`) recovers the latest attachments via the
attachments `manifest.json` (by attachment-name prefix, latest
timestamp; manifest identity, not content-grep), writes the `over / n` rows into the
step summary beside the runner label, image, OS and toolchain, and
keeps `frame-counters.json` and `interaction-telemetry.jsonl` in the
`benchmark-interaction` artifact. The new harness emits no
`benchmark.interaction` rows, so warm-up exclusion is per-type
drop-first-N in file order (tap drops play+pause warm-ups) over the
whole shared run; the counts are diagnostics and never fail a run.
Proven values from runs on the retired harness (tap `7 / 40`, scrub
`4 / 20` on one run; tap `16 / 40`, scrub `1 / 20` on a later run)
established the surfacing; the ported gate-harness counts run under the
adapted definition above.

The recorded rationale for not gating them is in the judge itself: the
counter-row comment in `tools/telemetrybench/src/compare.rs` states that
the window count is too small and the run-to-run spread too wide for a
relative limit to decide a pass. Spike evidence on `macos-15` is
consistent with that caution (`frame.tap_window.longestGapMs` p95 ranged
16.7–27.1 ms across five launches). The counts are recorded on the
`xcode-27` runner and move run to run there too; no limit is considered
on that evidence.

`XCTHitchMetric` was explored once, off-CI, on 2026-12-10: two dispatch
runs used a temporary in-app freeze hook to
measure it around a deliberate 250 ms main-thread block as wired, and
it emitted its series but stayed at `[0,0]` in both hitch and no-hitch
variants. The hook was removed after the experiment and is not part of
CI; no gate was built on the metric and none is implied. The frame
counters above remain diagnostics surfacing from real runs.

The pinned runner for this resolution. The R2 stage `latest.json` record
written 2026-12-10 carries this `runner` block verbatim:
`{"image": "xcode-27-20261123.0387.2", "xcode": "Xcode 27.2", "os": "macos27", "architecture": "arm64"}`.
Per-field provenance:

| Field | Value | Source |
|---|---|---|
| Runner label | `xcode-27` | `runs-on:` in `.github/workflows/apple.yml` |
| Runner image | `20261123.0387.2` | Record `runner.image` (suffix after `xcode-27-`); workflow `ImageVersion`; the `PREFIX` key |
| Runner OS | `macos27` | Record `runner.os` (exported from `ImageOS`); the gate (interaction) leg also records `sw_vers -productVersion` |
| Xcode | 27.2, build 27B52 | Record `runner.xcode` for "27.2"; the workflow asserts both `Xcode 27.2` and `Build version 27B52` from `xcodebuild -version` |
| Architecture | `arm64` | Record `runner.architecture` (exported from `uname -m`) |
| Destination | `platform=macOS,arch=arm64` | `DESTINATION` env in `apple.yml` |

The image rotates, so each run's own record `runner` block (image, OS,
Xcode, architecture) is the authority for that run; the gate
(interaction) leg also writes the label, image, OS and toolchain into
its step summary, beside the frame counters. A runner
image change re-measures and re-baselines like any other regime change.

## Manifests

The test identity, arm and fixture mapping lives in a reviewed manifest, not in
a test-name parser:

- `benchmarks/native/stage-rows.json`
- `benchmarks/native/launch-rows.json`
- `benchmarks/native/interaction-rows.json`

A gated manifest row is a row the `baseline` command classifies against the
window. A reference row is exported to the report but never gated. (The
`render` command can still render a record as an XCTest baseline for manual
use; the workflow gate does not — see the Tool section.)

## R2 layout

All writes use the existing public `read-later-dev` bucket under
`benchmarks/native/v2-xcode27-20261123.0387.2-27B52/`. The previous
`benchmarks/native/v2/` records are legacy Xcode 16.4 and are not compared
across toolchains. The prefix duplicates the runner image and Xcode build
as a namespace: rolling the image should roll the prefix too, so the newest
history entries stay dense with current-regime records. Correctness does
not depend on the prefix — the regime hash already includes the runner
image and Xcode version, and the `baseline` command filters by regime — but
an unrolled prefix leaves stale-regime entries to scroll past.

- `stage/latest.json` — current stage record. Last write.
- `stage/history.json` — schema 2 run-keyed entries, newest first, each with its record key, head SHA, run ID, recording time and regime version.
- `stage/records/main/<sha>-<run_id>.json` — immutable stage records, one per `main` run.
- `launch/latest.json` — current launch record. Last write.
- `launch/history.json` — run-keyed entries, newest first.
- `launch/records/main/<sha>-<run_id>.json` — immutable launch records, one per
  `main` run.
- `interaction/latest.json`, `interaction/history.json`,
  `interaction/records/main/<sha>-<run_id>.json` — same shapes, for the
  interaction suite.

A record keeps the head SHA, run ID, recording time and `regime_version`.
`regime_version` hashes the harness schema, center statistic, iteration counts,
warmup policy, manifest schema, Xcode version, runner image and destination
architecture. Application or package code is not an input, so an ordinary change
keeps the version. The harness declares those inputs in its manifest's `harness`
block, and the declaration must track the Swift harness: iteration counts
(stage arm switch and journey count, launch count, interaction defaults) and
warmup policy live in the harness code, so a harness change that alters either
must update the manifest in the same change. `generate --check` guards the
row/test matrix only, not the counts.

Two regime-adjacent values are deliberately not hash inputs, and pooling
relies on their separate handling:

- *Configuration* (`release` for stage and launch, `developer` for
  interaction) is fixed per suite by the manifest, not hashed. The
  `baseline` command hard-errors when a window record's configuration
  differs from the current record's, and the workflow download step
  rejects any downloaded record whose configuration differs from the
  manifest — so a configuration change fails loudly instead of pooling
  silently. Adding
  configuration to the hash would reset every regime; it is not needed
  while both guards stand.
- *Interaction gate iterations.* The manifest iterations map declares arm
  counts for the record protocol (interaction default 10, matching the
  Swift fallback). The gate leg overrides the measured count to 6 through
  the `TEST_RUNNER_READ_LATER_BENCH_ITERATIONS` env var for speed; the
  record leg sets no override and measures the declared default. The gate
  current record therefore carries the manifest regime — the window filter
  key — while its own samples come from the reduced count. The median is
  the same statistic at either count; the override is declared in the
  workflow matrix, not the manifest (whose keys are arm counts).

A missing pointer or history is a normal first run, not an error: the gate
measures, exports its current record, and the `baseline` command reports an
empty window (`inconclusive`, window count 0). Nothing is published on a
pull request. A main run writes one immutable record per run, prepends its
entry to the history, and writes the pointer last; the pointer step skips
the write when the stored pointer's recording time is at or past the new
record's, so `latest.json` never moves backwards.

`history.json` is schema 2. A schema 1 index of bare SHA strings is read as
legacy and rewritten to schema 2 on the next main record. An unsupported schema,
an object entry without a key, or a schema entry of the wrong shape is an error,
not a skip.

The gate fetches `<suite>/history.json` and downloads up to the newest 40
run-keyed records it names; when the history is absent it falls back to the
single record named by `latest.json`, and when both are absent the window is
empty. A history entry that names a missing or unreadable record is an
error, not a skip. The downloaded records go to the `baseline` command,
which regime-filters them and computes the median-of-medians window; the
baseline record it writes carries `baseline_records` stating how many main
records matched the regime.

The record keeps the runner image, Xcode version, architecture, destination and
the measured configuration. (The legacy `render` command can render such a
record as an XCTest baseline under `xcshareddata/xcbaselines/` for manual
use; the workflow gate does not.)

## Known limitations

History is read-modify-write. The publish step reads `history.json`, adds the
record, and writes it back with `wrangler r2 object put`. Wrangler exposes no
`If-Match` or ETag option for that command, and the workflow has no S3 client
credentials for a conditional write. The write is therefore not conditional.
Two main runs on different SHAs are in different concurrency groups and can
overlap; the later writer can drop the other entry. A run cancelled after the
record PUT and before the history PUT leaves a record that the index does not
name. Re-running the failed job heals its own entry, but nothing lists
`records/main/` to find an orphan. The gate downloads window records by
history key (newest 40, `latest.json` fallback), not by listing the record
prefix, so an orphaned record is invisible to the gate until the index
heals. Reconciling by prefix listing remains future work; the `baseline`
command already filters and sorts whatever files it is given, so a
listing download can land without command changes.

`regime_version` hashes declared harness values, not the Swift implementation. A
harness code change that does not update the manifest's `harness` block is not
detected. The manifest is the declaration of record, and a harness change must
update it.

## Pull request

`benchmark` runs the stage, launch and interaction suites, all report-only
in branch protection. Interaction runs on Developer; stage and launch stay
on Production Release.

1. Pull `<suite>/history.json` and up to the newest 40 run-keyed records
   from R2. When the history is absent, fall back to the record named by
   `<suite>/latest.json`; when both are absent the window starts empty.
2. Run the suite (Release for stage and launch, Developer for interaction).
3. Export every row from the result bundle into `current.json`. A missing gated
   row fails the export.
4. Run `benchmark baseline` over the downloaded records and the current
   record. It regime-filters the window (at most 20 runs), computes the
   median-of-medians baseline, and classifies the measurement.
5. On a `variance` verdict that allows retry, rerun the suite once and
   reclassify against the same window.
6. Report the table, the window count and regime, the classification, and
   the retry result.

The native benchmark gate reports on pull requests and does not block them. A
`regression`, `variance` (after its retry), or `inconclusive` classification
is a warning annotation and a successful job; the report is the signal. The
job still fails on: no measurement, a missing or malformed classification,
an unexpected classification kind, a structural classification finding (any
finding kind other than `median-regression`, `within-run-variance`,
`single-fixture-driver`, `window-too-small`, or `no-baseline`), or a failed
measured suite. The check is not required in branch protection.
A `workflow_dispatch` without `record_only` runs the gate for the selected
branch against the same main window, so the classification can be exercised
without opening a PR.

## Enforcement prep (#129)

The gate is report-only by default. This section is the switch, the flip,
and the rollback. It changes nothing until someone flips it: the final flip
remains gated on #155 seeding completion and an owner action (below).

### The switch

The `gate` job's `ENFORCE_GATE` env is the switch. It renders `true` when
either source is on, and `false` otherwise:

- the `enforce_gate` input on a `workflow_dispatch` run, or
- the repository variable `BENCHMARK_GATE_ENFORCE` set to `true`
  (Settings → Secrets and variables → Actions → Variables). This is the
  source that reaches pull-request runs, which have no dispatch inputs.

Default (both unset or false) is today's behavior, unchanged: a
`regression`, a `variance` after its retry, or an `inconclusive` verdict is
a warning annotation and a green job. Hard failures are the same in both
modes — no measurement, a missing or malformed classification, an
unexpected classification kind, a structural finding, or a failed measured
suite.

When the switch is on, a `regression` or a `variance` after its retry fails
the gate job hard. An `inconclusive` verdict stays a warning even then: a
window under 10 regime-matching runs carries no statistical basis to block
on, and blocking would deadlock recovery after a regime change. The flip
therefore requires a seeded window first (below).

Note the OR semantics: a dispatch with `enforce_gate` false is still
enforced while the variable is `true`. Rolling back means turning the
variable off; the dispatch input alone cannot override it.

### How to flip (final step, owner/admin — not done by the prep change)

1. Confirm #155 seeding is complete and collect the two-clean-runs
   evidence (below).
2. Decide the native acceptance path (see "Acceptance gap" below) or
   explicitly accept the rollback-only escape.
3. Set the repository variable `BENCHMARK_GATE_ENFORCE` to `true`. No code
   change or merge is needed; the next pull-request gate run is enforced.
4. Add the gate jobs as required status checks in branch protection (or a
   ruleset) for `main`, with these exact job names from `apple.yml`:
   - `gate (stage)`
   - `gate (launch)`
   - `gate (interaction)`

   The gate jobs run only when the workflow triggers (path-filtered), so
   decide path-filter handling at flip time: a required check that a
   given pull request never triggers can wait indefinitely.

Removing the report-only warnings from the workflow is a later cleanup
once enforcement has soaked; it is not part of the flip itself.

### How to roll back

Set `BENCHMARK_GATE_ENFORCE` to `false` or delete the variable. The next
gate run is report-only again; runs and jobs already in progress are
unaffected. No revert or merge is needed. (If a future cleanup removes the
switch, rollback becomes reverting that commit instead.)

Rollback proof (prep): on the throwaway deliberate-regression branch, the
same head SHA dispatched with `enforce_gate` true ran red in `gate (stage)`
and dispatched with `enforce_gate` false ran green — report-only resumed
with no code change. Run links are recorded in the #129 pull request.

### Two clean main runs: what the evidence looks like

Not yet claimed. Blocked on #155 seeding completion. The evidence is two
consecutive `main` runs (push or `record_only` dispatch), after the regime
stabilizes, where for every suite (`stage`, `launch`, `interaction`):

- the `record (<suite>)` job succeeds and publishes
  `records/main/<sha>-<run_id>.json`;
- `history.json` gains an entry with that record's key and the current
  `regime_version`; and
- a gate classification against that window reports a `window_count` of at
  least 10 regime-matching runs for the suite.

Quote the two run URLs and the six history entries (key, `recorded_at`,
`regime_version`) in the flip pull request.

### Acceptance gap (must be resolved or waived at flip time)

The #128 acceptance mechanism does not unblock the native gate today.
`.github/workflows/benchmark-accept.yml` writes
`benchmarks/v1/records/accepted/<sha>.json` after re-judging a
`benchmark-telemetry.yml` run with the legacy `telemetrybench` judge; the
native gate jobs in `apple.yml` never read any `records/accepted/*`
record. Under enforcement, an accepted SHA therefore still blocks until
the switch is turned off. Native acceptance wiring is tracked as #187.

## Main

The record job runs the same suite without a baseline fetch:

1. Measure the suite.
2. Export the full record, including reference rows, its run key and its regime.
3. Publish `records/main/<sha>-<run_id>.json` as immutable.
4. Publish `history.json` with the new entry first.
5. Publish `latest.json` last.

A `workflow_dispatch` from `main` with the `record_only` input set records
one run this way and skips the gate jobs. The record job still requires
`refs/heads/main`, so a branch dispatch with `record_only` records nothing
and runs no gate. Bootstrap seeding (twenty records on `main`, recorded
in one period of back-to-back `record_only` dispatches) uses this input
after the rectification lands; seeding is operational follow-through
after merge, not part of the rectification change itself. Compressing
the seed into one period is a deliberate trade: the seeded window may
understate day-scale runner drift, which the rolling window absorbs as
main records keep arriving.

## Thresholds

Legacy fixed-percentage gate (`benchmark classify`, not the workflow
path since the baseline command was wired into the workflow): it
compares the current mean against the median of the last
three main records under these limits:

- `maxPercentRegression` = 25
- `maxRegression` = 0.01 s
- `maxPercentRelativeStandardDeviation` = 25

The export step still stamps these values into each record's `threshold`
block from the workflow env. The workflow gate verdict is the median/MAD
baseline classification below, whose threshold is computed from the
window scales and effect floor, not the fixed 25% limits. The legacy
`classify` verdicts were:

- **consistent regression** — the mean is over the limit and more than one
  sample is over it; no retry.
- **variance** — the mean is over the limit from one sample only, or the
  relative standard deviation is over 25%; retry once.
- **pass** — no gated row exceeds either limit.
- **inconclusive** — no gated row was available to classify.

## Median/MAD baseline (`benchmark baseline`)

One command takes the downloaded `main` records plus the current run and owns
every statistical decision, so the workflow only downloads, calls, and reports:

```bash
benchmark baseline --records <a.json,b.json> --current <json> \
  --out-baseline <json> --out-classification <json>
```

It filters the records to the current run's `regime_version`, keeps at most
the most recent 20 runs newest first, and writes two files:

- A portable baseline record. Each gated row carries the baseline center —
  the median of the window's run medians — where the record's mean field
  rides, so the existing `render` command consumes it unchanged. The record's
  `median_baseline` block states the window count, the regime, and per row
  the center, within-run scale, between-run scale, multiplier, effect floor,
  threshold, and recorded p95. The workflow passes this record to `report`
  and does not render it as an XCTest baseline; the rendered-limit behavior
  belongs to the legacy `render` path only.
- A classification with the verdict, delta, threshold, per-fixture moves,
  and provenance (window record keys, newest first).

Statistics, per gated row and for the gated aggregate:

The gated statistic is the median of the window's run medians
(median-of-medians) for every suite — stage, launch, and interaction alike.
Each suite manifest declares `"statistic": "median"` in its `harness` block,
and that declaration is part of the regime hash, so a record only pools into
a window whose computation matches its metadata.

- Center of one run: median of its samples. Baseline center: median of the
  window's run medians. The mean is never the center statistic.
- Within-run scale `s_w = 1.4826 * MAD` of all samples around their own run
  median. Between-run scale `s_b = 1.4826 * MAD` of the run medians.
- Small-sample multiplier `k(N) = 3 * sqrt(1 + 2 / (N - 1))`.
- Effect floor `max(0.05 * center, 5 ms)`.
- Threshold `max(k(N) * s_b, effect_floor)`.
- p95 (median of the window's per-run p95 values) is recorded, never gated.

The gated aggregate is the geometric mean of the four fixture journey
medians when the current record carries four journey totals (`total` or
`journey` rows, one per non-aggregate fixture); otherwise it is the
geometric mean of the gated row medians, which keeps the command usable on
the stage and launch suites. Each run contributes one aggregate value, made
from its fixture medians, not from raw samples.

The stage manifest carries those journey rows: one gated
clock-measured `total` row per fixture (`JourneyPerformanceTests`, arm
`total`), plus one reference signpost row per journey segment (extract, plan,
invariant, save, record, read, library). The exporter maps both into the
record, and the report lists the four totals as gated rows and every
segment as a journey reference row; the derived total remains only for
pre-journey records. Adding the rows flipped the stage manifest statistic
from the former `median-of-means` label to `median`, which
deliberately changed the stage `regime_version`: pre-journey stage records
never pool into the new window. The same stale label was rectified in the
launch and interaction manifests: both now declare `median`, which
deliberately changes both suites' regime versions, so pre-rectification
launch and interaction records never pool into the new windows. No suite
declares `median-of-means` any longer; the term survives only as this
historical note. The export step
also reads the xcresult summary and excludes tests it reports as failed,
so a failed journey run's samples never enter a record.

Verdicts:

- **inconclusive** — fewer than 10 regime-matching runs in the window, or no
  baseline for the gated series.
- **variance** (one retry) — the current run's within-run scale exceeds
  1.5x the baseline within-run scale, or a move above the threshold is
  driven by one fixture (the report names it).
- **regression** — a broad move above the threshold.
- **pass** — the move is inside the threshold, including a move inside the
  effect floor when `s_b` is tiny.

A missing, malformed, wrong-schema, or wrong-suite record is a hard error,
not a silent skip. The printed report states the window count, regime, both
scales, multiplier, floor, threshold, and delta.

This classification is the workflow gate verdict on pull requests and
dispatches (report-only; see Pull request above). The fixed
25% `classify` path above is legacy tooling, no longer wired into the
workflow. The downloads are the caller's job: the workflow downloads the
newest 40 history-keyed records (with the `latest.json` fallback) and
passes the files; the command itself filters by regime and sorts newest
first, so it does not trust index order. Listing the `records/main/`
prefix to recover orphans remains future work (see Known limitations).

## Prove the gate

Stage:

1. Add a deliberate delay to a gated arm, for example
   `Thread.sleep(forTimeInterval: 0.15)` in `SwiftSoupExtractor.extract`.
2. Open a pull request with the delay. Once a seeded window exists, the
   `gate (stage)` report records a `regression` verdict and no retry; the
   job stays green. Before seeding completes, the same run records
   `inconclusive` with window count 0.

Launch:

1. Add a deliberate delay before the first frame, for example
   `Thread.sleep(forTimeInterval: 0.25)` in the app launch path.
2. Open a pull request. The `gate (launch)` report records the failed
   comparison; the job stays green.

## Tool

`tools/benchmark` owns the record, baseline and report logic. The workflow
gate path uses `export`, `baseline`, `report`, and `history`; `render`,
`aggregate`, and `classify` remain as legacy commands (XCTest-baseline
rendering and the fixed-25% comparison) and are not invoked by `apple.yml`:

```bash
benchmark export --metrics <json> --manifest <json> --summary <json> \
  --runner-image <id> --xcode <version> [--destination <json>] \
  --head-sha <sha> --run-id <id> \
  [--max-percent-regression <percent>] [--max-regression-seconds <seconds>] \
  [--max-relative-standard-deviation <percent>] --out <json>
benchmark render --record <json> --manifest <json> \
  --project apps/apple/ReadLater.xcodeproj --target <name>
benchmark report --current <json> [--baseline <json>] --outcome <value> \
  [--classification <json>] [--retry-classification <json>] --markdown <file>
benchmark aggregate --records <a.json,b.json,c.json> --out <json>
benchmark classify --current <json> --baseline <json> --out <json>
benchmark baseline --records <a.json,b.json> --current <json> \
  --out-baseline <json> --out-classification <json>
benchmark history --record <json> [--history <json>] [--latest <json>] \
  --out <json>
benchmark generate --manifest <json> --out <swift> [--check]
```

`export` writes a run key only when both `--head-sha` and `--run-id` are present.
`history` requires that key, adds the entry newest first, and rejects a record
without one. `--history` reads the previous index; `--latest` seeds an index that
does not exist yet.

`export` reads `xcrun xcresulttool get test-results metrics --format json` and
selects every manifest row. `--summary` (the matching
`get test-results summary` document) is required: tests it reports as failed
are excluded before any sample is read, so a failed run fails the export as a
missing measurement instead of publishing its samples. A metric selector can be the exact identifier, a
display name such as `launch`, or the last dotted component of the identifier.
The record stores the identifier Xcode actually reported, so a rendered
baseline (legacy `render` path) is keyed by the same value. `render` refuses
a record that lacks any gated manifest row, so a partial baseline cannot
leave new arms unbaselined.

`generate` emits the XCTest methods for every manifest row into a checked-in
Swift file. `--check` fails when the manifest and generated file drift.

## Sources

- `apps/apple/PerformanceTests/StagePerformanceHarness.swift`
- `apps/apple/PerformanceTests/StagePerformanceTests.generated.swift`
- `apps/apple/LaunchPerformanceTests/LaunchPerformanceTests.swift`
- `apps/apple/InteractionPerformanceTests/InteractionPerformanceTests.swift`
- `apps/apple/Sources/App/LaunchOptions.swift`
- `apps/apple/Sources/App/DebugLaunch.swift`
- `apps/apple/Sources/App/DebugBenchmark.swift`
- `benchmarks/native/stage-rows.json`, `benchmarks/native/launch-rows.json`,
  `benchmarks/native/interaction-rows.json`
- `tools/benchmark/src/model.rs`, `render.rs`, `report.rs`, `xcresult.rs`
- `packages/ReadLaterCore/Sources/ReadLaterCore/TelemetryHub.swift` — the
  `launch` signpost interval.
- `.github/workflows/apple.yml`
