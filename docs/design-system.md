# Design system — Calm Editorial

The design language has one source of truth and six generated outputs. A value
changes in one place. Every platform reads the result.

## 1 · Artifacts

| Path | Role |
|---|---|
| `design/tokens.json` | The only source. Primitive values, semantic roles, platform symbol bindings. |
| `tools/tokens/` | Rust tool. Reads the JSON. Writes every platform file. Fails on a bad reference. |
| `tools/tokens/Cargo.lock` | Committed, so a build uses the exact same crates. |
| `packages/ReadLaterUI/Sources/ReadLaterUI/Generated/ThemeTokens.swift` | Swift tokens. SwiftUI reads these. |
| `packages/ReadLaterUI/Sources/ReadLaterUI/Views/Theme.swift` | Resolver plus UIKit and AppKit adapters. Hand-written, on purpose. |
| `design/generated/tokens.css` | CSS variables. For prototypes, docs and a future web surface. |
| `design/generated/Tokens.kt` | Jetpack Compose colours, dp sizes, sp type sizes, motion durations and `CubicBezierEasing`. |
| `design/generated/Tokens.xaml` | WinUI 3 theme dictionaries, doubles for size, motion in milliseconds, spline points as doubles. |
| `design/specimen/specimen.html` | Generated specimen page. Layers 1–2, no literals; reads `../generated/tokens.css`. |
| `design/specimen/index.html` | Generated entry point. Links the specimen, the CSS, the docs and the pinned research pages. |

`readlater-tokens --check` exits non-zero when a file is out of date. The build
and CI do not run it; run it by hand before a commit.

```bash
cargo run --release --manifest-path tools/tokens/Cargo.toml            # write
cargo run --release --manifest-path tools/tokens/Cargo.toml -- --check # verify
```

The tool finds the repo root by walking up to the directory that holds
`design/tokens.json`. It writes nothing in `--check` mode, so it is safe to run
against a clean tree.

Tooling is Rust. A shell script that grows past a few lines becomes a Rust
binary, because a binary has types, a test surface and no shell-quoting bug.

## 2 · Layers

Three layers. A view may read layer 2 or layer 3. A view never reads a literal.

| Layer | Content | Example | Changes when |
|---|---|---|---|
| 1 Primitive | Raw values, no meaning | `amber.200 = #FDE68A` | Rarely. New value needed. |
| 2 Semantic | Role, one value per mode | `wash.fill = amber.200 / amber.700` | A design decision changes. |
| 3 Component | Role bound to a surface | `PlayerBar` wash on the spoken word | A surface changes. |

Layer 1 and 2 live in the JSON, so every platform gets them. Layer 3 lives in
each platform's own code, because component geometry differs by platform.

Names follow `group.role` in the JSON: `page.paper`, `text.meta`, `wash.fill`.
A dot becomes a camel-case suffix in Swift and Kotlin (`page.paper` →
`paper`), a kebab-case suffix in CSS (`--page-paper`), and Pascal case in XAML
(`PagePaper`). The Swift name is an explicit binding in the JSON, because the
app shipped names before the JSON existed and a rename would touch every view.

## 3 · What is portable

| Portable (in the JSON) | Platform-owned |
|---|---|
| Semantic colours, both modes | Colour object type (`Color`, `UIColor`, `Color`, `Color`) |
| Type role: size, weight family, line box, tracking in em, case rule | Font family. System faces differ. |
| Space scale, radius scale, target size, reading measure | Text scaling: Dynamic Type, `sp`, text scale |
| Motion duration and curve points | Runtime API: a platform builds the spline its own way |
| — | Focus, hover, key, safe-area and IME insets |
| — | Component geometry: padding inside a chip, bar layout |

A platform that wants a value reads the semantic role. It never copies a hex or
a point. `ReaderMetrics` shows the pattern on Swift: type and target sizes come
from `Theme`, reader-specific geometry stays local.

### Role fields that are not numbers

| Field | Where | Meaning |
|---|---|---|
| `tracking` | type role | Letter spacing in em, so it scales with the size. Swift converts to points once. |
| `case` | type role | `uppercase` only. A display rule, not a copy transform. |
| `status` | any role | `provisional` marks a mock. The specimen shows the flag and every CLI run prints the role. |

`radius.sheet` carries `status: provisional` today. The value is legal to ship,
and it is not legal to forget.

## 4 · Workflow

Change a value:

1. Edit `design/tokens.json`.
2. Run `cargo run --release --manifest-path tools/tokens/Cargo.toml`.
3. Run the same command with `-- --check`. It must pass.
4. Build and capture with the snapshot harness, then compare with the visual
   suite. Record only when the change is intentional.

Capture with `apps/apple/Sources/App/SnapshotHarness.swift`. Build the Developer
app and open the bundle; the canonical command is in root README §7:

```bash
open -n ReadLater.app --args --debug.preset=e2e --debug.snapshot=<dir>
```

Compare with the `ReadLater-Visual` scheme (full commands and record flags are
in root README §7 and `apps/apple/README.md`):

```bash
cd apps/apple
xcodegen generate
xcodebuild test -project ReadLater.xcodeproj -scheme ReadLater-Visual \
  -configuration Developer -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO
```

The real modes are `macos-430x760-light`, `macos-430x760-dark`,
`iphone17-light`, and `iphone17-dark`. Visual baselines live under
`apps/apple/VisualTests/__Snapshots__/<mode>/<case>.png`; behaviour checkpoint
baselines live under
`apps/apple/E2ETests/__Snapshots__/<venue>/<checkpoint>.png`.

Verify is the default and uses the shared `VisualTolerance` constant (`0.99`:
at least 99% of pixels within Delta-E 1), so the suite enforces tolerance, not
identical pixels. Record only with
`TEST_RUNNER_READ_LATER_UPDATE_SNAPSHOTS=1` (optionally filtered by case or
mode). On macOS the harness pins the window to 430 × 760; on the iPhone
simulator it captures the window at the native screen bounds and scale. It uses
the launch appearance (`--debug.appearance=light|dark`, light when unset) and
pins the `en` locale and disabled animations. Add `--debug.appearance=dark` to
capture the dark appearance.

Before recording a baseline: investigate the root cause first, confirm the
visual change is intentional, review the diff, then record. A runner image,
Xcode, or XcodeGen change is a reviewable baseline re-record event.

Add a semantic role:

1. Add the primitive if it is new.
2. Add the role under `semantic`, with light and dark values and a description.
3. Add the Swift name under `platform.swift.names`.
4. Regenerate. The generator fails if a name is missing or used twice.

Add a platform:

1. Add one emitter module in `tools/tokens/src/emit/` that reads `semantic` only.
2. Add its output to `emit::emit_all`.
3. Add a check in the same emitter if the format needs one, as XAML does.
4. Do not add platform values to the JSON. The JSON holds no geometry that
   belongs to one platform.

## 5 · Platform status

| Platform | State | Notes |
|---|---|---|
| iOS, macOS | In use | `ThemeTokens.swift` (including `ThemeMotion`) plus `Views/Theme.swift`. 29 colours, 13 type roles, 7 spaces, 6 radii, 7 sizes, 5 motions. |
| CSS | Generated, not imported by a live surface | Prototypes in the research repo predate it. Use it for the next prototype. |
| Android | Generated, not compiled | Needs a Compose project to compile against. The wash chip must come from glyph bounds, not a fixed rect. Sizes are `dp`; text is `sp`. |
| Windows | Generated, not compiled | WinUI 3 theme dictionaries. `44` is 44 epx at 100 % scaling. Scale it with the system text scale. |

A generated file that no project compiles is a seed, not proof. Treat the
Kotlin and XAML output as correct-by-construction until a project builds it.

## 6 · Rules for agents

- Never edit a file under `Generated/` or `design/generated/`. Edit the JSON.
- Write a tool in Rust. Do not add a Python script or a shell script.
- Never write a hex, a point size or a radius in a view. Add a role.
- Keep one Swift symbol per semantic role. The generator rejects a duplicate.
- A token change is a design change. Show the owner the snapshot that proves it.
- `Views/Theme.swift` may hold the resolver and platform adapters. It may not hold a
  new value. Both adapters read generated hex pairs.

## 7 · Icon button

An icon button names one action with a glyph. Its accessibility label is
required at construction, because the glyph carries no text.

| Part | Token | Value |
|---|---|---|
| Box | `size.minTarget` | 44 × 44. The whole box takes taps. |
| Shape | `radius.button` | Same radius as a text button, so the two share a row and a height. Play alone is a circle (`radius.pill`). |
| Glyph | `typography.icon` | Sans, 20, medium. An SF Symbol on Apple. Scales with the font on the web. |
| Gap between controls | `space.controlGap` | 8 |
| Quiet ink | `text.body` | No surface. The ink of a text button's label. |
| Filled | `action.fill`, `action.ink` | The primary button pair. |
| Pressed | none | Quiet at 0.7 opacity, filled at 0.82. Matches `ButtonStyles.swift`. |
| Paused wash | `rule.ring` | Ring around the paused word wash. |

Rules:

- Three looks: quiet, filled, and circle. Circle is the one exception, for the
  play control. A ghost-surface look waits for a screen that needs one.
- Glyphs are drawn at the token size, so a 20 pt glyph sits in a 44 pt box
  (45 %). A smaller glyph reads as a dot in the box.
- One glyph family. Use a filled glyph only to show a state, such as
  `bookmark.fill` for saved. A text character is not a glyph.
- At a bar edge, the box sits `screenGutter − (minTarget − icon) / 2` into the
  gutter, so the glyph lands on the gutter line. At the current values that is
  8 pt.
