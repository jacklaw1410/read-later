# Native benchmark gate

The first native performance gate. One Release XCTest performance test measures
the shipped SwiftSoup extractor against one committed fixture. The record
travels through R2 and is rendered back into Xcode's own baseline format on the
next run.

The old telemetry judge is unchanged. It keeps its own baseline and stays
report-only. This gate uses a different R2 prefix and never reads
`benchmarks/v1`.

## What runs

- Target: `ReadLaterPerformanceTests` in `apps/apple`.
- Scheme: `ReadLater-Performance`, test action pinned to Release.
- Test: `ExtractPerformanceTests/testExtractPerformance`.
- Fixture: `fixtures/pages/005-great-work.html`, bundled as a test resource.
- Metric: `com.apple.dt.XCTMetric_Clock.time.monotonic`, 20 iterations.

The test parses the fixture once and checks that the shipped extractor returns
blocks. That correctness check runs before `measure`. The measured block calls
the same `SwiftSoupExtractor.extract` path with the same fixture.

## R2 layout

- `benchmarks/native/v1/latest.json` — the current baseline record. Last write.
- `benchmarks/native/v1/records/main/<sha>.json` — immutable main records.

A record is portable and independent of Xcode's plist layout:

```json
{
  "schema": 1,
  "test": "ExtractPerformanceTests/testExtractPerformance()",
  "metric": "com.apple.dt.XCTMetric_Clock.time.monotonic",
  "fixture": "005-great-work.html",
  "samples": {
    "count": 20,
    "mean": 0.052,
    "standard_deviation": 0.001,
    "values": [0.051, 0.053]
  },
  "destination": {
    "local_computer": {"model_code": "Mac14,2"},
    "target_device": {"model_code": "Mac14,2"},
    "target_architecture": "arm64"
  },
  "runner": {
    "image": "macos-15-20250714",
    "xcode": "Xcode 16.4",
    "os": "macos15",
    "architecture": "arm64"
  }
}
```

The destination block is abbreviated above. The tool writes every field Xcode
uses to match a baseline to a host.

## Pull request

`extract-gate` runs on `macos-15`.

1. Pull `latest.json` from R2.
2. Render `.xcbaseline` under
   `apps/apple/ReadLater.xcodeproj/xcshareddata/xcbaselines/` for the destination
   stored in the baseline record. The target bundle name comes from
   `project.pbxproj`. A different runner fingerprint is therefore reported as a
   missing baseline, not silently measured against another host.
3. Run the Release test with `xcodebuild test`.
4. Export the measured values from the result bundle.
5. Write a summary and fail the check when the native baseline fails.

The job is report-only because it is not required in branch protection. A red
check reports the regression. It does not block the merge. If no main baseline
exists yet, the job measures once, renders that record as a bootstrap baseline,
and runs the test a second time to prove the native baseline round-trip.

## Main

`extract-record` runs on `macos-15` after a push to `main`.

1. Run the same Release test. Any failure stops this job.
2. Export mean, standard deviation, sample count, runner image, Xcode version,
   run destination, head SHA and run ID.
3. Publish `records/main/<sha>.json` as immutable.
4. Publish `latest.json` last.

A rerun of the same commit does not rewrite its record. The pointer only moves
forward by `recorded_at`, so a delayed run cannot replace a newer baseline.

## Thresholds

The renderer writes:

- `maxPercentRegression` = 25
- `maxRegression` = 0.01 s
- `maxPercentRelativeStandardDeviation` = 25

XCTest fails a measured mean that is worse than both the absolute and the
percentage limit. It also fails a single iteration above the run mean by more
than four times the relative standard deviation limit, so that limit is 25, not
10. Extract runs of roughly 100 ms regularly show one scheduling outlier above
40%. Tune these in `.github/workflows/benchmark.yml` after more main
runs. The pull-request job is report-only, so tuning cannot block a merge.

## Prove the gate

1. Add a deliberate delay to `SwiftSoupExtractor.extract`, for example
   `Thread.sleep(forTimeInterval: 0.15)`.
2. Open a pull request with the delay. `extract-gate` only runs on
   `pull_request`.
3. The `extract-gate` job fails on the native XCTest baseline.
4. Remove the delay. The same branch passes against the same baseline.

Do not commit the deliberate delay.

## Bootstrap and rollback

The first `extract-record` run on `main` seeds the prefix. Before that run, pull
requests measure without a baseline and report `passed` after the bootstrap
round-trip.

To roll back the gate, disable the `benchmark` workflow or remove it from
required checks. The old telemetry judge and its R2 prefix are untouched. The
Native records stay readable under `benchmarks/native/v1`.

The workflow needs the `benchmark-write` environment with the existing
`CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` secrets.

## Tool

`tools/benchmark` owns the record and baseline logic:

```text
benchmark export --metrics <json> --test <Class/test> --metric <id> ...
benchmark render --record <json> --project <ReadLater.xcodeproj> --target <name>
benchmark report --current <json> [--baseline <json>] --outcome <value>
```

`export` reads `xcrun xcresulttool get test-results metrics`. `render` writes
`Info.plist` and the baseline plist. `report` writes the job summary.
