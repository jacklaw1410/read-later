import ReadLaterCore
import Testing
@testable import ReadLaterUI

// MARK: - R8: list markers drawn from structure

private func listBlock(ordinal: Int? = nil) -> Block {
    Block(
        id: 1,
        kind: .list,
        confidence: 0.9,
        reason: "element: li",
        text: "One item.",
        ordinal: ordinal
    )
}

@Test func orderedItemDrawsStoredOrdinal() {
    #expect(listMarker(for: listBlock(ordinal: 3)) == "3.")
    #expect(listMarker(for: listBlock(ordinal: 12)) == "12.")
}

@Test func unorderedItemDrawsBullet() {
    #expect(listMarker(for: listBlock()) == "•")
}

@Test func nonListKindsDrawNoMarker() {
    let kinds: [BlockKind] = [
        .prose, .heading, .code, .table, .figure, .math, .quote,
        .pullQuote, .embed, .aside, .footnoteBody,
    ]
    for kind in kinds {
        let plain = Block(id: 1, kind: kind, confidence: 0.9, reason: "test", text: "Text.")
        #expect(listMarker(for: plain) == nil, "\(kind.rawValue)")
        // A stray ordinal never turns a non-list block into a numbered item;
        // the voice applies the same kind check.
        let numbered = Block(id: 2, kind: kind, confidence: 0.9, reason: "test", text: "Text.", ordinal: 2)
        #expect(listMarker(for: numbered) == nil, "\(kind.rawValue)")
    }
}

@Test func demoFixtureCarriesOrderedAndUnorderedItems() {
    // The snapshot harness drives the demo, so its lists must be per-item
    // blocks with stored ordinals on the ordered run and none on the bullet
    // run, in document order.
    let items = ArticleLibrary.demo.readingOrder.filter { $0.kind == .list }
    #expect(items.map(\.ordinal) == [1, 2, 3, nil, nil])
    #expect(items.map(listMarker(for:)) == ["1.", "2.", "3.", "•", "•"])
    // The marker stays out of the block text, so slot offsets and the
    // spoken-slice invariant stay untouched.
    for item in items {
        #expect(!item.text.hasPrefix("1.") && !item.text.hasPrefix("•"))
    }
}
