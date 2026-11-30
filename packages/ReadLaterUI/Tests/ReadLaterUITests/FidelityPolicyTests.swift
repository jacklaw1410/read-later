import ReadLaterCore
import ReadLaterUI
import XCTest
import Foundation

/// Fidelity rebuild slice: pull-quote policy, ordinal wash offset, table
/// caption dedup, link/embed seams. Pure logic; no view rendering.
final class FidelityPolicyTests: XCTestCase {
    // MARK: - Helpers

    private func plan(blocks: [Block]) -> BlockPlan {
        SpokenPlanBuilder.build(blocks: blocks, source: "test", sourceSHA256: "00")
    }

    private func proseBlock(id: Int, text: String) -> Block {
        Block(id: id, kind: .prose, confidence: 0.95, reason: "test", text: text)
    }

    private func pullQuoteBlock(id: Int, text: String) -> Block {
        Block(id: id, kind: .pullQuote, confidence: 0.9, reason: "test", text: text)
    }

    private var quoteText: String { "To read slowly is to refuse the attention economy." }

    // MARK: - Pull-quote policy: read twice by default

    func testDefaultPolicyIsReadTwice() {
        XCTAssertEqual(PullQuotePolicy.default, .readTwice)
    }

    func testReadTwiceFillsSpokenFromText() {
        let block = pullQuoteBlock(id: 14, text: quoteText)
        let resolved = block.resolvedSpokenSentences(policy: .readTwice)
        XCTAssertFalse(resolved.isEmpty)
        // Exact slices: the filled sentences tile the block text.
        XCTAssertEqual(resolved.map(\.text).joined(separator: " "), quoteText)
    }

    func testNeverSpokenKeepsZeroUtterances() {
        let block = pullQuoteBlock(id: 14, text: quoteText)
        XCTAssertTrue(block.resolvedSpokenSentences(policy: .neverSpoken).isEmpty)
    }

    func testReadTwiceVisitsBothPositionsInOrderExactlyOnce() {
        // The D17 gate: body occurrence and pull-quote occurrence each read
        // once, in document order — twice total for the shared text.
        let shared = "Attention is a practice."
        let doc = Document(
            url: nil, title: "T",
            plan: plan(blocks: [proseBlock(id: 1, text: shared), pullQuoteBlock(id: 2, text: shared)])
        )
        let index = effectiveSpokenWordNumbering(plan: doc.plan, policy: .readTwice)
        let perBlock = [index.byBlock[1]?.count ?? 0, index.byBlock[2]?.count ?? 0]
        XCTAssertEqual(perBlock, [4, 4])
        XCTAssertEqual(index.words.map(\.blockID), [1, 1, 1, 1, 2, 2, 2, 2])
        // Document order preserved end to end through the session's path.
        let sentences = effectiveSpokenSentences(document: doc, policy: .readTwice)
        XCTAssertEqual(sentences.map(\.blockID), [1, 2])
    }

    func testNeverSpokenSkipsPullQuotePosition() {
        let shared = "Attention is a practice."
        let doc = Document(
            url: nil, title: "T",
            plan: plan(blocks: [proseBlock(id: 1, text: shared), pullQuoteBlock(id: 2, text: shared)])
        )
        let index = effectiveSpokenWordNumbering(plan: doc.plan, policy: .neverSpoken)
        XCTAssertNil(index.byBlock[2])
        XCTAssertEqual(index.words.map(\.blockID), [1, 1, 1, 1])
        XCTAssertTrue(effectiveSpokenSentences(document: doc, policy: .neverSpoken).map(\.blockID) == [1])
    }

    func testCountsAgreeWithPolicy() {
        let doc = Document(
            url: nil, title: "T",
            plan: plan(blocks: [proseBlock(id: 1, text: "Hello world."), pullQuoteBlock(id: 2, text: quoteText)])
        )
        XCTAssertGreaterThan(doc.spokenWordCount(policy: .readTwice), doc.spokenWordCount(policy: .neverSpoken))
        XCTAssertEqual(doc.skippedRegionCount(policy: .readTwice), 0)
        XCTAssertEqual(doc.skippedRegionCount(policy: .neverSpoken), 1)
        XCTAssertFalse(pullQuoteBlock(id: 2, text: quoteText).isSkippedByAudio(policy: .readTwice))
        XCTAssertTrue(pullQuoteBlock(id: 2, text: quoteText).isSkippedByAudio(policy: .neverSpoken))
    }

    // MARK: - Ordinal wash offset

    func testOrdinalPrefixLengthMatchesSpokenPrefix() {
        let block = Block(id: 1, kind: .list, confidence: 0.9, reason: "test", text: "First item here.", ordinal: 3)
        XCTAssertEqual(SpokenPlanBuilder.ordinalPrefix(for: block), "3. ")
        XCTAssertEqual(OrdinalWash.prefixLength(for: block), ("3. " as NSString).length)
        XCTAssertEqual(OrdinalWash.prefixLength(for: proseBlock(id: 2, text: "Plain.")), 0)
    }

    func testReportedRangeShiftsPastPrefix() {
        // TTS speaks "3. First item here."; the wash must land on "First".
        XCTAssertEqual(
            OrdinalWash.sentenceRange(forReportedRange: NSRange(location: 3, length: 5), prefixLength: 3),
            NSRange(location: 0, length: 5)
        )
        // A range inside the prefix names the item number, not a word: the
        // caller pins the utterance's first word instead of resolving.
        XCTAssertNil(OrdinalWash.sentenceRange(forReportedRange: NSRange(location: 0, length: 2), prefixLength: 3))
        // No prefix: identity, so every other block is untouched.
        XCTAssertEqual(
            OrdinalWash.sentenceRange(forReportedRange: NSRange(location: 4, length: 2), prefixLength: 0),
            NSRange(location: 4, length: 2)
        )
    }

    func testWashLandsOnCorrectWordThroughPrefix() {
        let block = Block(id: 7, kind: .list, confidence: 0.9, reason: "test", text: "First item here.", ordinal: 3)
        let filled = plan(blocks: [block])
        let index = SpokenWordNumbering(plan: filled)
        let prefix = OrdinalWash.prefixLength(for: block)
        XCTAssertGreaterThan(prefix, 0)
        // Every spoken word resolves through the prefixed utterance offset.
        for slot in index.words {
            let reported = NSRange(location: slot.range.location + prefix, length: slot.range.length)
            let adjusted = OrdinalWash.sentenceRange(forReportedRange: reported, prefixLength: prefix)
            XCTAssertNotNil(adjusted)
            XCTAssertEqual(index.wordIndex(utteranceIndex: slot.utteranceIndex, blockRange: adjusted!), slot.index)
        }
    }

    // MARK: - Table caption dedup

    func testCaptionShownOnceGridDropsDuplicateRow() {
        let display = tableDisplay(caption: "Sales by quarter", rows: [["Sales by quarter"], ["Q1", "10"]])
        XCTAssertEqual(display.caption, "Sales by quarter")
        XCTAssertEqual(display.rows, [["Q1", "10"]])
    }

    func testCaptionPrefixStrippedFromLoneFallbackLine() {
        let display = tableDisplay(caption: "Sales by quarter", rows: [["Sales by quarter Q1 10"]])
        XCTAssertEqual(display.caption, "Sales by quarter")
        XCTAssertEqual(display.rows, [["Q1 10"]])
    }

    func testNoCaptionPassesRowsThrough() {
        let rows = [["a", "b"], ["c", "d"]]
        let display = tableDisplay(caption: nil, rows: rows)
        XCTAssertNil(display.caption)
        XCTAssertEqual(display.rows, rows)
    }

    // MARK: - Link and embed seams

    func testLinkTapInsideRunResolvesURL() {
        // "click here now": the run covers "here" (chars 6..<10).
        let block = Block(
            id: 1, kind: .prose, confidence: 0.95, reason: "test", text: "click here now",
            marks: [InlineMark(kind: .link, offset: 6, length: 4, href: "https://example.com/x")]
        )
        XCTAssertEqual(block.linkURL(atUTF16Index: 7), URL(string: "https://example.com/x"))
        XCTAssertNil(block.linkURL(atUTF16Index: 0))
    }

    func testLinkTapSurvivesAstralPrefix() {
        // The emoji is one Character but two UTF-16 units: the mark offset
        // counts Characters, the tap index UTF-16.
        let text = "😀 go here"
        // "here" starts at char 6.
        let block = Block(
            id: 1, kind: .prose, confidence: 0.95, reason: "test", text: text,
            marks: [InlineMark(kind: .link, offset: 6, length: 4, href: "https://example.com/y")]
        )
        let utf16OfHere = ("😀 go " as NSString).length
        XCTAssertEqual(block.linkURL(atUTF16Index: utf16OfHere + 1), URL(string: "https://example.com/y"))
        XCTAssertNil(block.linkURL(atUTF16Index: 0))
    }

    func testPlainWordHasNoLink() {
        XCTAssertNil(proseBlock(id: 1, text: "plain words here").linkURL(atUTF16Index: 2))
    }

    func testEmbedTargetURL() {
        XCTAssertEqual(
            Block(id: 1, kind: .embed, confidence: 0.9, reason: "test", text: "clip", embedURL: "https://example.com/v").embedTargetURL,
            URL(string: "https://example.com/v")
        )
        XCTAssertNil(Block(id: 1, kind: .embed, confidence: 0.9, reason: "test", text: "clip").embedTargetURL)
    }
}
