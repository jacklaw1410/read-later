# ReadLater — Apple app

Multiplatform app target. One target builds for iOS and macOS.
`project.yml` is the source. The `.xcodeproj` is generated, never committed.

See the root [README](../../README.md) for tests, the snapshot harness,
troubleshooting and the repo map.

## Prerequisites

| Tool | Version on this machine | Check with |
|---|---|---|
| Xcode | 27.2 (27B52) | `xcodebuild -version` |
| XcodeGen | 2.46.0 | `xcodegen --version` |
| Swift | 6.4.2 (Apple) | `swift --version` |

CI pins the same toolchain: every macOS job runs on the `xcode-27` runner
image, selects `/Applications/Xcode_27.2.app`, asserts `Xcode 27.2` /
`Build version 27B52`, installs XcodeGen 2.46.0 and asserts
`Version: 2.46.0` before it builds.

Deployment targets: iOS 17.0, macOS 14.0. Hold-by-scroll uses `onScrollGeometryChange` and `onScrollPhaseChange`, which need iOS 18 or macOS 15; on older systems the follow dot still enters Hold.
Supported destinations: `iOS`, `macOS` (one target, `supportedDestinations`).

## Generate

Work in this directory (`apps/apple`).

```bash
cd apps/apple
xcodegen generate
```

Run this before any `xcodebuild` call, and after any change to
`project.yml` or to the file list.

Every Xcode build uses the `Developer` configuration. Copy
`Config/Developer.xcconfig.example` to `Config/Developer.xcconfig` once before
generating. The placeholder team id is fine for simulator and macOS builds;
set your team id for device builds. Note the resource rule: `resources:`
is not a target key in XcodeGen, so `Resources` is a source entry with
`buildPhase: resources`.

`project.yml` sets `CODE_SIGNING_ALLOWED: NO`. That default suits simulator
and macOS-local builds. Device builds need signing; see below.

## macOS

```bash
cd apps/apple
xcodegen generate
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'platform=macOS' \
  -derivedDataPath build -configuration Developer \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO build
open -n ./build/Build/Products/Developer/ReadLater.app
```

Success looks like `** BUILD SUCCEEDED **` and this file:

```
apps/apple/build/Build/Products/Developer/ReadLater.app
```

## iOS simulator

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

Keep `CODE_SIGNING_ALLOWED=NO` here. The signing flags differ from macOS:
the macOS build signs ad-hoc (`CODE_SIGN_IDENTITY="-"` with signing on),
the simulator build disables signing outright.

If the runtime is missing, install it first (about 7 GB):

```bash
xcodebuild -downloadPlatform iOS
```

## Physical iPhone

**Run on 2026-11-12:** build succeeded, install succeeded, first launch was
denied until the profile was trusted on the phone.

You need an Apple Developer team. A free personal team works, but its
provisioning profile expires after 7 days.

### Values

| Build setting | Value on this machine |
|---|---|
| `CODE_SIGN_STYLE` | `Automatic` |
| `DEVELOPMENT_TEAM` | `Z9LTZAW4H3` |
| `PRODUCT_BUNDLE_IDENTIFIER` | `app.readlater.reader` |

Read the team id from the Xcode account, not from the certificate:

```bash
plutil -p ~/Library/Preferences/com.apple.dt.Xcode.plist \
  | grep -A4 IDEProvisioningTeamByIdentifier
# "teamID" => "Z9LTZAW4H3"
# "teamName" => "Hon Man Law (Personal Team)"
```

The `(XXXXXXXXXX)` inside a certificate name is **not** the team id. On this
machine the certificate says `(ANQ2AUKWYY)` while the team is `Z9LTZAW4H3`.
Passing the certificate value fails with `No Account for Team "ANQ2AUKWYY"`.

The bundle id must be unique across all Apple accounts. `com.readlater.app` was
already registered to another team, so Xcode answered `The app identifier …
cannot be registered to your development team because it is not available`.

### Build

`-allowProvisioningUpdates` is required. Without it xcodebuild refuses to create
the App ID and the profile:

```
error: No profiles for 'app.readlater.reader' were found … Automatic signing is
disabled and unable to generate a profile.
```

The `Developer` configuration signs the device slice. Copy the team id once,
into the git-ignored `Config/Developer.xcconfig`:

```bash
cp Config/Developer.xcconfig.example Config/Developer.xcconfig
# then set DEVELOPMENT_TEAM = Z9LTZAW4H3
```

```bash
cd apps/apple
xcodegen generate
xcodebuild -project ReadLater.xcodeproj -scheme ReadLater \
  -destination 'generic/platform=iOS' \
  -configuration Developer -derivedDataPath build-device \
  -allowProvisioningUpdates build
```

`generic/platform=iOS` builds the app whether or not the phone is awake. Use
`-destination 'id=00008140-0001352A14BB001C'` only when the phone is unlocked
and listed by `xcrun devicectl list devices`. An asleep phone fails the build
with `Unable to find a destination matching the provided destination
specifier`.

The app lands at:

```
apps/apple/build-device/Build/Products/Developer-iphoneos/ReadLater.app
```

### Install and launch

```bash
APP=build-device/Build/Products/Developer-iphoneos/ReadLater.app
xcrun devicectl device install app --device 00008140-0001352A14BB001C "$APP"
xcrun devicectl device process launch --device 00008140-0001352A14BB001C app.readlater.reader
```

The first launch fails with `… its profile has not been explicitly trusted by
the user`. Trust it on the phone:

**Settings → General → VPN & Device Management → Apple Development: <your email>
→ Trust.** Then launch again.

Do not commit the team id. Keep `CODE_SIGNING_ALLOWED: NO` committed, and
override signing on the command line. The signing pane in Xcode writes to the
generated `.xcodeproj`, which is gitignored, so a team set there is lost at the
next `xcodegen generate`.

## Snapshot harness

Build the Developer app, then launch it:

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

PNGs land in `/tmp/rlsnap`. This is the canonical Developer invocation from
root README §7. Running the binary directly produces no captures. Use `open -n`.
The snapshot harness captures pixels; it does not compare or record references.

Committed visual baselines live under
`VisualTests/__Snapshots__/<mode>/<case>.png`. The real modes are
`macos-430x760-light`, `macos-430x760-dark`, `iphone17-light`, and
`iphone17-dark`. Behaviour checkpoint baselines live under
`E2ETests/__Snapshots__/<venue>/<checkpoint>.png`, where `<venue>` is `macos`
or `ios`.

Compare and record with the `ReadLater-Visual` scheme (full commands and
verify/record flags are in root README §7):

```bash
cd apps/apple
xcodegen generate
xcodebuild test -project ReadLater.xcodeproj -scheme ReadLater-Visual \
  -configuration Developer -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO
```

Verification is the default and compares within the shared `VisualTolerance`
constant (`0.99`, at least 99% of pixels within Delta-E 1), not identical
pixels. Record only with `TEST_RUNNER_READ_LATER_UPDATE_SNAPSHOTS=1`; optionally
filter with `TEST_RUNNER_READ_LATER_VISUAL_CASE` and/or
`TEST_RUNNER_READ_LATER_VISUAL_MODE`. Before recording: investigate the root
cause first, confirm the change is intentional, review the diff, then record. A
runner image, Xcode, or XcodeGen change is a reviewable baseline re-record event.

On the iPhone simulator the harness instead
captures the app window at the native screen bounds and scale;
`SnapshotiOSCaptureTests` runs that path in `e2e-full`, and the `visual-ios`
job runs the `iphone17-light` and `iphone17-dark` visual modes on the nightly
run. Both visual jobs report the runner image version, runner OS and Xcode build
in the job summary. Known limitation:
word-boundary callbacks do not arrive in a `--debug.snapshot`
launch, so the harness advances the wash itself at 429 ms a word (Developer
only). See the root README §7.

## Diagnostics export

Settings has a row named **Diagnostics**. One action stages a folder with the
telemetry files (`telemetry.jsonl` plus rotations) and a `summary.json`
carrying the build SHA, bundle id, app version, OS, device model, current pace,
and the installed dictionary version. iOS opens a share sheet; macOS opens a
save panel. The screen also says where the files came from:
`Application Support/Telemetry/` inside the app container.

Without the UI, pull the same folder off the device (`<UDID>` from
`xcrun devicectl list devices`):

```bash
xcrun devicectl device copy from --device <UDID> \
  --domain-type appDataContainer --domain-identifier app.readlater.reader \
  --source "Library/Application Support/Telemetry" --destination ./telemetry-from-device
```

The event names in the telemetry log map one-to-one onto the device plan's
entry checkpoints (`entry.tap` … `speech.first_word`, plus `launch.*`), so one
file answers D2a–D2d when no Instruments trace exists.
