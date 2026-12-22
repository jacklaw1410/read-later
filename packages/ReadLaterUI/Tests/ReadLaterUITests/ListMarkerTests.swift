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

@Test func nestedListsKeepDocumentOrderMarkersAndSpeech() throws {
    let prose = "The opening paragraph gives the article enough prose to classify as a reading document."
    let html = """
    <html><head><title>Test</title></head><body>
    <p>\(prose)</p>
    <p>\(prose)</p>
    <ol>
    <li>Outer first item.</li>
    <li>Outer second item.
    <ul><li>Inner bullet a item.</li><li>Inner bullet b item.</li></ul>
    </li>
    <li>Outer third item.
    <ol><li>Deep first item.</li><li>Deep second item.</li></ol>
    </li>
    </ol>
    <p>\(prose)</p>
    <p>\(prose)</p>
    </body></html>
    """
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let items = result.blocks.filter { $0.kind == .list }
    #expect(items.map(\.text) == [
        "Outer first item.",
        "Outer second item.",
        "Inner bullet a item.",
        "Inner bullet b item.",
        "Outer third item.",
        "Deep first item.",
        "Deep second item.",
    ])
    #expect(items.map(\.ordinal) == [1, 2, nil, nil, 3, 1, 2])
    #expect(items.map(listMarker(for:)) == ["1.", "2.", "•", "•", "3.", "1.", "2."])
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    #expect(plan.validationFailures == 0)
    for item in items {
        let spoken = try #require(plan.blocks.first { $0.id == item.id })
        let first = try #require(spoken.spoken.first)
        let utterance = SpokenPlanBuilder.utteranceText(block: spoken, sentence: first)
        if let ordinal = item.ordinal {
            #expect(utterance == "\(ordinal). " + first.text)
            for sentence in spoken.spoken.dropFirst() {
                #expect(SpokenPlanBuilder.utteranceText(block: spoken, sentence: sentence) == sentence.text)
            }
        } else {
            #expect(SpokenPlanBuilder.ordinalPrefix(for: item) == nil)
            #expect(utterance == first.text)
        }
        #expect(!item.text.contains("•"))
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
