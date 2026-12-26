# Read Later

A read-aloud reader for iOS and macOS. This repository holds the app, Swift packages, fixture corpus, JSON contracts, design tokens and local verification tools. Article ingest, library, spoken-word playback, on-device dictionary pack install and diagnostics are wired. Remote sync is not wired; `SyncOplog` records local domain changes.

## Prerequisites

- Xcode 27.2 (27B52) and XcodeGen 2.46.0 for the Apple app. CI uses the `xcode-27` runner and installs XcodeGen 2.46.0.
- Swift toolchain for package tests and `tools/blockplan`.
- Rust toolchain for `tools/benchmark`, `tools/devicebench`, `tools/packbench` and `tools/tokens`.
- Python 3 with `jsonschema` for `tools/contracts/validate.py`.
- `wrangler` only for publishing packs. `swift-format`, `shellcheck` and `actionlint` are optional local lint tools.

## Build and run

Work in `apps/apple`:

```bash
cd apps/apple
cp Config/Developer.xcconfig.example Config/Developer.xcconfig  # once; set your team for device builds
xcodegen generate
```

Build and open on macOS:

```bash
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'platform=macOS' \
  -derivedDataPath build -configuration Developer \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO build
open -n ./build/Build/Products/Developer/ReadLater.app
```

Build and launch on the iOS simulator:

```bash
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath build -configuration Developer \
  CODE_SIGNING_ALLOWED=NO build
open -a Simulator
xcrun simctl install booted ./build/Build/Products/Developer-iphonesimulator/ReadLater.app
xcrun simctl launch booted app.readlater.reader
```

If the iOS platform is missing, run `xcodebuild -downloadPlatform iOS`. Physical iPhone signing, tests, the snapshot harness, visual baselines and diagnostics export are documented in [`apps/apple/README.md`](apps/apple/README.md).

## Tests

Run each Swift package's tests from the repository root:

```bash
for pkg in packages/ReadLaterCore packages/ReadLaterPacks packages/ReadLaterStore packages/ReadLaterUI; do
  swift test --package-path "$pkg" -Xswiftc -warnings-as-errors
done
```

Validate the JSON contracts and fixtures:

```bash
python3 tools/contracts/validate.py
```

The validator needs the Python `jsonschema` package. It checks the contract schemas and fixtures, block-plan page source paths and hashes, and fixture manifest file hashes. It does not compare manifest page classes with per-page expected JSON; see [`fixtures/AGREEMENT.md`](fixtures/AGREEMENT.md).

CI runs lint, contract validation, package tests on macOS and Linux, app builds, end-to-end journeys, visual suites, native benchmark gates and recording, and release-guard checks. The workflow files are in `.github/workflows`.

## Design system

`design/tokens.json` is the source for the Calm Editorial tokens. The Rust generator writes the Swift, CSS, Kotlin, XAML, specimen and index outputs:

```bash
cargo run --release --manifest-path tools/tokens/Cargo.toml            # write
cargo run --release --manifest-path tools/tokens/Cargo.toml -- --check # verify
```

Run the check after a token or emitter edit. CI does not run it. The layers, generated files and platform rules are in [`docs/design-system.md`](docs/design-system.md).

## Benchmarks

The benchmark tool generates checked-in performance tests, exports XCTest results, builds median/MAD baselines and reports gate verdicts. The generated stage and journey tests must match the single interaction manifest:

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

Run the Rust tests with `cargo test --manifest-path tools/benchmark/Cargo.toml`.

Benchmarks, commands, storage layout and gate semantics are in [`docs/benchmark.md`](docs/benchmark.md).

## Logs and contracts

`TelemetryLog` is the JSONL measurement log. `SyncOplog` is the SQLite sync domain log. Their fields, files and invariants are in [`docs/telemetry-and-sync-oplog.md`](docs/telemetry-and-sync-oplog.md).

JSON schemas live in `contracts/`. The block-plan schema is shared with the research gate; the pack-manifest schema describes files served by the pack registry.

## Where things live

| Path | Contents |
|---|---|
| `apps/apple/` | XcodeGen spec, multiplatform app target, platform code, E2E/visual/performance tests and demo pack resources |
| `packages/ReadLaterCore/` | Block model, extraction, spoken plan, speech queue and protocols |
| `packages/ReadLaterPacks/` | Pack manifest, verifier, index, installer and registry client |
| `packages/ReadLaterStore/` | GRDB/SQLite store, migrations, FTS search, raw pages and sync oplog |
| `packages/ReadLaterUI/` | Calm Editorial views, reader surface, lookup and library UI |
| `contracts/` | Draft 2020-12 JSON schemas and valid/invalid fixtures |
| `fixtures/` | 20 pinned page fixtures, manifest, block plans and expected JSON |
| `design/` | Token source, generated platform outputs and specimen pages |
| `benchmarks/native/` | Native benchmark manifests |
| `docs/` | ADRs, design system, benchmark, telemetry and agent notes |
| `tools/benchmark/` | Generate tests, export results, baseline and report |
| `tools/blockplan/` | Swift extracted-plan command |
| `tools/contracts/` | Contract and fixture validator |
| `tools/devicebench/` | Device audio recording and response measurement |
| `tools/packbench/` | Pack measurement harness |
| `tools/registry/` | Pack publisher script and notes |
| `tools/tokens/` | Design-token generator for six outputs |
| `vendor/` | Licensed third-party source; leave headers intact |

The app's post-build script stamps the short Git SHA into `GitSHA.txt` inside the bundle and adds a fallback `GitSHA` Info.plist key. Diagnostics reads `GitSHA.txt` first.

## Rules

- Design values come from `design/tokens.json` only. A view reads a semantic token name. Never edit a file under `Generated/` or `design/generated/`; edit the JSON and run the generator.
- Stored spoken sentences are exact slices of block text. Ordered-list ordinal and definition-term prefixes are applied at speech time. The builder records slice violations in `validation_failures`; no load-time check blocks playback. See [`docs/adr/0007-speech-callback-and-plan-validation.md`](docs/adr/0007-speech-callback-and-plan-validation.md).
- The two logs stay separate. See [`docs/telemetry-and-sync-oplog.md`](docs/telemetry-and-sync-oplog.md) and [`docs/adr/0004-two-logs.md`](docs/adr/0004-two-logs.md).
