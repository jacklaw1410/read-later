#if DEBUG
import Foundation
import ReadLaterCore
import ReadLaterUI

/// DEBUG-only seeded article for the Q21 revamp journey tests.
///
/// The demo article carries no figure alt text and no table caption, so the
/// V4 assertions (alt-named placeholder, caption below the grid) cannot run
/// against it. This fixture supplies one figure with alt text, one wide table
/// with a caption, one code block and one formula shell, built through the
/// same `SpokenPlanBuilder` the demo uses. Requested with
/// `--debug.q21fixture`; production never sees the flag.
enum Q21Fixture {
    static let flag = "--debug.q21fixture"
    static let title = "Q21 Revamp Fixture"
    static let figureAlt = "Loss curves over three seeds"
    static let figureCaption = "Figure 1 — Training loss falls fast, then levels off."
    static let tableCaption = "Table 1 — Validation metrics, three seeds."

    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains(flag)
    }

    static func makeDocument() -> ReadLaterCore.Document {
        let blocks: [Block] = [
            Block(
                id: 1,
                kind: .prose,
                confidence: 0.98,
                reason: "fixture: intro",
                text: "A slow bench tells the truth about a model. Train three seeds, write down every number, and let the table carry the weight it was built to carry."
            ),
            Block(
                id: 2,
                kind: .table,
                confidence: 0.94,
                reason: "fixture: table",
                text: "Model | Top-1 | Top-5 | Params | FLOPs | Seed\nResNet-50 | 76.1 | 92.9 | 25.6M | 4.1G | 0\nResNet-50 | 76.3 | 93.0 | 25.6M | 4.1G | 1\nViT-B/16 | 81.2 | 95.4 | 86.6M | 17.6G | 2",
                caption: tableCaption
            ),
            Block(
                id: 3,
                kind: .figure,
                confidence: 0.92,
                reason: "fixture: figure",
                text: figureCaption,
                imageURL: "https://example.com/figures/loss-curves.png",
                alt: figureAlt
            ),
            Block(
                id: 4,
                kind: .code,
                confidence: 0.99,
                reason: "fixture: code",
                text: "let pace = 140 // words per minute\nlet msPerWord = 60000 / pace // about 429 ms per word"
            ),
            Block(
                id: 5,
                kind: .math,
                confidence: 0.93,
                reason: "fixture: formula",
                text: "x = (−b ± √(b² − 4ac)) / 2a"
            ),
            Block(
                id: 6,
                kind: .prose,
                confidence: 0.98,
                reason: "fixture: outro",
                text: "Read the numbers twice and the story once. The table keeps the numbers; the caption keeps the story about them."
            ),
            Block(
                id: 7,
                kind: .figure,
                confidence: 0.9,
                reason: "fixture: tracking pixel",
                text: "Tracking pixel caption.",
                imageURL: "https://example.com/figures/pixel.gif",
                alt: "Tracking pixel",
                pixelHint: PixelHint(width: 1, height: 1)
            ),
        ]
        let plan = SpokenPlanBuilder.build(
            blocks: blocks,
            source: "example.com",
            sourceSHA256: "q21-fixture"
        )
        return Document(
            url: URL(string: "https://example.com/q21-fixture"),
            title: title,
            plan: plan
        )
    }
}
#endif
