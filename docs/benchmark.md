# Native benchmarks

`tools/benchmark` is the Rust tool for the app's native performance benchmark. It exports XCTest metrics into records, builds a median/MAD baseline, classifies a current run, and reports gate verdicts. The workflow uses R2 for records, pointers, history and acceptances.

## Benchmark and manifest

The single `interaction` benchmark runs on the `xcode-27` macOS arm64 runner against `ReadLater.xcodeproj` built in `apps/apple`.

| Benchmark | Scheme | Manifest | Configuration |
|---|---|---|---|
| interaction | `ReadLater-InteractionPerformance` | `benchmarks/native/interaction-rows.json` | Developer, 6 iterations in the gate |

The gate uses the shared Developer app artifact. Stage and launch no longer have their own benchmarks, schemes, manifests, jobs, or Release build paths; their tests run inside this benchmark as ungated diagnostics. The manifest rows name each test, metric, fixture, arm and gating flag. `EntryOpenPerformanceTests` opens the long-article fixture from the entry Open button through fetch, extract, plan, ready hold, save and reader presentation to `reader.first_frame`. The active row (`app.readlater.reader.open.active`) owns the gate verdict; `total`, `hold`, and the preserved stage, launch and interaction rows are ungated diagnostics in the same record. The fixture serves real HTML with 480 extracted blocks through a custom `PageFetching` and does not use network IO or a preseeded finished document. Reader pronunciation setup is lazy: opening a document does not construct a speech synthesizer or resolve a voice, so pronunciation services stay out of the open measurement until the lookup Pronounce action runs. Main-actor library snapshots are taken before background raw-page persistence starts, so the measured open never waits behind that write. After the entry tap, the test waits for the app's first-frame telemetry before querying the reader title, so accessibility reads do not walk the reader tree on the app's main thread inside the measured open. The gate artifact includes `entry-telemetry.jsonl` for the entry-open iterations.

`tools/benchmark generate` keeps both generated test files in sync with the single manifest: `StagePerformanceTests` and `JourneySegmentsPerformanceTests` in `apps/apple/PerformanceTests/StagePerformanceTests.generated.swift`, and the UI-driven `JourneyPerformanceTests` in `apps/apple/EntryOpenPerformanceTests/JourneyPerformanceTests.generated.swift`. Stage arm tests and journey segment signposts run only on `long-article-480`. Stage arm rows and journey segments use `reader.` prefixed event names in the manifest and unit harness, including `reader.extract`, `reader.plan`, `reader.invariant`, `reader.save`, `reader.record`, `reader.read`, and `reader.library`; `journey total` measures the entry Open tap to the matching first frame in the app.

The benchmark starts with a fresh baseline history under the current R2 prefix. Old stage, launch and interaction records are never compared. A new window has no baseline yet, so its runs stay inconclusive until the rolling window has enough regime-matching records.

## Tool commands

Build the tool with Cargo, or run it from the repository root:

```bash
cargo run --manifest-path tools/benchmark/Cargo.toml -- --help
```

Subcommands:

| Command | Purpose |
|---|---|
| `generate --manifest <json> --out <swift> [--classes <Class,Class>] [--check]` | Emit generated XCTest source for selected classes, or fail if it is stale. |
| `export` | Read XCTest metrics JSON, test-results summary and manifest; write a record. Excludes tests that the summary reports as failed. |
| `render` | Rewrite a record's rows or check it against a manifest. |
| `baseline --records <a.json,b.json> --current <json> --out-baseline <json> --out-classification <json>` | Build a median/MAD baseline from the rolling window and classify the current record. |
| `classify --current <json> --baseline <json> --out <json>` | Fixed-percentage comparison retained as legacy tooling; the workflow does not call it. |
| `report --current <json> [--baseline <json>] --outcome <value> [--journey-classification <json>] [--markdown <file>]` | Render the report and gate outcome. |
| `aggregate --records <a.json,b.json,c.json> --out <json>` | Combine up to three records for baseline inspection. |
| `history --record <json> [--history <json>] [--latest <json>] --out <json>` | Read-modify-write the benchmark history and add the record. |

Default thresholds are 25% regression, 0.01 s minimum regression and 25% relative standard deviation. A record carries a `regime_version` hash over the manifest, runner, destination and harness declarations. The workflow downloads the newest 40 history keys (falling back to `latest.json`). `baseline` keeps up to 20 newest unique regime-matching runs other than the current run; fewer than 10 runs produce an inconclusive result. The gated statistic is the median of run medians, with robust MAD scales, an effect floor and a small-sample multiplier. No verdict is retried; regression, variance or a single-fixture move fails the gate on the run that produced it.

## Workflow jobs and artifacts

`.github/workflows/apple.yml` runs the native benchmark jobs:

- `gate` runs on pull requests and workflow dispatches unless `record_only` is set. It downloads the recent window from the public R2 prefix, runs the interaction benchmark from the shared Developer artifact, exports the current record, builds the baseline, classifies the single active entry-open row, and posts a report to the job summary.
- `record` runs on main pushes and qualifying dispatches, not on the nightly schedule. It runs the interaction benchmark, publishes a new record, updates the benchmark history and moves the latest pointer. An existing immutable record is verified, not overwritten. It publishes the pointer last and refuses to move it backward in time.
- Acceptance for a regressed head SHA is handled by `.github/workflows/benchmark-accept.yml`. An OWNER, MEMBER or COLLABORATOR comments `/benchmark accept <reason>` on the pull request. The workflow verifies the run, writes an accepted record for the benchmark under `<prefix>/<benchmark>/records/accepted/<sha>.json`, and reruns only the failed gate job. An acceptance applies only to that head SHA. A new window with no regression verdict has nothing to accept.

Workflow environment:

- Public R2 base: `PUBLIC` in `.github/workflows/apple.yml`.
- Prefix: `PREFIX: benchmarks/native/v3-xcode27-20261123.0387.2-27B52`.
- Keys under the prefix: `<benchmark>/<record-key>.json`, `<benchmark>/history.json`, `<benchmark>/latest.json` and `<benchmark>/records/accepted/<sha>.json`. Record objects are cached as immutable; history and pointers have short cache lifetimes.

The gate runs even when no baseline exists; a missing history or pointer produces an inconclusive classification. A malformed measurement, missing classification, failed measured benchmark, or structural finding fails the gate. Enforcement is on by default. The rollback opt-out is either the `report_only` workflow-dispatch input for one run or the repository variable `BENCHMARK_GATE_REPORT_ONLY` set to `true`; either turns regression or variance verdicts into warnings. Inconclusive verdicts always warn and do not block.

## Local checks

Verify the generated stage and journey tests:

```bash
cargo run --quiet --manifest-path tools/benchmark/Cargo.toml -- \
  generate --manifest benchmarks/native/interaction-rows.json \
  --classes StagePerformanceTests,JourneySegmentsPerformanceTests \
  --out apps/apple/PerformanceTests/StagePerformanceTests.generated.swift --check
cargo run --quiet --manifest-path tools/benchmark/Cargo.toml -- \
  generate --manifest benchmarks/native/interaction-rows.json \
  --classes JourneyPerformanceTests \
  --out apps/apple/EntryOpenPerformanceTests/JourneyPerformanceTests.generated.swift --check
```

Run the tool's Rust unit tests with:

```bash
cargo test --manifest-path tools/benchmark/Cargo.toml
```

The benchmark itself needs macOS with Xcode 27.2 and the runner environment; CI is the canonical execution path. The release-guard job separately checks the Release app for debug markers and developer tokens.
