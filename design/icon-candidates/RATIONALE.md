# App icon — three finalists

Status: chosen. `page-wave/03-overflow` ships as the app icon, wired into
`apps/apple/Resources/Assets.xcassets/AppIcon.appiconset`. `page-wave/02-morph`
stays the listening mark; `page-bookmark/06-edge-b` is the runner-up.

Sources are 1024 × 1024 SVGs, rendered with Chrome to opaque PNGs. Palette
tokens: `sand.050`, `sand.100`, `ink.900`, `blue.300`, `blue.700`, `amber.500`.
Artwork stays inside the 824 pt safe area and was checked at 60 px.

| File | Idea | Strong | Watch |
|---|---|---|---|
| `page-wave/02-morph` | A text line becomes the wave. | Read and listen in one object; the page still shows prose. | The flat start must stay straight or the line reads as a stray rule. |
| `page-wave/03-overflow` | The wave leaves the page. | Boldest silhouette; the wave is impossible to miss. | The outside wave can read as decoration rather than sound. |
| `page-bookmark/06-edge-b` | A band wraps the pages, 56 px in. | Names the product; the ribbon and amber band read at any size. | No audio cue. |

`06-edge-b` insets the amber band 8 px inside the blue strip, so every amber edge
meets blue at 4.02:1 and never meets the page at 2.10:1. The field stays `sand.100`;
the page carries a 10 px `blue.700` edge, which is 8.14:1 against the field and
8.44:1 against the page. That keeps the warm ground and gives the notebook a firm
boundary without turning the background gray.

## Choosing

`06-edge-b` is the safest app icon: it says “read later” without text and holds
its shape at 60 px. `02-morph` is the most specific to the product, because the
line changes from text to voice inside one object. `03-overflow` is the loudest,
and the only one that makes the listening feature the first read.

Chosen: `03-overflow`, so audio leads the identity. It is the one icon that reads
as both a page and a sound at 60 px. `02-morph` remains the listening empty-state
mark, where its quieter line belongs. `06-edge-b` stays in the set as the runner-up
if the product moves back toward reading-first.

## Viewing

Open `index.html`, or inspect `contact-sheet.png`. Each SVG re-renders at any
size without loss.

## Shipping renders

`apps/apple/Resources/Assets.xcassets/AppIcon.appiconset` holds the same artwork
twice over: one 1024 px slot for iOS, which actool scales, and the ten classic
`16`–`512` macOS slots. macOS has no single-size slot; actool calls a lone
1024 entry an unassigned child and emits no `.icns`.

macOS files are rendered from `page-wave/03-overflow.svg` at 16, 32, 64, 128, 256,
512 and 1024 px, so every slot is a vector render rather than a resize. One size:

```bash
s=32; sed "s/width=\"1024\" height=\"1024\"/width=\"$s\" height=\"$s\"/" \
  design/icon-candidates/page-wave/03-overflow.svg > /tmp/AppIcon.svg
google-chrome --headless --hide-scrollbars --force-device-scale-factor=1 \
  --window-size=$s,$s --screenshot=icon-$s.png file:///tmp/AppIcon.svg
```
