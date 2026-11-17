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
