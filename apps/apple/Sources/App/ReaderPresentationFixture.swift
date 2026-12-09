#if DEBUG || DEVELOPER
import CoreGraphics
import Foundation
import ImageIO
import ReadLaterCore
import ReadLaterUI
import UniformTypeIdentifiers

/// Debug- and Developer-only seeded article for the reader presentation revamp journey tests.
///
/// The demo article carries no figure alt text and no table caption, so the
/// presentation assertions (alt-named placeholder, caption below the grid)
/// cannot run against it. This fixture supplies one figure with alt text,
/// one wide table with a caption, one code block, one formula shell and one
/// tracking pixel, built through the same `SpokenPlanBuilder` the demo uses.
/// `--debug.article=reader-presentation-fixture` seeds it into the store;
/// production never sees the flag.
enum ReaderPresentationFixture {
    static let title = "Reader Presentation Fixture"
    static let figureAlt = "Loss curves over three seeds"
    static let figureCaption = "Figure 1 — Training loss falls fast, then levels off."
    static let tableCaption = "Table 1 — Validation metrics, three seeds."
    /// One linked word that hits the installed pack and one that misses,
    /// so the lookup card's link chip can be exercised in both states.
    static let linkText = "susurrus\nzxqv"
    private static let linkWords = ["susurrus", "zxqv"]
    /// UTF-16 ranges for the two link runs. The plan counts offsets in
    /// UTF-16, matching the extractor's marks.
    private static var linkMarks: [InlineMark] {
        linkWords.compactMap { word in
            guard let range = linkText.range(of: word) else { return nil }
            let offset = linkText.utf16.distance(from: linkText.utf16.startIndex, to: range.lowerBound)
            return InlineMark(
                kind: .link,
                offset: offset,
                length: word.utf16.count,
                href: "https://example.com/glossary/\(word)"
            )
        }
    }

    /// A real image for the fixture. The journey runs offline, so the
    /// screenshot evidence would otherwise show only the placeholder. Draw
    /// a small three-seed loss chart once and serve it through `file://`.
    private static let figureImageURL: String = drawFigure()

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
                imageURL: figureImageURL,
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
            Block(
                id: 8,
                kind: .prose,
                confidence: 0.98,
                reason: "fixture: closing note",
                text: "End of the fixture. The tracking pixel above leaves no mark and cannot be enlarged. A real article often ends with a beacon like this one, placed after the last paragraph so the page can count a read without showing anything."
            ),
            Block(
                id: 9,
                kind: .prose,
                confidence: 0.98,
                reason: "fixture: closing note continued",
                text: "The closing lines give the scroll enough room to separate the figure, the shells and the tracking pixel into their own frames. Nothing here is spoken twice, and no block asks for a network fetch beyond the one figure already loaded."
            ),
            Block(
                id: 10,
                kind: .prose,
                confidence: 0.98,
                reason: "fixture: linked words",
                text: linkText,
                marks: linkMarks
            ),
        ]
        let plan = SpokenPlanBuilder.build(
            blocks: blocks,
            source: "example.com",
            sourceSHA256: "reader-presentation-fixture"
        )
        return Document(
            url: URL(string: "https://example.com/reader-presentation-fixture"),
            title: title,
            plan: plan
        )
    }

    /// Minimal chart renderer. No text: the alt and caption carry the
    /// meaning, and the screenshot only needs a real bitmap in the frame.
    private static func drawFigure() -> String {
        let width = 800
        let height = 500
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return "https://example.com/figures/loss-curves.png" }

        let w = CGFloat(width)
        let h = CGFloat(height)
        context.setFillColor(CGColor(red: 0.97, green: 0.95, blue: 0.91, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let left: CGFloat = 64
        let right = w - 48
        let bottom: CGFloat = 48
        let top = h - 40

        context.setStrokeColor(CGColor(red: 0.82, green: 0.79, blue: 0.72, alpha: 1))
        context.setLineWidth(1)
        for step in 0...4 {
            let y = bottom + (top - bottom) * CGFloat(step) / 4
            context.move(to: CGPoint(x: left, y: y))
            context.addLine(to: CGPoint(x: right, y: y))
        }
        context.strokePath()

        context.setStrokeColor(CGColor(red: 0.42, green: 0.40, blue: 0.36, alpha: 1))
        context.setLineWidth(1.5)
        context.move(to: CGPoint(x: left, y: bottom))
        context.addLine(to: CGPoint(x: left, y: top))
        context.move(to: CGPoint(x: left, y: bottom))
        context.addLine(to: CGPoint(x: right, y: bottom))
        context.strokePath()

        let series: [[CGFloat]] = [
            [0.86, 0.72, 0.58, 0.47, 0.39, 0.35, 0.32],
            [0.90, 0.78, 0.64, 0.52, 0.44, 0.40, 0.37],
            [0.82, 0.66, 0.51, 0.41, 0.34, 0.30, 0.28],
        ]
        let colours: [(CGFloat, CGFloat, CGFloat)] = [
            (0.09, 0.22, 0.33),
            (0.28, 0.45, 0.55),
            (0.62, 0.31, 0.22),
        ]
        for (values, colour) in zip(series, colours) {
            context.setStrokeColor(CGColor(red: colour.0, green: colour.1, blue: colour.2, alpha: 1))
            context.setLineWidth(3)
            context.setLineJoin(.round)
            for (index, value) in values.enumerated() {
                let x = left + (right - left) * CGFloat(index) / CGFloat(values.count - 1)
                let y = bottom + (top - bottom) * value
                if index == 0 {
                    context.move(to: CGPoint(x: x, y: y))
                } else {
                    context.addLine(to: CGPoint(x: x, y: y))
                }
            }
            context.strokePath()
        }

        guard let image = context.makeImage() else {
            return "https://example.com/figures/loss-curves.png"
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return "https://example.com/figures/loss-curves.png"
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return "https://example.com/figures/loss-curves.png"
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader-presentation-figure.png")
        do {
            try (data as Data).write(to: url, options: .atomic)
            return url.absoluteString
        } catch {
            return "https://example.com/figures/loss-curves.png"
        }
    }
}
#endif
