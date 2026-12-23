# Native benchmark gate

The native performance gate. Release XCTest performance tests measure the
shipped stage arms over the committed corpus and the Release app launch
interval. Main records travel through R2; CI downloads the recent records,
and the Rust `benchmark baseline` command owns the comparison.
No XCTest baseline is rendered, embedded, or loaded in the workflow.

The old telemetry judge and its Debug benchmark drivers are retired (#130).
No second performance judge remains. Old `benchmarks/v1/` records remain
readable in R2 and are not deleted or rewritten.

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
  method, so each kind launches once in `setUp`), plus
  `ReaderOpenPerformanceTests/testReaderOpenPerformance` for initial Reader
  rendering.
- Fixture: the reader presentation fixture
  (`--debug.article=reader-presentation-fixture`), seeded into an isolated
  store. Its linked block carries one deterministic hit word (`susurrus`)
  and one miss word (`zxqv`), so lookup taps are offline and repeatable. The
  open test uses the long-article fixture
  (`--debug.article=long-article-fixture`) in its own isolated store and
  opens it through the real library-to-Reader path.
- Driver: XCUITest taps the real reader controls (play/pause, speed
  steppers, the progress rail, words in the wash, the card scrim). The app
  emits `os_signpost` intervals on `app.readlater` / `interaction` for
  `play`, `pause`, `scrub`, `speed`, `lookup.hit`, `lookup.miss`,
  `lookup.present`, `lookup.resume`, `card.close` and `reader.open`, each
  wrapping only product work from handler entry to the observed state
  change. Each kind gets one `measure(metrics:)` block with manual
  start/stop, and calibration plus warm-ups run before `manualStart`,
  outside every sample set.
- Metric: `lookup.present` (lookup start through card paint) is the gated
  row. `reader.open` (Reader open through the first painted frame) starts
  after document construction and ends when the first frame is recorded, so
  launch, seeding, fetch, extraction, spoken-plan construction and document
  construction are excluded. The other interaction kinds, including
  `reader.open`, are exported and reported until stable.
  The scrub test also exports the reference-only `scrub.hitch` row
  (measured by a custom `XCTMetric` from the app's `frame.scrub_window`
  telemetry) through the same manifest and record pipeline.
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

Measuring note (#184, Tier 1): the scrub test measures current main
only — there is no A/B mode. `testScrubPerformance` exports a second,
reference-only row, `scrub.hitch / presentation`
(`app.readlater.scrub.hitch`), through the same manifest, `Record`, R2
history, `benchmark baseline` and `benchmark report` path as the gated
signpost rows. A custom `XCTMetric` returns one sample per measured
scrub iteration: the worst adjacent-frame gap in seconds across that
iteration's four drag-release `frame.scrub_window` events, read from the
app's telemetry between the metric's start and stop timestamps after
waiting for all four windows to flush. Warm-up iterations and setup
reset clicks fall outside that bracket. The existing `scrub` signpost
row remains the commit-handler interval; `scrub.hitch` is the
frame-window measure.

Now vs later: `scrub.hitch` stays `"gated": false` in
`benchmarks/native/interaction-rows.json` for this PR. Reference rows
are recorded and reported but never affect the gate verdict. Main
records accumulate its samples in R2 history. A later follow-up flips
that manifest row to `"gated": true` after 20 main records carrying the
row have landed: the newest N=20 baseline window must then consist
entirely of records carrying the row, because a gated row must be
present in every window record and classification needs at least 10.
Once promoted, `benchmark baseline` and `benchmark report` include it
in the interaction gate's median/MAD window and seconds floor with no
new tool or artifact channel. Frame counters remain diagnostics.

`reader.open / long-article` follows the same bootstrap rule: it stays
`"gated": false` in `benchmarks/native/interaction-rows.json` for this PR so
the interaction gate can open with the new row while main records begin
accruing its samples. A later follow-up flips the row to `"gated": true`
once 20 main records carrying it have landed, then it joins the same
median/MAD gate with no custom threshold.
Absolute tiers are an interpretation guide only, never gate thresholds:
isolated drops are invisible to a reader, a gap over 33 ms reads as
uneven, and over 100 ms is a hitch. The per-view body-count baseline
recorded on #23 was a one-off exploration measurement: temporary
instrumentation was applied on measurement branches only and removed
after the runs; those numbers remain the recorded baseline on #23, but
no body-count machinery ships or gates in CI, and ongoing CI observes
frame windows and signposts only.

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
gates. The speed and playback counters carry the same diagnostic treatment.
No counter changes a gate verdict.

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

The rationale for not gating them is that the window count is too small
and the run-to-run spread too wide for a relative limit to decide a pass.
Spike evidence on `macos-15` is consistent with that caution
(`frame.tap_window.longestGapMs` p95 ranged 16.7–27.1 ms across five
launches). The counts are recorded on the `xcode-27` runner and move run
to run there too; no limit is considered on that evidence.

`XCTHitchMetric` was calibrated twice and is not adopted. The first
trial (2026-12-10) used a temporary freeze hook around launch and stayed
at `[0,0]`; it was later judged inconclusive because `measure` wrapped
launch and the block could land between draws. The second calibration
followed Apple's usage on the pinned runner: the app launched and the
reader settled outside `measure`, a continuous SwiftUI animation ran
under a temporary launch flag, and a 250 ms main-thread freeze was
triggered by a file the test created inside `measure`, with a no-freeze
control in the same suite. Telemetry proved each trigger consumed and
the freeze held, and the custom frame window recorded the same freeze
as a ~260 ms adjacent-frame gap with pre-freeze and post-freeze frames
present. `XCTHitchMetric` exported
`com.apple.dt.XCTMetric_Hitch-reader.number`,
`...total.duration` and `...time.ratio` as `[0,0]` for the freeze
variant, the no-freeze variant and six real scrub iterations. The
metric therefore reports zero on this runner even for a frame gap the
display-link recorder sees; frame windows and signposts remain the
measured signals. The temporary hook and tests were removed after the
calibration and are not part of CI; no gate was built on the metric and
none is implied.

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

`benchmark` runs the stage, launch and interaction suites. Interaction runs
on Developer; stage and launch stay on Production Release. Enforcement
status and the rollback opt-out are under [Enforcement](#enforcement-129).

1. Pull `<suite>/history.json` and up to the newest 40 run-keyed records
   from R2. When the history is absent, fall back to the record named by
   `<suite>/latest.json`; when both are absent the window starts empty.
2. Run the suite (Release for stage and launch, Developer for interaction).
3. Export every row from the result bundle into `current.json`. A missing gated
   row fails the export.
4. Run `benchmark baseline` over the downloaded records and the current
   record. It regime-filters the window (at most 20 runs), computes the
   median-of-medians baseline, and classifies the measurement.
5. On a `variance` verdict, do not retry automatically. Only a manual
   `workflow_dispatch` with `retry_variance=true` reruns the suite once and
   reclassifies against the same window.
6. Report the table, the window count and regime, the classification, and
   the retry result.

The native benchmark gate is enforced by default (#129): a `regression` or
`variance` classification fails the gate job unless a
recorded acceptance covers the head SHA or the rollback opt-out is set; an
`inconclusive` classification is a warning annotation and a successful job.
The job also fails on: no measurement, a missing or malformed
classification, an unexpected classification kind, a structural
classification finding (any finding kind other than `median-regression`,
`within-run-variance`, `single-fixture-driver`, `window-too-small`, or
`no-baseline`), or a failed measured suite. Adding the checks as required
in branch protection is the post-merge owner flip; do it only after the
current-regime clean-run prerequisites under
[Enforcement](#enforcement-129) hold.
A `workflow_dispatch` can set `retry_variance=true` to retry a variance
failure once for diagnosis; pull-request runs never retry automatically.

A `workflow_dispatch` without `record_only` runs the gate for the selected
branch against the same main window, so the classification can be exercised
without opening a PR.

## Operations runbook

- **XCTest baseline store:** `benchmarks/native/v2-xcode27-20261123.0387.2-27B52/`
  in the `read-later-dev` R2 bucket, public base
  `https://pub-2965e1ed8e124382ae9d91ea1e8637ce.r2.dev`. Each suite keeps
  `latest.json`, `history.json` and immutable
  `records/main/<sha>-<run_id>.json` objects under its own prefix. The
  workflow reads the window from this store; it does not render or load an
  XCTest baseline file.
- **Acceptance path:** comment `/benchmark accept <reason>` on the pull
  request. `benchmark-accept.yml` writes
  `<suite>/records/accepted/<sha>.json` under the same prefix and reruns
  `apple.yml`. A new commit needs a new acceptance.
- **Legacy history:** old `benchmarks/v1/` and `benchmarks/native/v2/`
  records remain readable and are not deleted or rewritten.

## Enforcement (#129)

The gate is enforced by default: a `regression` verdict or a `variance`
verdict fails the gate job. Report-only mode is removed as a
default and survives only as the rollback opt-out below. The old telemetry
judge and its workflows are removed (#130); no second judge exists.

### The switch

The `gate` job's `ENFORCE_GATE` env renders `true` — enforced — unless a
rollback opt-out is set:

- the `report_only` input on a `workflow_dispatch` run (one run only), or
- the repository variable `BENCHMARK_GATE_REPORT_ONLY` set to `true`
  (Settings \u2192 Secrets and variables \u2192 Actions \u2192 Variables), the
  persistent rollback that also reaches pull-request runs, which have no
  dispatch inputs.

Either opt-out renders `false`: comparison verdicts become warnings and
the job stays green. Hard failures are the same in both modes \u2014 no
measurement, a missing or malformed classification, an unexpected
classification kind, a structural finding, or a failed measured suite.
An `inconclusive` verdict warns in both modes: a window under 10
regime-matching runs carries no statistical basis to block on.

### Flipping branch protection (owner/admin, after merge)

The code default is enforced on merge. Making the gate block merges also
needs the branch-protection flip, which is an owner/admin action and is
not done by the code change or claimed by it. Do not flip it until:

1. The current runner-image regime has enough matching main records to
   classify (at least 10; 20 preferred) instead of `inconclusive`. A runner
   image change starts a new regime and excludes older records; re-seed or
   accumulate the current regime first.
2. Two consecutive `main` gate runs under that regime have a final `pass`
   classification, after any opt-in variance retry, for every suite. Record their
   run IDs and classifications on #129.

After those hold, add these exact required status checks (job names from
`apple.yml`) in branch protection (or a ruleset) for `main`:

- `gate (stage)`
- `gate (launch)`
- `gate (interaction)`

Then decide path-filter handling: the gate jobs run only when the
workflow triggers (path-filtered), so a required check a given pull
request never triggers can wait indefinitely.

### How to roll back

Set `BENCHMARK_GATE_REPORT_ONLY` to `true` (or delete it to re-enforce).
The next gate run is report-only; jobs already in progress are
unaffected. No revert or merge is needed. For a single dispatch run, set
the `report_only` input instead; the variable still wins for other runs.

Rollback and enforcement proofs: on the throwaway deliberate-regression
branch (`0.15 s` sleep in the stage harness extract path, never landed),
the same head SHA run by default fails `gate (stage)` red, and run with
the dispatch input `report_only=true` passes `gate (stage)` green with
the regression as a warning. Run links are recorded in the #129 pull
request; the synthetic branch is deleted after use. The persistent
`BENCHMARK_GATE_REPORT_ONLY` variable path must also be exercised once
after merge before the required-check flip: set it, dispatch, confirm
`ENFORCE_GATE: false`, then delete it. #187 tracks that check.

### Two clean main runs

Seeding completed under #155 (compressed into one period; see the
seeding record committed with the bootstrap docs), and two consecutive
`main` gate dispatches then classified final `pass` for every suite.
Those runs predate the later runner-image rotation recorded in R2. A
runner image change starts a new regime, so they are procedure evidence,
not current-regime proof. Before the required-check flip, confirm the
current regime's window is populated and repeat two consecutive `main`
gate runs with final `pass` (after any variance retry) for all three
suites.

### Acceptance under enforcement (#128, native path #187)

A recorded acceptance unblocks exactly one head SHA; a new commit is
judged on its own numbers. Comment `/benchmark accept <reason>` on the
pull request (OWNER/MEMBER/COLLABORATOR only). `benchmark-accept.yml`
reads the newest `apple.yml` run's per-suite final classifications and
writes `$PREFIX/<suite>/records/accepted/<sha>.json` for each regressed
suite (including `accepted_at`), then reruns the apple workflow. The gate
checks that per-suite record before failing a regressed SHA, fail-closed on
a missing or head-mismatched record.

A failed accepted-record write fails the acceptance without posting an
Accepted comment. Note: `issue_comment` workflows run from `main`, so
workflow changes take effect once merged.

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
  relative standard deviation is over 25%; no automatic retry (a manual
  dispatch may opt in with `retry_variance=true`).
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
- **variance** (no automatic retry) — the current run's within-run scale exceeds
  1.5x the baseline within-run scale *and* the center moved up by more than two
  standard errors, or a move above the threshold is driven by one fixture (the
  report names it). A scale breach without that significant upward move is
  reported in the pass summary.
- **regression** — a broad move above the threshold.
- **pass** — the move is inside the threshold, including a move inside the
  effect floor when `s_b` is tiny.

A missing, malformed, wrong-schema, or wrong-suite record is a hard error,
not a silent skip. The printed report states the window count, regime, both
scales, multiplier, floor, threshold, and delta.

This classification is the workflow gate verdict on pull requests and
dispatches (enforced by default; see Pull request above). The fixed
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
   `gate (stage)` report records a `regression` verdict and no retry, and
   the enforced job fails. Before seeding completes, the same run records
   `inconclusive` with window count 0 and stays green (see
   [Enforcement](#enforcement-129)).

Launch:

1. Add a deliberate delay before the first frame, for example
   `Thread.sleep(forTimeInterval: 0.25)` in the app launch path.
2. Open a pull request. The `gate (launch)` report records the failed
   comparison and the enforced job fails.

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
- `benchmarks/native/stage-rows.json`, `benchmarks/native/launch-rows.json`,
  `benchmarks/native/interaction-rows.json`
- `tools/benchmark/src/model.rs`, `render.rs`, `report.rs`, `xcresult.rs`
- `packages/ReadLaterCore/Sources/ReadLaterCore/TelemetryHub.swift` — the
  `launch` signpost interval.
- `.github/workflows/apple.yml`
