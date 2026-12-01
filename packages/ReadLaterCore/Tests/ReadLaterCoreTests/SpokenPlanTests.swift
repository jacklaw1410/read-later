import Foundation
import Testing
import ReadLaterCore

private func slicesAreExact(_ text: String, _ sentences: [Sentence]) -> Bool {
    sentences.allSatisfy { sentence in
        guard sentence.offset >= 0, sentence.length > 0,
            sentence.offset + sentence.length <= text.count
        else { return false }
        let a = text.index(text.startIndex, offsetBy: sentence.offset)
        let b = text.index(a, offsetBy: sentence.length)
        return String(text[a..<b]) == sentence.text
    }
}

@Test func threeSentencesGiveExactSlices() {
    let text = "First sentence here. Second sentence here! Third sentence here?"
    let sentences = SpokenPlanBuilder.sentences(in: text)
    #expect(sentences.count == 3)
    #expect(sentences[0].text == "First sentence here.")
    #expect(sentences[1].text == "Second sentence here!")
    #expect(sentences[2].text == "Third sentence here?")
    #expect(slicesAreExact(text, sentences))
}

@Test func abbreviationDoesNotSplit() {
    let text = "Mr. Smith went home. He slept well."
    let sentences = SpokenPlanBuilder.sentences(in: text)
    #expect(sentences.count == 2)
    #expect(sentences[0].text == "Mr. Smith went home.")
    #expect(slicesAreExact(text, sentences))
}

@Test func egAndIeDoNotSplit() {
    let text = "Add fruit, e.g. apples, to the list. Then serve."
    let sentences = SpokenPlanBuilder.sentences(in: text)
    #expect(sentences.count == 2)
    #expect(sentences[0].text == "Add fruit, e.g. apples, to the list.")
    #expect(slicesAreExact(text, sentences))
}

@Test func decimalNumberDoesNotSplit() {
    let text = "The value is 3.14. That is all."
    let sentences = SpokenPlanBuilder.sentences(in: text)
    #expect(sentences.count == 2)
    #expect(sentences[0].text == "The value is 3.14.")
    #expect(slicesAreExact(text, sentences))
}

@Test func leadingWhitespaceIsTrimmedButSliceStaysExact() {
    let text = "   Hello world. Bye now.  "
    let sentences = SpokenPlanBuilder.sentences(in: text)
    #expect(sentences.count == 2)
    #expect(sentences[0].offset == 3)
    #expect(sentences[0].text == "Hello world.")
    #expect(slicesAreExact(text, sentences))
}

@Test func paragraphBreakSplits() {
    let text = "First line\nSecond line"
    let sentences = SpokenPlanBuilder.sentences(in: text)
    #expect(sentences.count == 2)
    #expect(sentences[0].text == "First line")
    #expect(sentences[1].text == "Second line")
    #expect(slicesAreExact(text, sentences))
}

@Test func doubledPunctuationSplits() {
    let text = "Wait... what happened? Nothing."
    let sentences = SpokenPlanBuilder.sentences(in: text)
    #expect(sentences.count == 3)
    #expect(slicesAreExact(text, sentences))
}

@Test func headingSpeaksAndLeavesSkipped() {
    let blocks = [
        Block(id: 0, kind: .heading, confidence: 0.95, reason: "h2",
              text: "Why calm software wins."),
        Block(id: 1, kind: .code, confidence: 0.99, reason: "pre",
              text: ">>> import json\n>>> print(x)"),
    ]
    let plan = SpokenPlanBuilder.build(blocks: blocks, source: "test", sourceSHA256: "abc")
    #expect(plan.blocks[0].spoken.count == 1)
    #expect(plan.blocks[0].spoken[0].text == "Why calm software wins.")
    #expect(plan.blocks[1].spoken.isEmpty)
    #expect(plan.sentenceCount == 1)
    #expect(plan.spokenWords == 4)
    #expect(plan.skipped.count == 1)
    #expect(plan.skipped[0].blockID == 1)
    #expect(!plan.skipped.contains { $0.kind == .heading })
}

@Test func buildFillsSpokenRecursivelyAndCounts() {
    let blocks = [
        Block(id: 0, kind: .prose, confidence: 0.98, reason: "p",
              text: "First sentence. Second sentence."),
        Block(id: 1, kind: .code, confidence: 0.99, reason: "pre",
              text: ">>> import json\n>>> print(x)"),
        Block(id: 2, kind: .figure, confidence: 0.95, reason: "figure", text: "", children: [
            Block(id: 3, kind: .prose, confidence: 0.9, reason: "figcaption",
                  text: "A caption with one sentence."),
        ]),
        Block(id: 4, kind: .prose, confidence: 0.98, reason: "p", text: "   "),
    ]
    let plan = SpokenPlanBuilder.build(blocks: blocks, source: "test", sourceSHA256: "abc")
    #expect(plan.blocks[0].spoken.count == 2)
    #expect(plan.blocks[1].spoken.isEmpty)
    #expect(plan.blocks[2].spoken.isEmpty)
    #expect(plan.blocks[2].children[0].spoken.count == 1)
    #expect(plan.blocks[3].spoken.isEmpty)
    #expect(plan.sentenceCount == 3)
    #expect(plan.spokenWords == 9)
    #expect(plan.validationFailures == 0)
    #expect(plan.skipped.count == 1)
    #expect(plan.skipped[0].blockID == 1)
}

@Test func ordinalPrefixAppliesToFirstSentenceOnly() {
    let block = Block(id: 0, kind: .list, confidence: 0.9, reason: "li",
                      text: "First item here. Second sentence here.", ordinal: 3)
    #expect(SpokenPlanBuilder.ordinalPrefix(for: block) == "3. ")
    let plain = Block(id: 1, kind: .list, confidence: 0.9, reason: "li",
                      text: "No number here.")
    #expect(SpokenPlanBuilder.ordinalPrefix(for: plain) == nil)
    let prose = Block(id: 2, kind: .prose, confidence: 0.98, reason: "p",
                      text: "Prose.", ordinal: 3)
    #expect(SpokenPlanBuilder.ordinalPrefix(for: prose) == nil)
    let plan = SpokenPlanBuilder.build(blocks: [block], source: "test", sourceSHA256: "abc")
    let filled = plan.blocks[0]
    #expect(filled.spoken.count == 2)
    #expect(SpokenPlanBuilder.utteranceText(block: filled, sentence: filled.spoken[0]) == "3. First item here.")
    #expect(SpokenPlanBuilder.utteranceText(block: filled, sentence: filled.spoken[1]) == "Second sentence here.")
    #expect(plan.validationFailures == 0)
}

@Test func tableCaptionSpeaksOnceRowsStaySilent() {
    let table = Block(id: 0, kind: .table, confidence: 0.95, reason: "table",
                      text: "Quarterly sales 2024 Twelve thousand units. 2025 Fifteen thousand units.",
                      children: [
                          Block(id: 1, kind: .table, confidence: 0.9, reason: "tr",
                                text: "2024, Twelve thousand units."),
                          Block(id: 2, kind: .table, confidence: 0.9, reason: "tr",
                                text: "2025, Fifteen thousand units."),
                      ],
                      caption: "Quarterly sales")
    let plan = SpokenPlanBuilder.build(blocks: [table], source: "test", sourceSHA256: "abc")
    #expect(plan.blocks[0].spoken.map(\.text) == ["Quarterly sales"])
    #expect(plan.blocks[0].children.allSatisfy { $0.spoken.isEmpty })
    // Rows keep their skipped marks; the speaking parent does not.
    #expect(plan.skipped.count == 2)
    #expect(plan.validationFailures == 0)
}

@Test func tableWithoutCaptionStaysSilentWithSkippedMark() {
    let table = Block(id: 0, kind: .table, confidence: 0.95, reason: "table",
                      text: "Year, Sales",
                      children: [
                          Block(id: 1, kind: .table, confidence: 0.9, reason: "tr",
                                text: "Year, Sales"),
                      ])
    let plan = SpokenPlanBuilder.build(blocks: [table], source: "test", sourceSHA256: "abc")
    #expect(plan.blocks[0].spoken.isEmpty)
    // Parent plus its one row child each keep a skipped mark.
    #expect(plan.skipped.count == 2)
    #expect(plan.skipped.contains { $0.blockID == 0 })
}

@Test func diagnosticsPassThrough() {
    let plan = SpokenPlanBuilder.build(
        blocks: [], source: "test", sourceSHA256: "abc",
        diagnostics: ["footnote-orphan-marker": 1, "footnote-orphan-body": 2, "footnote-ambiguous": 0]
    )
    #expect(plan.diagnostics?["footnote-orphan-marker"] == 1)
    #expect(plan.diagnostics?["footnote-orphan-body"] == 2)
}

// MARK: - Voice gaps on extracted pages
private func gapPage(_ body: String) -> String {
    """
    <html><head><title>Test</title></head><body>\(body)</body></html>
    """
}

private func gapLong(_ subject: String) -> String {
    "\(subject) is a sentence that is long enough to score as an article paragraph, "
        + "with commas, clauses, and enough words for the extractor to read it as prose."
}

// MARK: - Gap 1: plaintext bare URLs speak the short domain

@Test func plaintextBareURLShortensSpokenKeepsFullURL() throws {
    let html = gapPage(
        """
        <p>\(gapLong("The opening paragraph of the article")) visit https://example.com/some/path?q=1 for details.</p>
        <p>\(gapLong("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let linked = try #require(result.blocks.first { ($0.urls ?? []).contains("https://example.com/some/path?q=1") })
    #expect(linked.text.contains("example.com"))
    #expect(!linked.text.contains("https://example.com/some/path?q=1"))
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    #expect(plan.validationFailures == 0)
    #expect(!plan.blocks.flatMap(\.spoken).map(\.text).joined().contains("https://"))
}

@Test func plaintextWwwURLShortensSpokenKeepsFullURL() throws {
    let html = gapPage(
        """
        <p>\(gapLong("The opening paragraph of the article")) see www.example.com/docs today.</p>
        <p>\(gapLong("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let linked = try #require(result.blocks.first { ($0.urls ?? []).contains("www.example.com/docs") })
    #expect(linked.text.contains("example.com"))
    #expect(!linked.text.contains("www.example.com/docs"))
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    #expect(plan.validationFailures == 0)
}

// MARK: - Gap 2: dt/dd voice join keeps blocks separate

@Test func definitionListVoiceJoinsTermDefinition() throws {
    let html = gapPage(
        """
        <div id="content">
        <p>\(gapLong("The opening paragraph of the article"))</p>
        <dl><dt>Latte</dt><dd>\(gapLong("A coffee drink with steamed milk"))</dd></dl>
        <p>\(gapLong("The closing paragraph of the article"))</p>
        </div>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    // Blocks stay separate: one per dt/dd item.
    let terms = result.blocks.filter { $0.reason == "dt" }
    let defs = result.blocks.filter { $0.reason == "dd" }
    #expect(terms.count == 1)
    #expect(defs.count == 1)
    #expect(terms[0].text == "Latte")
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    #expect(plan.validationFailures == 0)
    let dt = try #require(plan.blocks.first { $0.reason == "dt" })
    let dd = try #require(plan.blocks.first { $0.reason == "dd" })
    let first = try #require(dd.spoken.first)
    // Voice joins at utterance time only; the stored slice stays verbatim.
    #expect(SpokenPlanBuilder.utteranceText(block: dd, sentence: first, previous: dt) == "Latte: " + first.text)
    #expect(SpokenPlanBuilder.utteranceText(block: dd, sentence: first) == first.text)
    #expect(SpokenPlanBuilder.definitionPrefix(for: dd, previous: dt) == "Latte: ")
    #expect(SpokenPlanBuilder.definitionPrefix(for: dd, previous: nil) == nil)
    #expect(SpokenPlanInvariant.violations(in: plan.blocks).isEmpty)
}

// MARK: - Gap 3: pixel hints + embed target are additive and populated

@Test func pixelHintAndEmbedURLPopulateAndRoundTrip() throws {
    let html = gapPage(
        """
        <div id="content">
        <p>\(gapLong("The opening paragraph of the article"))</p>
        <figure><img src="https://example.com/pixel.png" width="1" height="1" alt="spacer" aria-hidden="true"></figure>
        <video src="https://example.com/clip.mp4"></video>
        <p>\(gapLong("The closing paragraph of the article"))</p>
        </div>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let image = try #require(result.blocks.first { $0.kind == .figure })
    #expect(image.imageURL == "https://example.com/pixel.png")
    #expect(image.pixelHint?.width == 1)
    #expect(image.pixelHint?.height == 1)
    #expect(image.pixelHint?.ariaHidden == true)
    let media = try #require(result.blocks.first { $0.kind == .embed })
    #expect(media.embedURL == "https://example.com/clip.mp4")
    // Voice untouched: shells stay silent.
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    #expect(plan.validationFailures == 0)
    #expect(plan.blocks.first { $0.kind == .figure }?.spoken.isEmpty == true)
    #expect(plan.blocks.first { $0.kind == .embed }?.spoken.isEmpty == true)
    // Round trip keeps the additive fields; old plans without them decode nil.
    let data = try JSONEncoder().encode(plan)
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let blocks = try #require(object["blocks"] as? [[String: Any]])
    #expect(blocks.contains { ($0["pixel_hint"] as? [String: Any])?["width"] as? Int == 1 })
    #expect(blocks.contains { $0["embed_url"] as? String == "https://example.com/clip.mp4" })
    let decoded = try JSONDecoder().decode(BlockPlan.self, from: data)
    #expect(decoded.blocks.first { $0.kind == .figure }?.pixelHint?.width == 1)
    #expect(decoded.blocks.first { $0.kind == .embed }?.embedURL == "https://example.com/clip.mp4")
    #expect(decoded.schemaVersion == 1)
    let oldJSON = """
    {"version": 1, "source": "a.html", "source_sha256": "abc", "sentence_count": 0,
     "spoken_words": 0, "validation_failures": 0,
     "blocks": [{"id": 0, "kind": "prose", "confidence": 0.9, "reason": "p",
       "text": "Plain.", "children": [], "spoken": [], "lowConfidence": false}],
     "skipped": []}
    """
    let old = try JSONDecoder().decode(BlockPlan.self, from: Data(oldJSON.utf8))
    #expect(old.blocks[0].pixelHint == nil)
    #expect(old.blocks[0].embedURL == nil)
}

// MARK: - Gap 4: aria-label caption stays an exact slice

@Test func ariaLabelCaptionInvariantHolds() throws {
    let html = gapPage(
        """
        <p>\(gapLong("The opening paragraph of the article"))</p>
        <table aria-label="Sales by year"><tr><th>Year</th><th>Sales</th></tr><tr><td>2024</td><td>Twelve thousand units moved in spring.</td></tr><tr><td>2025</td><td>Fifteen thousand units moved in spring.</td></tr></table>
        <p>\(gapLong("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let table = try #require(result.blocks.first { $0.kind == .table && $0.caption == "Sales by year" })
    // Prepended caption is findable as an exact slice of the block text.
    #expect(table.text.hasPrefix("Sales by year"))
    #expect(table.text.range(of: "Sales by year") != nil)
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    let planned = try #require(plan.blocks.first { $0.id == table.id })
    #expect(planned.spoken.map(\.text) == ["Sales by year"])
    #expect(SpokenPlanInvariant.violations(in: plan.blocks).isEmpty)
    #expect(plan.validationFailures == 0)
}
