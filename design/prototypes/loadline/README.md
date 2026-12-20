# Entry loadline redesign prototype

Prototype for the Entry loading state. It replaces the 3 pt fake-determinate
bar with stage-based feedback that stays honest during a long page open.

**Implementation note:** the team converged on **Progressive Dock**. The app
implementation is `packages/ReadLaterUI/Sources/ReadLaterUI/Views/EntryLoadline.swift`,
with pure timing/copy in `EntryFlow.swift` (`EntryLoadlineTiming`). The other
three variants remain here as reference.

Open `index.html` directly in a browser (or serve the repository root). It reads
`design/generated/tokens.css`, so colours, type ramp, spacing, radii and motion
tokens come from `design/tokens.json`. No build step. Use the timeline slider
or **Play timeline** to inspect 0.3 s, 2 s, 5 s and Ready. **Reduce Motion**
toggles the static fallback. `?t=5.6`, `?reduce=1` and `?solo=rail|dock|headline|receipt`
set the initial state for screenshots.

Static captures are in `previews/` (`overview-5s.png`, `overview-early.png`,
`overview-ready.png`, and one solo capture per variant at 5.6 s).

## Variants

| Variant | File selector | Motion | Height behaviour | Core idea |
| --- | --- | --- | --- | --- |
| **Quiet Rail** | `data-variant="rail"` | M2: soft scan only inside the active segment | Stable: 44 pt foot row reserved from first paint | Smallest evolution of today’s strip. Three equal segments show stage, not a percentage. Good default when screen calm matters most. |
| **Progressive Dock** | `data-variant="dock"` | M1: active label breathes; completion changes checks | Compact one-line row before 2 s; expands to a vertical checklist at 2 s; Cancel row at 5 s | Fast opens stay tiny; long opens earn more explanation. Best large-Dynamic-Type fallback. |
| **Headline Card** | `data-variant="headline"` | M3: 180 ms stage-text crossfade only; no travelling highlight | Fixed card, grows only when the 2 s note or Cancel appears | Calm Editorial status card: mono overline, serif headline, supporting sentence, compact rail. Quietest and lowest risk for Reduce Motion. |
| **Preparation Receipt** | `data-variant="receipt"` | M3: active marker breathes slowly; no moving bar | Fixed rows; 2 s note; Cancel joins the foot at 5 s | 4 pt `Theme.brand` leading edge, named checklist rows, active detail, elapsed time. Strongest trust signal for multi-second waits. |

Recommended direction: **Progressive Dock** if the team wants the clearest long-wait
answer without a large card, or **Headline Card** if the editorial surface should
stay the quietest. **Quiet Rail** is the safe minimal replacement and **Preparation
Receipt** is the fallback for heavy/large pages where trust matters more than
compactness.

All four implement the same long-wait rules:

- 0–300 ms: nothing below the disabled `Opening…` button.
- 300 ms: stage panel appears. Stages are `Fetching the page`, `Cleaning the
  article` (detail: extracting the article and building the spoken plan), and
  `Ready to read`.
- 2 s: elapsed time in tabular mono, plus `Large pages can take a few seconds.`
- 5 s: `Still working on this page.` and a 44 pt **Cancel** target. Cancel in
  the prototype returns to the editable field.
- Ready: all checks resolve and the reader opens immediately; there is no fake
  100% hold. Failure should replace the loader with the existing refusal notice.

## Token mapping for SwiftUI

The prototype uses the generated CSS variables directly. SwiftUI reads the
matching semantic names from `Theme` (`Generated/ThemeTokens.swift`).

| Prototype CSS token | SwiftUI token | Use in loadline |
| --- | --- | --- |
| `--page-paper` | `Theme.paper` | Entry background |
| `--page-surface` | `Theme.surface` | Card surfaces |
| `--ghost-fill` | `Theme.ghostFill` | Secondary/Cancel buttons on cards |
| `--text-body` | `Theme.ink` | Active/completed titles, status body |
| `--text-meta` | `Theme.inkSecondary` | Supporting detail, future rows, timers |
| `--line-hair` | `Theme.line` | Rail track, markers, card borders |
| `--brand-link` | `Theme.brand` | Completed fill, active stage, 4 pt card edge |
| `--type-eyebrow-size/tracking` | `Theme.eyebrow()` / `Theme.eyebrowTracking` | Card overline, `OPENING PAGE` |
| `--type-heading-size` | `Theme.heading()` | Headline Card serif title |
| `--type-note-size` | `Theme.footnote()` | Checklist row labels |
| `--type-caption-size` | `Theme.caption()` | Status lines, detail, Cancel labels |
| `--type-mono-size` | `Theme.mono()` | Elapsed timer |
| `--type-chip-size/tracking` | `Theme.chip()` / `Theme.chipTracking` | Quiet Rail labels (`FETCH`, `CLEAN`, `READY`) |
| `--radius-pill` | `Theme.pillRadius` | Rail segments and pills |
| `--radius-button` / `--radius-card` | `Theme.buttonRadius` / `Theme.cardRadius` | Buttons and cards |
| `--size-min-target` | `Theme.minTarget` | Cancel and play targets |
| `--control-gap` / `--stack-gap` / `--paragraph-gap` | `Theme.controlGap` / `Theme.stackGap` / `Theme.paragraphGap` | Row and card rhythm |

Font faces in the prototype map to SwiftUI system designs: the serif headline
is `.system(..., design: .serif)`, the mono labels/timer use `.monospaced` (with
`.monospacedDigit()` on the elapsed clock), and body/caption text uses the
default system design.

Candidate values for the remaining variants (the Progressive Dock geometry and
motion are now promoted as `size.stageMarker`, `size.stageMarkerBox` and
`motion.entryBreathe`; `motion.entryProgress` is reused for the reveal fade).
Any new value goes into `design/tokens.json`, then generates with
`cargo run --release --manifest-path tools/tokens/Cargo.toml` and checks with
`-- --check`:

| Candidate token | Value | Prototype property |
| --- | --- | --- |
| `size.loadlineRail` | 6 pt | `--proto-rail-height` (Quiet Rail) |
| `size.loadlineRailThin` | 4 pt | `--proto-hc-rail-height` (Headline Card) |
| `size.loadlineEdge` | 4 pt | `--proto-card-edge` (Receipt brand edge) |
| `size.stageMarker` | 8 pt dot in a 16 pt box (`size.stageMarkerBox`) | `--proto-marker`, `--proto-marker-box` (promoted) |
| `motion.entryScan` | 1.8 s ease-in-out, repeat autoreverse | `--proto-scan-duration` (M2) |
| `motion.entryBreathe` | 1.8 s ease-in-out, repeat autoreverse | `--proto-breathe-duration` (M1/M3, promoted) |

Text swaps reuse the existing `motion.screen` (180 ms ease-in-out). The scan and
breathe animations use only `transform`/`offset` and `opacity`. Do not add a new
token for the 300 ms delay or the 2 s/5 s thresholds; those are view timing
constants, not visual tokens.

## Mapping to SwiftUI before implementation

- `EntryView.loadline` (`packages/ReadLaterUI/Sources/ReadLaterUI/Views/EntryView.swift`)
  is the replacement point; `EntryStage`, `EntryState`, labels and copy live in
  `packages/ReadLaterUI/Sources/ReadLaterUI/EntryFlow.swift`. Replace the
  `GeometryReader`/capsule/shimmer block and `stepTick` dots with a shared
  `EntryLoadline` view taking `stage`, `elapsed`, `showsLongWait`, `onCancel`
  and `@Environment(\.accessibilityReduceMotion)`.
- **Timing:** record a load start instant when `setLoading(.fetching)` (or text
  `.stripping`) begins. Drive the 0.3 s/2 s/5 s thresholds and elapsed clock from
  a single view task or `TimelineView(.periodic(..., by: 0.5))` while loading.
  Keep the timer out of the accessibility tree; do not re-announce it.
- **Elapsed formatting:** use `Theme.mono()` or `.monospacedDigit()`, show one
  decimal like the prototype (or whole seconds if product prefers), and hide
  the clock before 2 s and again at Ready.
- **Cancel:** `EntryView.open()` currently starts an unstructured `Task { await
  load(request) }`; store that task in `@State` so Cancel can call `.cancel()`.
  `load` already checks `Task.isCancelled` after awaits. `Ingest.offCaller`
  uses `Task.detached`, so cancellation will not stop extraction mid-flight;
  cancel must discard the result, leave input intact, restore the editable
  field with focus, and never call `onOpen`. Verify whether `Ingest` needs an
  explicit cancellation check/callback for long CPU work.
- **Copy:** `EntryStage.step` currently returns `Fetching page…`, `Removing nav
  · ads…`, `Body ready` and fixed progress `0.3 / 0.65 / 1.0`. The prototypes
  use `Fetching the page`, `Cleaning the article` with detail “Extracting the
  article and building the spoken plan.”, and `Ready to read`. If `Ingest`
  later reports plan-building separately, split `Cleaning` into extract and
  plan rows; otherwise one honest `Cleaning` stage is the accurate mapping.
- **Accessibility:** keep `AccessibilityID.entryLoadline`; make the container a
  group with an active-stage label; hide rail segments, markers and sweep from
  VoiceOver; give the status text a polite live/update announcement on stage
  change and at the 5 s message; keep Cancel at least `Theme.minTarget` with a
  clear label. Quiet Rail labels are decorative in the prototype but should be
  part of the grouped stage label in SwiftUI.
- **Ready/failure:** at `.ready`, resolve checks and open Reader immediately; on
  refusal replace the whole loadline with the existing `Theme.holdInk` notice so
  no frozen progress remains.
- **Tests:** `packages/ReadLaterUI/Tests/ReadLaterUITests/EntryTests.swift`
  currently asserts progress `[0.3, 0.65, 1.0]` and the loadline show/hide rules.
  Keep the show/hide contract and add tests for stage copy, 2 s/5 s thresholds,
  Cancel hiding on Ready/failure, and no timer announcements. Update E2E checks
  that reference Fetch/Clean/Ready identifiers only if identifiers change.

## Needs verification on the Mac

Xcode and SwiftUI are not available in this Linux session, so these checks remain:

1. Add candidate tokens to `design/tokens.json` (if the chosen variant needs
   them), generate with `readlater-tokens`, and run `-- --check`.
2. Build and run the package/app tests; update `EntryTests` progress assertions
   and any snapshot/E2E expectations for the new stage labels or layout.
3. Confirm animation stays alive in a **Release** build on a real slow/large
   fixture with extraction on a background thread. A main-actor stall must not
   freeze the scan, breathe or text crossfade. Check both iOS and macOS; the
   prototype cannot prove SwiftUI scheduling.
4. Verify cancel against an in-flight `fetch` and an in-flight detached
   `Ingest.document`; confirm the sheet never opens after cancel, the field keeps
   its URL, and focus returns to the field.
5. Check layout at 430 × 760 snapshot size, iPhone SE width, macOS window, and
   Dynamic Type AX sizes. The Progressive Dock and Receipt checklist are the
   intended large-type fallbacks; ensure Quiet Rail labels do not clip.
6. Verify VoiceOver announcements, Reduce Motion (static active segment, no
   breathe/scan/crossfade motion), dark mode contrast from the generated dark
   tokens, and keyboard/focus behaviour on macOS.
7. Check Dynamic Type/font metrics for the prototype’s candidate point sizes
   (marker 8 pt, rails 6/4 pt, card edge 4 pt) before freezing them as tokens.
