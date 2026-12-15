import ReadLaterCore
import ReadLaterUI
import XCTest
import Foundation

/// Pure logic for the reader surface. No view rendering assertions.
@MainActor
final class ReaderSurfaceTests: XCTestCase {
    // MARK: - Helpers

    private func proseBlock(id: Int, text: String) -> Block {
        let sentence = Sentence(offset: 0, length: (text as NSString).length, text: text)
        return Block(id: id, kind: .prose, confidence: 0.95, reason: "test", text: text, spoken: [sentence])
    }

    private func skippedBlock(id: Int, kind: BlockKind, text: String) -> Block {
        Block(id: id, kind: kind, confidence: 0.95, reason: "test", text: text, spoken: [])
    }

    private func document(blocks: [Block], url: String? = "https://example.com/article") -> Document {
        let plan = BlockPlan(source: url ?? "test", sourceSHA256: "00", blocks: blocks)
        return Document(url: url.flatMap(URL.init(string:)), title: "Test", plan: plan)
    }

    // MARK: - Wash emphasis

    func testEmphasisReturnsAllFiveStates() {
        let playing = PlaybackState(status: .playing)
        let paused = PlaybackState()
        XCTAssertEqual(WashState(wordIndex: 3).emphasis(for: 3, isPlaying: playing.isPlaying, selectedWordIndex: nil), .current)
        XCTAssertEqual(WashState(wordIndex: 3).emphasis(for: 3, isPlaying: paused.isPlaying, selectedWordIndex: nil), .paused)
        XCTAssertEqual(WashState().emphasis(for: 5, isPlaying: playing.isPlaying, selectedWordIndex: 5), .selected)
        XCTAssertEqual(
            WashState(wordIndex: 5).emphasis(for: 5, isPlaying: playing.isPlaying, selectedWordIndex: 5),
            .coincide
        )
        XCTAssertEqual(WashState(wordIndex: 3).emphasis(for: 4, isPlaying: playing.isPlaying, selectedWordIndex: nil), .none)
    }

    // MARK: - Reading order

    func testBodyBlocksExcludeNotes() {
        let note = Block(id: 3, kind: .footnoteBody, confidence: 0.9, reason: "test", text: "A note.", spoken: [])
        let doc = document(blocks: [proseBlock(id: 1, text: "Hello world."), note])
        XCTAssertEqual(doc.bodyBlocks.map(\.id), [1])
        XCTAssertEqual(doc.noteBlocks.map(\.id), [3])
    }

    // MARK: - Counts

    func testSpokenWordCountMatchesSpokenWordNumbering() {
        let doc = document(blocks: [
            proseBlock(id: 1, text: "Hello world."),
            skippedBlock(id: 2, kind: .code, text: "let x = 1"),
            proseBlock(id: 3, text: "One more sentence here."),
        ])
        XCTAssertEqual(doc.spokenWordCount, SpokenWordNumbering(plan: doc.plan).totalWords)
    }

    func testSkippedRegionCountCountsBlocksNotNotes() {
        let note = Block(id: 9, kind: .footnoteBody, confidence: 0.9, reason: "test", text: "A note.", spoken: [])
        let doc = document(blocks: [
            proseBlock(id: 1, text: "Hello world."),
            skippedBlock(id: 2, kind: .code, text: "let x = 1"),
            skippedBlock(id: 3, kind: .table, text: "a\tb"),
            skippedBlock(id: 4, kind: .figure, text: "A caption."),
            note,
        ])
        XCTAssertEqual(doc.skippedRegionCount, 3)
    }

    // MARK: - Block roles

    func testBlockRolesPairsMarkerWithPrecedingBlockAndNoteByOrder() {
        let note = Block(id: 3, kind: .footnoteBody, confidence: 0.9, reason: "test", text: "First note.", spoken: [])
        let doc = document(blocks: [
            proseBlock(id: 1, text: "Hello world."),
            skippedBlock(id: 2, kind: .footnoteMarker, text: "¹"),
            proseBlock(id: 4, text: "Goodbye world."),
            note,
        ])
        let blockRoles = BlockRoles(document: doc)
        XCTAssertEqual(blockRoles.footnotes, [1: FootnoteAttachment(marker: "¹", noteIndex: 0)])
        XCTAssertEqual(blockRoles.readableBlocks.map(\.id), [1, 4])
        XCTAssertEqual(blockRoles.noteBlocks.map(\.id), [3])
    }

    func testBlockRolesGivesNoAttachmentToMarkerWithoutNote() {
        let doc = document(blocks: [
            proseBlock(id: 1, text: "Hello world."),
            skippedBlock(id: 2, kind: .footnoteMarker, text: "¹"),
        ])
        XCTAssertTrue(BlockRoles(document: doc).footnotes.isEmpty)
    }

    func testBlockRolesGivesNoAttachmentToMarkerDirectlyAfterMarker() {
        let first = Block(id: 4, kind: .footnoteBody, confidence: 0.9, reason: "test", text: "First note.", spoken: [])
        let second = Block(id: 5, kind: .footnoteBody, confidence: 0.9, reason: "test", text: "Second note.", spoken: [])
        let doc = document(blocks: [
            proseBlock(id: 1, text: "Hello world."),
            skippedBlock(id: 2, kind: .footnoteMarker, text: "¹"),
            skippedBlock(id: 3, kind: .footnoteMarker, text: "²"),
            first,
            second,
        ])
        XCTAssertEqual(BlockRoles(document: doc).footnotes, [1: FootnoteAttachment(marker: "¹", noteIndex: 0)])
    }

    func testBlockRolesCountsMatchDocument() {
        let doc = document(blocks: [
            proseBlock(id: 1, text: "Hello world."),
            skippedBlock(id: 2, kind: .code, text: "let x = 1"),
        ])
        let blockRoles = BlockRoles(document: doc)
        XCTAssertEqual(blockRoles.spokenWordCount, doc.spokenWordCount)
        XCTAssertEqual(blockRoles.skippedRegionCount, doc.skippedRegionCount)
    }

    // MARK: - Reader seed

    func testSeedWithoutSavedPlaceHasNoStartWord() {
        let doc = document(blocks: [proseBlock(id: 1, text: "Hello world.")])
        XCTAssertNil(ReaderSeed(document: doc, savedWordIndex: nil).startWord)
    }

    func testSeedKeepsSavedWordInRange() {
        let doc = document(blocks: [proseBlock(id: 1, text: "One two three.")])
        XCTAssertEqual(ReaderSeed(document: doc, savedWordIndex: 1).startWord, 1)
    }

    func testSeedClampsSavedWordToLastSpokenWord() {
        let doc = document(blocks: [proseBlock(id: 1, text: "One two three.")])
        XCTAssertEqual(ReaderSeed(document: doc, savedWordIndex: 99).startWord, 2)
    }

    func testSeedClampsNegativeSavedWordToZero() {
        let doc = document(blocks: [proseBlock(id: 1, text: "One two three.")])
        XCTAssertEqual(ReaderSeed(document: doc, savedWordIndex: -4).startWord, 0)
    }

    func testSeedWithoutSpokenWordsHasNoStartWord() {
        let doc = document(blocks: [skippedBlock(id: 1, kind: .code, text: "let x = 1")])
        XCTAssertNil(ReaderSeed(document: doc, savedWordIndex: 3).startWord)
    }

    func testSeedCarriesEntryIdentityAndMark() {
        let doc = document(blocks: [proseBlock(id: 1, text: "Hello world.")])
        let plain = ReaderSeed(document: doc, savedWordIndex: nil)
        XCTAssertEqual(plain.entryKey, "")
        XCTAssertFalse(plain.markedDone)

        let marked = ReaderSeed(
            document: doc, savedWordIndex: nil,
            entryKey: "https://example.com/article", markedDone: true)
        XCTAssertEqual(marked.entryKey, "https://example.com/article")
        XCTAssertTrue(marked.markedDone)
    }

    // MARK: - Spoken word numbering gaps

    func testCodeBlockHasNoSpokenEntryAndGapTapReturnsNil() {
        let doc = document(blocks: [
            proseBlock(id: 1, text: "hello world"),
            skippedBlock(id: 2, kind: .code, text: "let x = 1"),
            proseBlock(id: 3, text: "goodbye world"),
        ])
        let index = SpokenWordNumbering(plan: doc.plan)
        XCTAssertNil(index.byBlock[2])
        XCTAssertNotNil(index.byBlock[1])
        XCTAssertNotNil(index.byBlock[3])
        // Index 5 is the space between "hello" and "world": inside no word range.
        XCTAssertNil(index.word(inBlock: 1, atUTF16Index: 5))
        XCTAssertEqual(index.word(inBlock: 1, atUTF16Index: 0)?.text, "hello")
    }

    // MARK: - Wash scroll target

    func testWashScrollTargetStaysInsideDeadBand() {
        XCTAssertNil(washScrollTarget(washMidY: 510, viewportOriginY: 400, viewportHeight: 200, maxOffset: 2000))
    }

    func testWashScrollTargetMovesWhenFar() {
        XCTAssertEqual(washScrollTarget(washMidY: 900, viewportOriginY: 400, viewportHeight: 200, maxOffset: 2000), 800)
    }

    func testWashScrollTargetClampsToBounds() {
        XCTAssertEqual(washScrollTarget(washMidY: 100, viewportOriginY: 400, viewportHeight: 200, maxOffset: 2000), 0)
        XCTAssertEqual(washScrollTarget(washMidY: 5000, viewportOriginY: 0, viewportHeight: 200, maxOffset: 1200), 1200)
    }

    // MARK: - Wash chip box

    func testWashChipBoxCoversTypeNotLineBox() {
        // A 19 pt word on a 31 pt line: the chip is the 23 pt type box, with
        // 2 pt of side air. TextKit puts the extra leading above the glyphs,
        // so the chip carries a 4 pt downward nudge to sit on the type box.
        let box = washChipBox(
            glyphBox: CGRect(x: 10, y: 100, width: 60, height: 31),
            origin: .zero,
            ascender: 18,
            descender: -5
        )
        XCTAssertEqual(box.height, 23)
        XCTAssertEqual(box.minY, 108)
        XCTAssertEqual(box.minX, 8)
        XCTAssertEqual(box.width, 64)
    }

    func testWashFragmentRangesSplitMarkAcrossLines() {
        // A slot wrapping over three lines: one piece per touched fragment,
        // clipped to the mark at both ends, disjoint fragments dropped.
        let mark = NSRange(location: 15, length: 40)
        let lines = [
            NSRange(location: 0, length: 20),
            NSRange(location: 20, length: 20),
            NSRange(location: 40, length: 20),
            NSRange(location: 60, length: 20),
        ]
        XCTAssertEqual(
            washFragmentGlyphRanges(markGlyphRange: mark, lineFragmentGlyphRanges: lines),
            [
                NSRange(location: 15, length: 5),
                NSRange(location: 20, length: 20),
                NSRange(location: 40, length: 15),
            ]
        )
    }

    func testWashFragmentRangesSingleLineMarkIsUnchanged() {
        let mark = NSRange(location: 5, length: 8)
        let lines = [
            NSRange(location: 0, length: 20),
            NSRange(location: 20, length: 20),
        ]
        XCTAssertEqual(
            washFragmentGlyphRanges(markGlyphRange: mark, lineFragmentGlyphRanges: lines),
            [mark]
        )
    }

    func testWashFragmentRangesEmptyMarkDrawsNothing() {
        let lines = [NSRange(location: 0, length: 20)]
        XCTAssertTrue(
            washFragmentGlyphRanges(
                markGlyphRange: NSRange(location: NSNotFound, length: 0),
                lineFragmentGlyphRanges: lines
            ).isEmpty
        )
        XCTAssertTrue(
            washFragmentGlyphRanges(
                markGlyphRange: NSRange(location: 0, length: 0),
                lineFragmentGlyphRanges: lines
            ).isEmpty
        )
        XCTAssertTrue(
            washFragmentGlyphRanges(
                markGlyphRange: NSRange(location: 100, length: 5),
                lineFragmentGlyphRanges: lines
            ).isEmpty
        )
    }

    func testWashChipBoxNudgeMovesChipDown() {
        // The nudge is the whole fix for a chip that sits high. Pin it: the
        // default is 4 pt, and a 0 pt nudge is the old centred box.
        let glyphBox = CGRect(x: 10, y: 100, width: 60, height: 31)
        let centred = washChipBox(
            glyphBox: glyphBox,
            origin: .zero,
            ascender: 18,
            descender: -5,
            verticalNudge: 0
        )
        let nudged = washChipBox(
            glyphBox: glyphBox,
            origin: .zero,
            ascender: 18,
            descender: -5
        )
        XCTAssertEqual(centred.minY, 104)
        XCTAssertEqual(nudged.minY - centred.minY, 4)
        XCTAssertEqual(nudged.height, centred.height)
    }

    // MARK: - Fidelity slice: table grid

    #if canImport(SwiftUI)
    private func view(for block: Block) -> BlockView {
        let plan = BlockPlan(source: "test", sourceSHA256: "00", blocks: [block])
        let spoken = SpokenWordNumbering(plan: plan)
        return BlockView(
            block: block,
            washCursor: BlockWashState(),
            playback: PlaybackState(),
            slots: spoken.byBlock[block.id] ?? [],
            onTapWord: { _, _, _ in },
            onTapNote: { _ in }
        )
    }

    func testTableRowsSplitTabs() {
        let block = skippedBlock(id: 1, kind: .table, text: "a\tb\nc\td")
        XCTAssertEqual(view(for: block).tableRows(), [["a", "b"], ["c", "d"]])
    }

    func testTableRowsSplitPipes() {
        let block = skippedBlock(id: 1, kind: .table, text: "| a | b |\n| c | d |")
        XCTAssertEqual(view(for: block).tableRows(), [["a", "b"], ["c", "d"]])
    }

    func testTableRowsPreferChildrenAndDropBlanks() {
        let block = Block(
            id: 1, kind: .table, confidence: 0.9, reason: "test",
            text: "fallback",
            children: [
                Block(id: 2, kind: .table, confidence: 0.9, reason: "test", text: "x\ty"),
                Block(id: 3, kind: .table, confidence: 0.9, reason: "test", text: "  "),
            ]
        )
        XCTAssertEqual(view(for: block).tableRows(), [["x", "y"]])
    }

    func testTableCommaFallbackStaysOneCell() {
        // The extractor's comma-joined fallback must survive grid parsing
        // as a single cell until the cell grid lands.
        let block = skippedBlock(id: 1, kind: .table, text: "a, b, c")
        XCTAssertEqual(view(for: block).tableRows(), [["a, b, c"]])
    }

    // MARK: - Fidelity slice: shell labels and image naming

    func testMathChipLabelIsFormula() {
        XCTAssertEqual(BlockKind.math.skipChipLabel, "Formula · skipped by audio")
    }

    func testFigureAndImageChipsStayCalm() {
        XCTAssertEqual(BlockKind.figure.skipChipLabel, "Image · skipped by audio")
        XCTAssertEqual(BlockKind.image.skipChipLabel, "Image · skipped by audio")
    }

    func testAccessibleImageLabelUsesAlt() {
        let withAlt = Block(id: 1, kind: .figure, confidence: 0.9, reason: "t", text: "cap", imageURL: "https://e.com/a.jpg", alt: "A reader")
        XCTAssertEqual(view(for: withAlt).accessibleImageLabel, "A reader")
        let withoutAlt = skippedBlock(id: 1, kind: .figure, text: "cap")
        XCTAssertEqual(view(for: withoutAlt).accessibleImageLabel, "Image")
    }
    #endif

    // MARK: - Fidelity slice: image disk cache

    private func tempCache(ttl: TimeInterval = 60) -> (ArticleImageCache, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        return (ArticleImageCache(directory: dir, ttl: ttl), dir)
    }

    func testCacheStoresAndServes() throws {
        let (cache, _) = tempCache()
        XCTAssertNil(cache.data(for: "https://example.com/a.jpg"))
        try cache.store(Data([1, 2, 3]), for: "https://example.com/a.jpg")
        XCTAssertEqual(cache.data(for: "https://example.com/a.jpg"), Data([1, 2, 3]))
    }

    func testCacheExpiresAfterTTL() throws {
        let (cache, dir) = tempCache(ttl: 60)
        try cache.store(Data([9]), for: "https://example.com/b.jpg")
        let file = dir.appendingPathComponent(cache.cacheKey(for: "https://example.com/b.jpg"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)],
            ofItemAtPath: file.path
        )
        XCTAssertNil(cache.data(for: "https://example.com/b.jpg"))
    }

    func testCacheKeysDifferPerURL() {
        let (cache, _) = tempCache()
        XCTAssertNotEqual(cache.cacheKey(for: "https://example.com/a.jpg"), cache.cacheKey(for: "https://example.com/c.jpg"))
    }
}
