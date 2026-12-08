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
- Metric: `com.apple.dt.XCTMetric_Clock.time.monotonic`, 20 iterations for most
  arms. `invariant`, `sha256`, and `save` use 100, `library` uses 50, and
  `record` uses 200. Those arms also run one untimed warmup pass over the
  selected fixtures, so a sub-millisecond operation is not judged by scheduler
  or cache noise in the first sample.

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

## Manifests

The test identity, arm and fixture mapping lives in a reviewed manifest, not in
a test-name parser:

- `benchmarks/native/stage-rows.json`
- `benchmarks/native/launch-rows.json`

A gated manifest row is rendered as an XCTest baseline row. A reference row is
exported to the report but is not rendered.

## R2 layout

All writes use the existing public `read-later-dev` bucket under
`benchmarks/native/v2-xcode27-20261123.0387.2-27B52/`. The previous
`benchmarks/native/v2/` records are legacy Xcode 16.4 and are not compared
across toolchains.

- `stage/latest.json` — current stage record. Last write.
- `stage/history.json` — run-keyed entries, newest first, each with its record
  key, head SHA, run ID, recording time and regime version.
- `stage/records/main/<sha>-<run_id>.json` — immutable stage records, one per
  `main` run.
- `launch/latest.json` — current launch record. Last write.
- `launch/history.json` — run-keyed entries, newest first.
- `launch/records/main/<sha>-<run_id>.json` — immutable launch records, one per
  `main` run.

A record keeps the head SHA, run ID, recording time and `regime_version`.
`regime_version` hashes the harness schema, center statistic, iteration counts,
warmup policy, manifest schema, Xcode version, runner image and destination
architecture. Application or package code is not an input, so an ordinary change
keeps the version. The harness declares those inputs in its manifest's `harness`
block.

A missing pointer is a normal first run. The job measures, renders a bootstrap
baseline from that measurement, reruns the suite to prove the round-trip, and
publishes nothing on a pull request. A main run writes one immutable record per
run, prepends its key to the history, and writes the pointer last.

The gate fetches `history.json` and aggregates the recorded means into a median
per test. When the history is absent, it falls back to `latest.json`. A history
entry that names a missing or unreadable record is an error, not a skip. The
aggregate keeps the record schema; the optional `baseline_records` field states
how many main records contributed.

The record keeps the runner image, Xcode version, architecture, destination and
the measured configuration. The baseline is rendered for that destination UUID
under `ReadLater.xcodeproj/xcshareddata/xcbaselines/`.

## Pull request

`benchmark` runs one matrix job per suite, both report-only in branch protection:

1. Pull `<suite>/history.json` and up to three run-keyed records from R2. When
   the history is absent, fall back to `<suite>/latest.json`.
2. Aggregate the records into a median baseline per test.
3. Render it as an XCTest baseline for the pinned destination. The rendered
   limits are explicitly `1000000000` for percent regression, absolute
   regression seconds, and percent RSD. That is effectively unbounded: XCTest
   only loads the baseline and reports metrics, so it cannot fail on a metric
   comparison, including a noisy sample over 100% RSD. The Rust gate keeps the
   25% comparison.
4. Run the Release suite.
5. Export every row from the result bundle into `current.json`. A missing gated
   row fails the export.
6. Classify the measurement against the real 25% limits. A single-sample
   outlier or an RSD breach is variance; retry the suite once. A consistent mean
   regression does not retry.
7. If there was no baseline, render a bootstrap baseline from `current.json`,
   rerun the suite, and check that XCTest loaded `baselineAverage`.
8. Report the table, the contributing record count, the classification, and the
   retry result. The report records a failed comparison; the job stays green.

The native benchmark gate reports on pull requests and does not block them. A
regression or variance classification is a warning annotation and a successful
job; the report is the signal. A missing measurement, a missing baseline, an
unloaded rendered baseline, a structural classification finding such as
`missing-baseline` or `invalid-baseline`, or a failed measured suite still
fails the job. The check is not required in branch protection.
A `workflow_dispatch` runs the gate for the selected branch against the same
main baseline, so the classification can be exercised without opening a PR.

## Main

The record job runs the same suite without a baseline fetch:

1. Measure the suite.
2. Export the full record, including reference rows, its run key and its regime.
3. Publish `records/main/<sha>-<run_id>.json` as immutable.
4. Publish `history.json` with the new entry first.
5. Publish `latest.json` last.

## Thresholds

The Rust gate applies these comparison thresholds:

- `maxPercentRegression` = 25
- `maxRegression` = 0.01 s
- `maxPercentRelativeStandardDeviation` = 25

The XCTest baseline rendered for a gate run does not carry these values. It
carries the effectively unbounded bootstrap-only limits described above, so
XCTest only loads the baseline and reports metrics.

The report limit uses the larger of the percentage budget and the absolute
budget, matching the old telemetry rule.

The limits do not move for the aggregate baseline; only the baseline value
changes. The gate compares the current mean against the median of the last three
main records. After a failed XCTest measurement, `benchmark classify` reports
one of:

- **consistent regression** — the mean is over the limit and more than one
  sample is over it; fail without a retry.
- **variance** — the mean is over the limit from one sample only, or the
  relative standard deviation is over 25%; retry the suite once.
- **pass** — no gated row exceeds either limit.
- **inconclusive** — no gated row was available to classify.

## Prove the gate

Stage:

1. Add a deliberate delay to a gated arm, for example
   `Thread.sleep(forTimeInterval: 0.15)` in `SwiftSoupExtractor.extract`.
2. Open a pull request with the delay. The `gate (stage)` report records a
   consistent regression and no retry; the job stays green.

Launch:

1. Add a deliberate delay before the first frame, for example
   `Thread.sleep(forTimeInterval: 0.25)` in the app launch path.
2. Open a pull request. The `gate (launch)` report records the failed
   comparison; the job stays green.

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
  [--classification <json>] [--retry-classification <json>] --markdown <file>
benchmark aggregate --records <a.json,b.json,c.json> --out <json>
benchmark classify --current <json> --baseline <json> --out <json>
benchmark history --record <json> [--history <json>] [--latest <json>] \
  --out <json>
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
- `benchmarks/native/stage-rows.json`, `benchmarks/native/launch-rows.json`
- `tools/benchmark/src/model.rs`, `render.rs`, `report.rs`, `xcresult.rs`
- `packages/ReadLaterCore/Sources/ReadLaterCore/TelemetryHub.swift` — the
  `launch` signpost interval.
- `.github/workflows/benchmark.yml`
