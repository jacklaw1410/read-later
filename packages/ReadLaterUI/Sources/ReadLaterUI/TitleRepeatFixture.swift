import Foundation
import ReadLaterCore

// Compiled in every configuration: the Developer app seeds this fixture, and a
// custom Xcode configuration's compilation condition does not reach this
// package target. Production Release never references it.

/// Test-only article for the title-repeat journey.
///
/// The page opens by repeating its own title as the first paragraph, with the
/// trailing full stop the rule strips. The blocks come from the real
/// `SwiftSoupExtractor` and the real `SpokenPlanBuilder`, so the journey proves
/// the drop where it runs instead of hand-building the result.
/// `--debug.article=title-repeat-fixture` seeds it into the store.
public enum TitleRepeatFixture {
    public static let title = "The bench, the model"
    public static let repeated = "The bench, the model."
    public static let firstParagraph = "A slow bench tells the truth about a model. Train three seeds, write down every number, and let the table carry the weight it was built to carry."
    public static let secondParagraph = "The reader should meet the first paragraph, not the title again. A page that repeats itself costs a reader their place."

    public static let spokenWords = (firstParagraph + " " + secondParagraph)
        .split(whereSeparator: { $0.isWhitespace })
        .count

    public static func makeDocument() -> Document? {
        let html = """
        <html><head><title>\(title)</title></head><body><div id="content">
        <p>\(repeated)</p>
        <p>\(firstParagraph)</p>
        <p>\(secondParagraph)</p>
        </div></body></html>
        """
        guard let result = try? SwiftSoupExtractor().extract(
            html: html,
            source: "https://example.com/title-repeat",
            httpStatus: 200
        ) else { return nil }
        let plan = SpokenPlanBuilder.build(
            blocks: result.blocks,
            source: "example.com",
            sourceSHA256: String(repeating: "0", count: 64),
            diagnostics: result.diagnostics
        )
        return Document(
            url: URL(string: "https://example.com/title-repeat"),
            title: result.title,
            plan: plan
        )
    }
}
