# ReadLater — Apple app

One multiplatform app target (`ReadLater`) builds for iOS and macOS. XcodeGen reads `project.yml`; run `xcodegen generate` in this directory before building.

Deployment targets are iOS 17.0 and macOS 14.0. Hold-by-scroll uses platform scroll delegates and `HoldRules.autoScrollTolerance` (140 points), not iOS 18 or macOS 15 SwiftUI scroll APIs.

## Prerequisites

- Xcode 27.2 (27B52). CI runs on the `xcode-27` runner.
- XcodeGen 2.46.0. CI installs this version.
- Copy the ignored `Config/Developer.xcconfig.example` to `Config/Developer.xcconfig` once. A physical iPhone also needs an Apple Development team and an Apple Developer account that can register `app.readlater.reader`; set the team in `Config/Developer.xcconfig`:

```bash
cd apps/apple
cp Config/Developer.xcconfig.example Config/Developer.xcconfig
# set DEVELOPMENT_TEAM in Config/Developer.xcconfig for a device build
xcodegen generate
```

`Config/Developer.xcconfig` is gitignored. Only the example is committed.

## Generate

```bash
cd apps/apple
xcodegen generate
```

## macOS

```bash
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'platform=macOS' \
  -derivedDataPath build -configuration Developer \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO build
open -n ./build/Build/Products/Developer/ReadLater.app
```

The app lands at `apps/apple/build/Build/Products/Developer/ReadLater.app`. The Developer configuration signs macOS builds ad-hoc and disables signing for the simulator.

## iOS simulator

Deployment target is iOS 17.0. Install an iOS platform if Xcode lacks one:

```bash
xcodebuild -downloadPlatform iOS
```

Build for the simulator:

```bash
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath build -configuration Developer \
  CODE_SIGNING_ALLOWED=NO build
```

Boot a simulator, install and launch:

```bash
xcrun simctl boot 'iPhone 17'
open -a Simulator
xcrun simctl install booted ./build/Build/Products/Developer-iphonesimulator/ReadLater.app
xcrun simctl launch booted app.readlater.reader
```

## Physical iPhone

The `Developer` configuration is release-optimized and enables the `DEVELOPER` compilation condition. It enables signing for `iphoneos`; a team is required.

After setting `DEVELOPMENT_TEAM` in `Config/Developer.xcconfig` and running `xcodegen generate`:

```bash
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'generic/platform=iOS' \
  -configuration Developer -derivedDataPath build-device \
  -allowProvisioningUpdates build
```

The app lands in `build-device/Build/Products/Developer-iphoneos/ReadLater.app`. Find a connected device and install it:

```bash
xcrun devicectl list devices
xcrun devicectl device install app --device <UDID> \
  build-device/Build/Products/Developer-iphoneos/ReadLater.app
xcrun devicectl device process launch --device <UDID> app.readlater.reader
```

If Xcode reports `No profiles for 'app.readlater.reader' were found`, check the team in `Config/Developer.xcconfig` and run the build with `-allowProvisioningUpdates`. If the bundle identifier is already registered to another team, change `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml` and run `xcodegen generate`.

## Tests

Run package tests from the repository root:

```bash
swift test --package-path packages/ReadLaterCore -Xswiftc -warnings-as-errors
swift test --package-path packages/ReadLaterPacks -Xswiftc -warnings-as-errors
swift test --package-path packages/ReadLaterStore -Xswiftc -warnings-as-errors
swift test --package-path packages/ReadLaterUI -Xswiftc -warnings-as-errors
```

Run the app's E2E journeys with the `ReadLater` scheme. On the iOS simulator:

```bash
xcodebuild test -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  CODE_SIGNING_ALLOWED=NO
```

On macOS, use `-destination 'platform=macOS'` with `CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO`. A journey launches the built app, taps real views and uses the scripted voice; it checks wiring, not voice timing.

`LifecycleTests.test_backgroundPausesAndReturns` is iOS-only and skips on macOS. CI runs core E2E tests on pull requests and the full E2E suite with simulator video on the nightly run.

### Debug launch surface

The debug launch parser compiles only when `DEVELOPER` is set, in the app target. No flag gives production behavior. An unknown key or bad value is ignored with a warning. Release builds must not contain the `--debug.` marker; the release-guard job checks that.

`--debug.preset=e2e` resets the store and defaults, selects the scripted voice, turns animations off, pins light appearance and English locale. The available flags are:

| Flag | Values |
|---|---|
| `--debug.reset` | `store`, `defaults`, `all` |
| `--debug.voice` | `system`, `scripted` |
| `--debug.voice-pace` | milliseconds per word, 20 to 60000, default 80 |
| `--debug.animations` | `on`, `off` |
| `--debug.appearance` | `system`, `light`, `dark` |
| `--debug.locale` | locale identifier, for example `zh_HK` |
| `--debug.snapshot` | output directory for the snapshot harness |
| `--debug.telemetryDir` | telemetry output directory override |
| `--debug.storeDir` | store directory override |
| `--debug.article` | `reader-presentation-fixture`, `title-repeat-fixture` |
| `--debug.entryFixture` | `long-article-fixture`: serves deterministic HTML through the entry path |
| `--debug.seedTextB64` | base64 seed text |
| `--debug.seedPasteboard` | seed pasteboard text |
| `--debug.autoplay` | delay in milliseconds, 0 to 600000 |
| `--debug.frames` | iOS only: starts the frame counter |
| `--debug.marker` | click-marker count (compiles in Developer and is inert in Production Release) |

Reset deletes only `store.sqlite`, `store.sqlite-wal` and `store.sqlite-shm`, not the store directory or sibling files.

## Snapshot harness

Build the Developer app and launch it with `open -n`:

```bash
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'platform=macOS' \
  -derivedDataPath build -configuration Developer build
open -n ./build/Build/Products/Developer/ReadLater.app --args \
  --debug.preset=e2e --debug.snapshot=/tmp/rlsnap
```

The harness pins appearance from `--debug.appearance=light|dark` (light when unset), pins `en` and disables animations. It drives the real reader session, writes PNGs into the target directory, then writes `snapshot-complete.json` after the final case or `snapshot-failed.json` when a capture or readiness check fails. Running the binary directly without the snapshot flag produces no captures. The harness captures pixels; it does not compare or record references.

Committed visual baselines live under `VisualTests/__Snapshots__/<mode>/<case>.png`. The modes are `macos-430x760-light`, `macos-430x760-dark`, `iphone17-light` and `iphone17-dark`. Behaviour checkpoint baselines live under `E2ETests/__Snapshots__/<venue>/<checkpoint>.png` with venue `macos` or `ios`.

### Visual tests

The `ReadLaterVisualTests` UI-test bundle uses the `ReadLater-Visual` scheme. Verify is the default and never writes references. Comparison uses `VisualTolerance` (`0.99` precision and perceptual precision: at least 99% of pixels within Delta-E 1), not identical pixels.

```bash
xcodebuild test -project ReadLater.xcodeproj -scheme ReadLater-Visual \
  -configuration Developer -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO
```

For the iOS simulator, use `-destination 'platform=iOS Simulator,name=iPhone 17'` with `CODE_SIGNING_ALLOWED=NO`. Pull requests run both macOS modes; the nightly run and dispatch run the two iPhone 17 simulator modes. Failed comparisons attach actual, reference and diff images.

Record baselines only with `TEST_RUNNER_READ_LATER_UPDATE_SNAPSHOTS=1` (or bare `READ_LATER_UPDATE_SNAPSHOTS=1`). Filter updates with `TEST_RUNNER_READ_LATER_VISUAL_CASE=<case>` and/or `TEST_RUNNER_READ_LATER_VISUAL_MODE=<mode>`. Investigate a visual diff before recording it.

## Diagnostics export

In `Developer` builds, the Settings screen shows a `Diagnostics` row and panel. The panel reports the telemetry source path, file count, pending event count, latest event names and the pull command. One action stages a temporary folder containing the telemetry JSONL files and a `summary.json` with schema `rl-diagnostics-2`: build SHA, bundle id, app version, build number, OS, device model, pace, dictionary version, export timestamp, session id, telemetry source and file names. iOS opens a share sheet; macOS opens a save panel.

`DiagnosticsExport.buildSHA()` reads `GitSHA.txt` from the app bundle first. `project.yml`'s post-build script writes the short Git SHA there and adds a fallback `GitSHA` Info.plist key.

Pull telemetry directly from a device:

```bash
xcrun devicectl device copy from --device <UDID> \
  --domain-type appDataContainer --domain-identifier app.readlater.reader \
  --source "Library/Application Support/Telemetry" \
  --destination ./telemetry-from-device
```

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `The project 'ReadLater.xcodeproj' does not exist` | XcodeGen has not run, or the file list changed | Run `xcodegen generate` in `apps/apple` |
| `No profiles for 'app.readlater.reader' were found` | The Developer team is unset or cannot sign the bundle id | Set `DEVELOPMENT_TEAM` in `Config/Developer.xcconfig` and rebuild with `-allowProvisioningUpdates` |
| iOS platform download or simulator destination fails | The iOS platform is missing | Run `xcodebuild -downloadPlatform iOS` |
| Snapshot launch writes no PNGs | The app was launched without `--debug.snapshot`, or without `open -n` | Use the Developer build and `open -n ... --args --debug.preset=e2e --debug.snapshot=<dir>` |
