# Native benchmark gate

The native performance gate. Release XCTest performance tests measure the
shipped stage arms over the committed corpus and the Release app launch
interval. The record travels through R2, CI renders it into an XCTest baseline
for the pinned destination, and XCTest compares the next run.

The old telemetry judge is unchanged. It keeps its own baseline and stays
report-only while the XCTest gate is rolled out.

## What runs

### Stage

- Target: `ReadLaterPerformanceTests` in `apps/apple`.
- Scheme: `ReadLater-Performance`, test action pinned to Release.
- Tests: `StagePerformanceTests`.
- Corpus: `027-hn`, `095-sciencedaily`, `004-averages`, `005-great-work`, all
  from `fixtures/pages/` and bundled as test resources.
- Metric: `com.apple.dt.XCTMetric_Clock.time.monotonic`, 20 iterations.

Every gated arm (`extract`, `plan`, `invariant`, `sha256`, `save`, `seed`,
`library`, `record`) has one aggregate test over the four fixtures and one test
per fixture. Only the aggregate test is rendered into the XCTest baseline, so a
deliberate regression in any aggregate arm fails the native gate. The
per-article rows are exported for the report and do not fail the gate.

The reference-only arm (`read`) keeps an aggregate row and per-article rows in
the report. It is never rendered into the baseline.
`total` is derived by the report from `extract + plan + sha256 + save + seed`;
it is not measured as a test. `library`, `record` and `read` are not summed
with it, and `invariant` stays its own gated row.

Stage p95 is not gated. The report carries the mean, standard deviation, sample
count, baseline, delta and limit for every row.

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
- Scheme: `ReadLater-InteractionPerformance`, test action pinned to Release.
- Test: `InteractionPerformanceTests/testReleaseInteractionDriverCompletes`.
- Fixture: `fixtures/bench/interaction.txt`, passed as base64 at launch.
- Driver: play, pause, scrub, lookup hit, lookup miss and card close, with
  configurable warm-up and measured iterations.
- Metric: none gated yet. The run records telemetry intent rows so later
  tickets can attach signpost metrics.

The runner launches the Release app with `--benchmark.` arguments. The app seeds
the fixture into the resume store, opens the newest saved place, selects the
scripted voice and runs after `reader.entered`. The runner passes
`--benchmark.storeDir` so the fixture never lands in the user's store; a
benchmark launch without it uses a benchmark-owned directory. A normal launch passes
none of these arguments, so it keeps the system voice and its own store. The
lookup hit uses the bundled demo pack and the miss uses a non-word, so neither
needs the network.

`READ_LATER_BENCH_WARMUPS` and `READ_LATER_BENCH_ITERATIONS` set the counts, and
default to three warm-ups and twenty measured iterations. Every intent writes a
`benchmark.interaction` row with its phase, outcome and the state each wait
observed, and the run closes with one `benchmark.done` row.

## Manifests

The test identity, arm and fixture mapping lives in a reviewed manifest, not in
a test-name parser:

- `benchmarks/native/stage-rows.json`
- `benchmarks/native/launch-rows.json`

A gated manifest row is rendered as an XCTest baseline row. A reference row is
exported to the report but is not rendered.

## R2 layout

All writes use the existing public `read-later-dev` bucket under
`benchmarks/native/v2/`.

- `stage/latest.json` — current stage baseline. Last write.
- `stage/records/main/<sha>.json` — immutable stage records.
- `launch/latest.json` — current launch baseline. Last write.
- `launch/records/main/<sha>.json` — immutable launch records.

A missing pointer is a normal first run. The job measures, renders a bootstrap
baseline from that measurement, reruns the suite to prove the round-trip, and
publishes nothing on a pull request. A main run writes the record and then the
pointer.

The record keeps the runner image, Xcode version, architecture, destination and
the measured configuration. The baseline is rendered for that destination UUID
under `ReadLater.xcodeproj/xcshareddata/xcbaselines/`.

## Pull request

`benchmark` runs the stage and launch suites, both report-only in branch
protection. The interaction suite is not in the pull-request matrix yet.

1. Pull `<suite>/latest.json` from R2.
2. Render it as an XCTest baseline for the pinned destination.
3. Run the Release suite.
4. Export every row from the result bundle into `current.json`.
5. If there was no baseline, render a bootstrap baseline from `current.json`,
   rerun the suite, and check that XCTest loaded `baselineAverage`.
6. Report the table and fail the job when the native baseline fails.

## Main

The record job runs the same suite without a baseline fetch:

1. Measure the suite.
2. Export the full record, including reference rows.
3. Publish `records/main/<sha>.json` as immutable.
4. Publish `latest.json` last.

## Thresholds

The renderer writes the XCTest baseline thresholds:

- `maxPercentRegression` = 25
- `maxRegression` = 0.01 s
- `maxPercentRelativeStandardDeviation` = 25

The report limit uses the larger of the percentage budget and the absolute
budget, matching the old telemetry rule.

## Prove the gate

Stage:

1. Add a deliberate delay to a gated arm, for example
   `Thread.sleep(forTimeInterval: 0.15)` in `SwiftSoupExtractor.extract`.
2. Open a pull request with the delay. The `gate (stage)` job fails on the
   native XCTest baseline.

Launch:

1. Add a deliberate delay before the first frame, for example
   `Thread.sleep(forTimeInterval: 0.25)` in the app launch path.
2. Open a pull request. The `gate (launch)` job fails on the measured launch
   interval.

## Tool

`tools/benchmark` owns the record, baseline and report logic:

```bash
benchmark export --metrics <json> --manifest <json> --runner-image <id> \
  --xcode <version> [--destination <json>] --head-sha <sha> \
  [--max-percent-regression <percent>] [--max-regression-seconds <seconds>] \
  [--max-relative-standard-deviation <percent>] --out <json>
benchmark render --record <json> --manifest <json> \
  --project apps/apple/ReadLater.xcodeproj --target <name>
benchmark report --current <json> [--baseline <json>] --outcome <value> \
  --markdown <file>
benchmark generate --manifest <json> --out <swift> [--check]
```

`export` reads `xcrun xcresulttool get test-results metrics --format json` and
selects every manifest row. A metric selector can be the exact identifier, a
display name such as `launch`, or the last dotted component of the identifier.
The record stores the identifier Xcode actually reported, so the rendered
baseline is keyed by the same value. `render` refuses a record that lacks any
gated manifest row, so a partial baseline cannot leave new arms unbaselined.

`generate` emits the XCTest methods for every manifest row into a checked-in
Swift file. `--check` fails when the manifest and generated file drift.

## Sources

- `apps/apple/PerformanceTests/StagePerformanceHarness.swift`
- `apps/apple/PerformanceTests/StagePerformanceTests.generated.swift`
- `apps/apple/LaunchPerformanceTests/LaunchPerformanceTests.swift`
- `apps/apple/InteractionPerformanceTests/InteractionPerformanceTests.swift`
- `apps/apple/Sources/App/BenchmarkLaunch.swift`
- `apps/apple/Sources/App/BenchmarkInteractions.swift`
- `apps/apple/Sources/App/BenchmarkTelemetry.swift`
- `fixtures/bench/interaction.txt`
- `benchmarks/native/stage-rows.json`, `benchmarks/native/launch-rows.json`
- `tools/benchmark/src/model.rs`, `render.rs`, `report.rs`, `xcresult.rs`
- `packages/ReadLaterCore/Sources/ReadLaterCore/TelemetryHub.swift` — the
  `launch` signpost interval.
- `.github/workflows/benchmark.yml`
