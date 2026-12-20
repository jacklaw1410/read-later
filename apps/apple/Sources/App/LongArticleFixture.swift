#if DEBUG || DEVELOPER
import Foundation
import ReadLaterCore

/// Deterministic long article seeded for the Reader-open performance gate.
///
/// The block count and prose length match a long extracted article so eager
/// full-document rendering creates enough platform text controls to stand well
/// above the benchmark noise floor. Seeding runs at launch and is outside the
/// measured `reader.open` interval.
enum LongArticleFixture {
    static let title = "Long Article Performance Fixture"
    static let blockCount = 480

    private static let documentID = UUID(uuidString: "E6C1C4A8-7BBD-4F32-9F1D-2B3C8A1E6D21")!
    private static let addedAt = Date(timeIntervalSince1970: 1_800_000_000)
    private static let paragraph = """
        A careful reader returns to the page after a pause and expects the words to be where they were left. \
        The layout remembers each paragraph and keeps the next one ready while the voice moves forward. \
        Small details of spacing and line height make a long article calm to read from the first line to the last.
        """

    static func makeDocument() -> ReadLaterCore.Document {
        let blocks = (0 ..< blockCount).map { index in
            ReadLaterCore.Block(
                id: index,
                kind: .prose,
                confidence: 1,
                reason: "long-article fixture",
                text: "\(index + 1). \(paragraph)"
            )
        }
        let plan = SpokenPlanBuilder.build(
            blocks: blocks,
            source: "long-article-fixture",
            sourceSHA256: "long-article-fixture"
        )
        return ReadLaterCore.Document(
            id: documentID,
            url: URL(string: "https://example.com/long-article-fixture"),
            title: title,
            plan: plan,
            addedAt: addedAt
        )
    }
}
#endif
