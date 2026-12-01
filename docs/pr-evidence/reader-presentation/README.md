# Reader presentation — PR screenshots

Simulator screenshots from 2026-12-01, code at `2684040`; capture fixes in `3f3156d`, iPhone 16 (iOS 27.2), produced by `ReaderPresentationJourneyTests`. The figure and pixel captures were regenerated with their own frames before merge. They show the changed treatments requested in review:

| File | Treatment |
|---|---|
| `ios-reader-presentation-table.png` | V4 table: grid scrolls inside the reader, caption below the grid. |
| `ios-reader-presentation-figure.png` | V4 figure: loaded chart, zoom badge, caption below. |
| `ios-reader-presentation-enlarge.png` | V4 enlarge: fixed-height dialog, layout-width image, zoom and Close controls. |
| `ios-reader-presentation-shells.png` | Shell L: code and formula skip blocks with ghost indent, hairline and mute badge. |
| `ios-reader-presentation-pixel.png` | Pixel skip: the 1x1 tracking figure stays inert with no zoom badge. |
| `ios-reader-presentation-document-order.png` | Read order: top-of-article frame; the sweep assertions check the block order. |

The run logs and the authoritative copy live in the research repo at `evidence/2026-12-01-reader-presentation-b/`.
