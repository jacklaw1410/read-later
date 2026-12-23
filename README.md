# Read Later — app

iOS 17+ / macOS 14+ reading app. Paste a link, listen, tap a word.

**Status:** first milestone. The pipeline compiles and the reader runs against a fixed
document. Extraction from the network, pack download and sync are not wired yet.

The research that produced this design lives in `read-later-research`. That repo is
append-only evidence; this one is code.

## 1. What this repo is

One multiplatform app target (`apps/apple`, XcodeGen spec in `project.yml`).
Four Swift packages hold the model, packs, storage and UI tokens.
`contracts/` holds versioned JSON Schemas shared with the research repo.
`fixtures/` holds 20 committed pages and their expected block plans.
`tools/` holds the block-plan dumper and the pack registry publisher.

## 2. Prerequisites

| Tool | Version on this machine | Check with |
|---|---|---|
| Xcode | 27.2 (27B52) | `xcodebuild -version` |
| XcodeGen | 2.46.0 | `xcodegen --version` |
| Swift | 6.4.2 (Apple) | `swift --version` |
| Node | v26.13.1 — only for pack publish via `wrangler` | `node --version` |
| Rust | 1.99.1 | `cargo --version` |

Install XcodeGen 2.46.0 (for example from the 2.46.0 release archive); CI
installs that pinned version and asserts `Version: 2.46.0`.
The generated `.xcodeproj` is not committed. `project.yml` is the source.
Run `xcodegen generate` before any `xcodebuild` call, and after any change
to `project.yml` or to the file list.

Every Xcode build uses the `Developer` configuration. Copy
`apps/apple/Config/Developer.xcconfig.example` to
`apps/apple/Config/Developer.xcconfig` once before generating. The placeholder
team id is fine for simulator and macOS builds; set your team id for device
builds.

## 3. Build and boot on macOS

Work in `apps/apple`.

```bash
cd apps/apple
xcodegen generate
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'platform=macOS' \
  -derivedDataPath build -configuration Developer \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO build
```

Success looks like `** BUILD SUCCEEDED **` and this file:

```
apps/apple/build/Build/Products/Developer/ReadLater.app
```

Open it with `open` (this registers the launch with LaunchServices, which the
snapshot harness needs):

```bash
open -n ./build/Build/Products/Developer/ReadLater.app
```

## 4. Build and boot on the iOS simulator

Work in `apps/apple`. Use `CODE_SIGNING_ALLOWED=NO` (the `project.yml` default).
Run `xcodegen generate` first if you have not done so yet.

```bash
cd apps/apple
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath build -configuration Developer \
  CODE_SIGNING_ALLOWED=NO build
open -a Simulator
xcrun simctl install booted ./build/Build/Products/Developer-iphonesimulator/ReadLater.app
xcrun simctl launch booted app.readlater.reader
```

If the simulator runtime is missing, download it first (about 7 GB):

```bash
xcodebuild -downloadPlatform iOS
```

## 5. Build and run on a physical iPhone

**Run on 2026-11-12:** build succeeded, install succeeded, first launch was
denied until the profile was trusted on the phone.

You need an Apple Developer team. A free personal team works, but its
provisioning profile expires after 7 days. Renew it in Xcode when it lapses.

1. Read the team id from the Xcode account, not from the certificate.

```bash
plutil -p ~/Library/Preferences/com.apple.dt.Xcode.plist \
  | grep -A4 IDEProvisioningTeamByIdentifier
```

2. Build with the `Developer` configuration. Signing rides on that
   config (automatic, Apple Development identity for the device slice):
   Xcode does not apply a command-line `CODE_SIGNING_ALLOWED` to a target
   that sets it, so the phone settings live on `Developer` instead of a
   separate config. `Developer` is Release-optimized and carries the
   `DEVELOPER` launch surface on the app target.

```bash
cd apps/apple
cp Config/Developer.xcconfig.example Config/Developer.xcconfig  # once; add your team id
xcodegen generate
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -configuration Developer \
  -destination 'id=<UDID>' \
  -derivedDataPath build-device \
  -allowProvisioningUpdates build
```

`-allowProvisioningUpdates` lets xcodebuild register the App ID and create the
profile; without it the build fails with `No profiles … were found`. The build
lands in `build-device/Build/Products/Developer-iphoneos/ReadLater.app`, so
install the `Developer-iphoneos` path explicitly.

3. Install and launch:

```bash
APP=build-device/Build/Products/Developer-iphoneos/ReadLater.app
xcrun devicectl device install app --device <UDID> "$APP"
xcrun devicectl device process launch --device <UDID> app.readlater.reader
```

4. On the phone, trust the developer certificate under
   Settings → General → VPN & Device Management. Until then the launch fails
   with `… its profile has not been explicitly trusted by the user`.

Keep the team id out of commits: it lives in `apps/apple/Config/Developer.xcconfig`,
which is gitignored. Only `Config/Developer.xcconfig.example` is committed.

## 6. Tests

Work in each package directory. `swift test` covers every package.
Counts below were observed on 2026-11-27 with Swift 6.4.2.

| Package | Command | Observed |
|---|---|---|
| `ReadLaterCore` | `swift test` in `packages/ReadLaterCore` | 127 swift-testing tests pass |
| `ReadLaterPacks` | `swift test` in `packages/ReadLaterPacks` | 52 swift-testing tests pass |
| `ReadLaterStore` | `swift test` in `packages/ReadLaterStore` | 94 swift-testing tests pass |
| `ReadLaterUI` | `swift test` in `packages/ReadLaterUI` | 63 swift-testing tests pass |

```bash
cd packages/ReadLaterCore && swift test
cd ../ReadLaterPacks && swift test
cd ../ReadLaterStore && swift test
cd ../ReadLaterUI && swift test
```

`ReadLaterTestKit` is a fixture library, not a test bundle. It has no
`Package.swift` and no tests of its own.
The package suites above are unit tests. They do not launch the app. The
end-to-end journeys live in `apps/apple/E2ETests`; see below.

The four package suites run on Linux. Install Swift 6.4.2, `libsqlite3-dev` and
`zlib1g-dev`, then run the `swift test` commands above. On Linux the packages
resolve `swift-crypto` through a platform condition, use the system zlib for raw
pages, and compile SwiftUI views only where SwiftUI exists. Tests that need a
view kit stay Apple-only; the pure view logic runs everywhere.

### UI journeys

`apps/apple/E2ETests` holds the end-to-end journeys, grouped by feature. One
bundle serves both destinations. To run them:

```bash
cd apps/apple
xcodegen generate
xcodebuild test -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  CODE_SIGNING_ALLOWED=NO
```

For macOS, replace the destination with `-destination 'platform=macOS'` and add the signing flags:
`CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO`.

A journey launches the built app, taps real views and uses the scripted voice.
It asserts wiring, not voice timing.

The background test (`LifecycleTests.test_backgroundPausesAndReturns`) is
iOS-only: it presses the Home button, which macOS has no equivalent for, so it
skips there. Simulator video exists only on `e2e-full`: that job records the
booted simulator to `artifacts/e2e-ios.mp4` and uploads it for 7 days.
`e2e-core` stays video-free.

### Debug launch surface

`--debug.preset=e2e` resets the store and the defaults, selects the scripted
voice, turns animations off, pins the light appearance and the English locale.
A journey can override one field of the preset:

| Flag | Values |
|---|---|
| `--debug.reset` | `store`, `defaults`, `all` |
| `--debug.voice` | `system`, `scripted` |
| `--debug.voice-pace` | milliseconds per word, 20 to 60000, default 80 |
| `--debug.animations` | `on`, `off` |
| `--debug.appearance` | `system`, `light`, `dark` |
| `--debug.locale` | a locale identifier, for example `zh_HK` |
| `--debug.snapshot` | a directory for the snapshot harness (§7) |

`--debug.snapshot` starts the harness, which pins its snapshot appearance from
`--debug.appearance=light|dark` (light when unset), the `en` locale and disabled
animations; the other rows override a preset field for regular Developer launches.

The interaction harness (`InteractionPerformanceTests`) also passes
`--debug.telemetryDir` and `--debug.storeDir`; its warm-up and iteration
counts ride in the runner environment (`READ_LATER_BENCH_WARMUPS`,
`READ_LATER_BENCH_ITERATIONS`), not in launch flags. The snapshot harness
reads `--debug.snapshot` (§7). A store directory override
points the resume store and the debug reset at the same directory. Reset deletes
only `store.sqlite`, `store.sqlite-wal`, and `store.sqlite-shm`, never the
directory itself.

The surface compiles in the Release-optimized `Developer` configuration. No flag means production behaviour. The Production Release
binary must not contain the `--debug.` marker. An unknown key or a bad value is
ignored with a warning, never a crash.

`Developer` sets `DEVELOPER` on the app target only: Xcode does not deliver a
custom config's compilation condition to local SwiftPM package targets. The
launch parser therefore lives in the app target (`Sources/App/LaunchOptions.swift`).
Parser unit coverage is integration-only. `E2ETests/LaunchSurfaceTests.swift`
launches with a temporary `--debug.storeDir`, opens the seeded article from
that store, and asserts the seeded `store.sqlite` landed there (and that the
reset cleared a stale entry without deleting sibling files).
Stage and launch performance gates stay on Production Release.

## 7. The snapshot harness

`SnapshotHarness.swift` drives the real reader session and writes PNGs of the
running window. It captures entry, library, settings, entry-progress, reader,
playing, playing-scrolled, hold, footnote, middle blocks, notes, miss-offer,
miss-resolved and hit.

A SwiftUI sheet is its own window on macOS, so the library and settings
captures grab the attached sheet, not the parent behind it. On iOS the sheet is
presented in the same window, so those captures include it. The model owns the
two presentation flags, so the harness raises the same sheets the buttons
raise.

Build the Developer app, then launch it with `open -n` and pass the output
directory in `--debug.snapshot`:

```bash
cd apps/apple
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'platform=macOS' \
  -derivedDataPath build -configuration Developer build
open -n ./build/Build/Products/Developer/ReadLater.app --args \
  --debug.preset=e2e --debug.snapshot=/tmp/rlsnap
```

The harness uses the launch appearance (`--debug.appearance=light|dark`, light
when unset), pins `en` locale and disabled animations inside the app, and ignores
host settings; it also pins the platform appearance to match. It writes
`snapshot-complete.json` after the final case, or `snapshot-failed.json` when a
capture or readiness check fails.

PNGs land in the directory you name (`/tmp/rlsnap` above).
On macOS the harness pins the window to 430 × 760; it does not guarantee
byte-identical output across runs or environments. On the iPhone simulator it
captures the real window at the simulator's native screen bounds and scale and
records the actual pixel size in the marker. `SnapshotiOSCaptureTests` proves
that path in the `e2e-full` iOS job. Open the app bundle with `open -n`, as in
the command above. Running `Contents/MacOS/ReadLater` directly writes no captures.

### Visual baselines

`apps/apple/VisualTests` is the `ReadLaterVisualTests` UI-test bundle (scheme
`ReadLater-Visual`). It launches the real app once per mode with
`--debug.snapshot`, `--debug.storeDir`, `--debug.preset=e2e` and the mode's
`--debug.appearance`, then compares every registry capture with the committed
PNG under `apps/apple/VisualTests/__Snapshots__/<mode>/<case>.png`. The real
modes are `macos-430x760-light`, `macos-430x760-dark`, `iphone17-light`, and
`iphone17-dark`. Pull requests and dispatch run the two macOS modes; the nightly
run and dispatch run the two iPhone 17 simulator modes in the `visual-ios` job.
The UI-test bundle compiles for macOS and iOS, and each platform runs only its
own modes.

Capture a throwaway set with the Developer harness above. Compare and record
with the UI-test scheme:

```bash
cd apps/apple
xcodegen generate
xcodebuild test -project ReadLater.xcodeproj -scheme ReadLater-Visual \
  -configuration Developer -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO
```

On the iOS simulator, run the same scheme with:

```bash
xcodebuild test -project ReadLater.xcodeproj -scheme ReadLater-Visual \
  -configuration Developer \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  CODE_SIGNING_ALLOWED=NO
```

Verify is the default and never writes a reference. Comparison uses the shared
`VisualTolerance` constant (`0.99` passed as both precision and perceptual
precision, so at least 99% of pixels must stay within Delta-E 1): the suite
enforces tolerance, not identical pixels. To update baselines, opt in with
`TEST_RUNNER_READ_LATER_UPDATE_SNAPSHOTS=1` (the code also accepts bare
`READ_LATER_UPDATE_SNAPSHOTS=1`); add
`TEST_RUNNER_READ_LATER_VISUAL_CASE=<case>` and/or
`TEST_RUNNER_READ_LATER_VISUAL_MODE=<mode>` to update only those visual-suite
files. Failed comparisons attach the actual capture, reference, and diff image
to the result bundle. The pull-request `visual (macos)` job runs both modes,
exports those attachments to `screenshots`, uploads them with the result bundle,
and reports the runner image version, runner OS version and Xcode build in the
job summary; `visual (ios simulator)` reports the same environment.

Behaviour E2E journeys compare their critical-frame checkpoints in place with the
same tolerance constant and snapshot-update flag. References live under
`apps/apple/E2ETests/__Snapshots__/<venue>/<checkpoint>.png`, where `<venue>` is
`macos` for the core journeys and `ios` for the nightly journeys. Baselines have
no appearance suffix because each venue runs one deterministic appearance. Select
E2E tests with XCTest `-only-testing:` to update baselines; selecting a test
updates every checkpoint it captures (some tests capture two). Journeys without a
checkpoint take no screenshots, and CI uploads checkpoint captures and diffs on
green and failing runs.

Record and review checklist:

1. Investigate the root cause of the mismatch before changing a reference.
2. Confirm the visual change is intentional.
3. Review the diff for every changed baseline, case by case.
4. Record only after the first three steps pass, using the narrowest case/mode
   selection, and commit the updated PNGs with the code that caused them.

A runner image version, Xcode, or XcodeGen toolchain change is a reviewable
baseline re-record event: treat the re-record as an intentional visual change,
review every diff, and record on the pinned toolchain. CI runs verify only and
never records.

Known limitation: in a `--debug.snapshot` launch, `AVSpeechSynthesizer` starts the
utterance and then delivers no word-boundary callbacks. The harness advances
the wash itself (`simulateWash`, Developer builds) at the measured reference
pace of 429 ms a word. Screenshots show where the voice would be, not live
speech tracking.

## 8. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `xcodebuild: error: The project 'ReadLater.xcodeproj' does not exist` | `xcodegen generate` never ran, or the file list changed | Run `xcodegen generate` in `apps/apple`, then retry |
| `Ad Hoc code signing is not allowed with SDK 'iOS 27.2'` | Ad-hoc signing (`CODE_SIGN_IDENTITY="-"` with signing on) against the iOS SDK | Use `CODE_SIGNING_ALLOWED=NO` for simulator builds. Seen in the past; on Xcode 27.2 ad-hoc signing also builds clean |
| Simulator list is empty or the build asks for a runtime | iOS simulator runtime is not installed | Run `xcodebuild -downloadPlatform iOS` (about 7 GB), then retry |
| No PNGs appear after a snapshot run | Binary was run directly instead of through LaunchServices, or the harness is not in a Developer build | Launch with `open -n … --args --debug.snapshot=<dir>`, not by path to the binary |
| Wash stays on word zero in a `--debug.snapshot` launch | Word-boundary callbacks do not arrive in that launch | Expected. The harness drives the wash itself. See §7 |
| `error: Could not find Package.swift` in `packages/ReadLaterTestKit` | TestKit is a source library inside the app project, not a package | Do not run `swift test` there. Test it through the packages that use it |
| `The app identifier "…" cannot be registered to your development team because it is not available` | the bundle id is already registered to another Apple team; ids are unique across all accounts | Change `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml` to a unique id, then `xcodegen generate` |
| `No profiles for '…' were found` | Xcode has not created a profile for this bundle id and team | Add `-allowProvisioningUpdates` so xcodebuild can register the App ID |
| `No Account for Team "…"` | the value came from the certificate name, not from the Xcode account | Use the `teamID` from `IDEProvisioningTeamByIdentifier` in `com.apple.dt.Xcode.plist` |
| `Unable to find a destination matching … name:JL` | Xcode has not listed the phone yet: locked, asleep, or not trusted | Unlock and trust the phone, then check `xcrun devicectl list devices` and use `-destination 'id=<UDID>'` |
| `… its profile has not been explicitly trusted by the user` | the free-team profile needs one manual trust on the device | Settings → General → VPN & Device Management → Apple Development → Trust |
| `main actor-isolated class method … cannot be called from outside of the actor` in `DictionaryLookup.swift` | Swift 6 language-mode warning | Warning only. The build still succeeds |

## 9. Where things live

```
apps/apple/          XcodeGen spec, app target, platform code
packages/ReadLaterCore/   Block model, extraction, spoken plan, invariant, lookup protocol
packages/ReadLaterPacks/  Pack manifest, sha256 verify, install state machine
packages/ReadLaterStore/  GRDB schema, migrations, FTS5, oplog
packages/ReadLaterUI/     Calm Editorial tokens and shared views
packages/ReadLaterTestKit/ Fixture loading and assertions
contracts/           Versioned JSON Schemas shared with the research repo
fixtures/            20 committed pages and their expected block plans
tools/blockplan/     Dumps a block plan so the research gate can score it
tools/registry/      Pack publish script (`publish.sh`, needs `wrangler` + Node)
docs/                ADRs, provenance and the design system. Extraction flow: research repo spec/extraction-flow.md
design/tokens.json   The only source for colour, type, space, radius, size and motion
tools/tokens/        Rust generator for every platform, plus the stale-file check
```

## 10. Design system

`design/tokens.json` holds the Calm Editorial values. The Rust tool in
`tools/tokens` writes Swift, CSS, Kotlin and XAML from that one file. A view
reads a semantic name, never a literal.

```bash
cargo run --release --manifest-path tools/tokens/Cargo.toml            # write
cargo run --release --manifest-path tools/tokens/Cargo.toml -- --check # verify
```

The layers, the portability boundary and the steps to add a platform are in
[`docs/design-system.md`](docs/design-system.md).

## Rules

1. `extract()` returns `[Block]`, never one string.
2. Every utterance is an exact slice of its block text. The invariant runs at load.
3. Reader-facing copy is owned by the research repo's specs. This repo quotes it.
4. One commit per unit of work, Conventional Commits.
