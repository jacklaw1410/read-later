# Native benchmarks

`tools/benchmark` is the Rust tool for the app's native performance suites. It generates checked-in XCTest files from manifests, exports XCTest metrics into records, builds a median/MAD baseline, classifies a current run, and reports gate verdicts. The workflow uses R2 for records, pointers, history and acceptances.

## Suites and manifests

All three suites run on the `xcode-27` macOS arm64 runner against `ReadLater.xcodeproj` built in `apps/apple`.

| Suite | Scheme | Manifest | Configuration |
|---|---|---|---|
| stage | `ReadLater-Performance` | `benchmarks/native/stage-rows.json` | Release |
| launch | `ReadLater-LaunchPerformance` | `benchmarks/native/launch-rows.json` | Release |
| interaction | `ReadLater-InteractionPerformance` | `benchmarks/native/interaction-rows.json` | Developer, 6 iterations in the gate |

The manifest rows name each test, metric, fixture, arms and gating flag. `tools/benchmark` generates `apps/apple/PerformanceTests/StagePerformanceTests.generated.swift` from the stage manifest; the other two test files are hand-written in `apps/apple/LaunchPerformanceTests` and `apps/apple/InteractionPerformanceTests`. The CI lint job runs `generate --check` for the generated stage file. The other manifests are consumed by `export` and the gate.

## Tool commands

Build the tool with Cargo, or run it from the repository root:

```bash
cargo run --manifest-path tools/benchmark/Cargo.toml -- --help
```

Subcommands:

| Command | Purpose |
|---|---|
| `generate --manifest <json> --out <swift> [--check]` | Emit the generated XCTest source, or fail if it is stale. |
| `export` | Read XCTest metrics JSON, test-results summary and manifest; write a record. Excludes tests that the summary reports as failed. |
| `render` | Rewrite a record's rows or check it against a manifest. |
| `baseline --records <a.json,b.json> --current <json> --out-baseline <json> --out-classification <json>` | Build a median/MAD baseline from the rolling window and classify the current record. |
| `classify --current <json> --baseline <json> --out <json>` | Fixed-percentage comparison retained as legacy tooling; the workflow does not call it. |
| `report --current <json> [--baseline <json>] --outcome <value> [--journey-classification <json>] [--markdown <file>]` | Render the report and gate outcome. |
| `aggregate --records <a.json,b.json,c.json> --out <json>` | Combine up to three records for baseline inspection. |
| `history --record <json> [--history <json>] [--latest <json>] --out <json>` | Read-modify-write the suite history and add the record. |

Default thresholds are 25% regression, 0.01 s minimum regression and 25% relative standard deviation. A record carries a `regime_version` hash over the manifest, runner, destination and harness declarations. The workflow downloads the newest 40 history keys (falling back to `latest.json`). `baseline` keeps up to 20 newest unique regime-matching runs other than the current run; fewer than 10 runs produce an inconclusive result. The gated statistic is the median of run medians, with robust MAD scales, an effect floor and a small-sample multiplier. A broad regression is not retried; within-run variance or a move driven by one fixture gets one measured retry.

## Workflow jobs and artifacts

`.github/workflows/apple.yml` runs the native jobs:

- `gate` runs on pull requests and workflow dispatches unless `record_only` is set. It downloads the recent window from the public R2 prefix, runs the measured suite, exports the current record, builds the baseline, classifies it, optionally retries variance once, and posts a report to the job summary.
- `record` runs on main pushes and qualifying dispatches, not on the nightly schedule. It runs each suite, publishes a new record, updates the suite history and moves the latest pointer. An existing immutable record is verified, not overwritten. It publishes the pointer last and refuses to move it backward in time.
- Acceptance for a regressed head SHA is handled by `.github/workflows/benchmark-accept.yml`. An OWNER, MEMBER or COLLABORATOR comments `/benchmark accept <reason>` on the pull request. The workflow verifies the run, writes an accepted record for each regressed suite under `<prefix>/<suite>/records/accepted/<sha>.json`, and reruns the failed workflow. An acceptance applies only to that head SHA.

Workflow environment:

- Public R2 base: `PUBLIC` in `.github/workflows/apple.yml`.
- Prefix: `PREFIX: benchmarks/native/v2-xcode27-20261123.0387.2-27B52`.
- Keys under the prefix: `<suite>/<record-key>.json`, `<suite>/history.json`, `<suite>/latest.json` and `<suite>/records/accepted/<sha>.json`. Record objects are cached as immutable; history and pointers have short cache lifetimes.

The gate runs even when no baseline exists; a missing history or pointer produces an inconclusive classification. A malformed measurement, missing classification, failed measured suite, or structural finding fails the gate. Enforcement is on by default. The rollback opt-out is either the `report_only` workflow-dispatch input for one run or the repository variable `BENCHMARK_GATE_REPORT_ONLY` set to `true`; either turns regression or variance verdicts into warnings. Inconclusive verdicts always warn and do not block.

## Local checks

Generate or verify the checked-in stage tests:

```bash
cargo run --quiet --manifest-path tools/benchmark/Cargo.toml -- \
  generate --manifest benchmarks/native/stage-rows.json \
  --out apps/apple/PerformanceTests/StagePerformanceTests.generated.swift \
  --check
```

Run the tool's Rust unit tests with:

```bash
cargo test --manifest-path tools/benchmark/Cargo.toml
```

The benchmark suites themselves need macOS with Xcode 27.2 and the simulator/runner environment; CI is the canonical execution path. The release-guard job separately checks the Release app for debug markers and developer tokens.
