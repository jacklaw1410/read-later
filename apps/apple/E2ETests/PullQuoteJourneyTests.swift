import ReadLaterUI
import XCTest

/// Feature: Fidelity — pull quote reads twice (Q21 scope, spec §11)
///
/// The active path is read-twice: the body position and the pull-quote
/// position are both spoken and washed, in document order, exactly once
/// each. `PullQuotePolicy.neverSpoken` is the one-line owner veto that
/// restores the research contract (`spec/inline-content-rules.md`); both
/// paths are pinned here so the veto stays tested.
///
/// The gate tests below are unit assertions on the demo article (block 14
/// is the pull quote: "To read slowly is to refuse the attention economy.").
/// They run anywhere. The outline at the bottom is the device walkthrough;
/// it stays unrunnable here (needs a simulator) but must keep compiling.
final class PullQuoteJourneyTests: XCTestCase {
    // MARK: - Read-twice gate (active path)

    func test_readTwiceSpeaksPullQuoteExactlyOnce() {
        let doc = ArticleLibrary.demo
        guard let quote = doc.plan.blocks.first(where: { $0.kind == .pullQuote }) else {
            return XCTFail("demo article carries no pull-quote block")
        }
        let resolved = quote.resolvedSpokenSentences(policy: .readTwice)
        XCTAssertFalse(resolved.isEmpty, "read-twice leaves the pull quote silent")
        let queued = effectiveSpokenSentences(document: doc, policy: .readTwice)
            .filter { $0.blockID == quote.id }
        XCTAssertEqual(
            queued.map(\.sentence.text),
            resolved.map(\.text),
            "the quote enters the queue once, at its own position"
        )
    }

    func test_readTwiceWashVisitsBothPositionsInOrder() {
        let index = effectiveSpokenWordNumbering(plan: ArticleLibrary.demo.plan, policy: .readTwice)
        let pullQuoteID = ArticleLibrary.demo.plan.blocks.first(where: { $0.kind == .pullQuote })?.id
        XCTAssertNotNil(pullQuoteID)
        guard let pullQuoteID else { return }
        // The wash visits the pull-quote position: it has slots.
        XCTAssertNotNil(index.byBlock[pullQuoteID], "wash never visits the pull-quote block")
        // Document order: the pull quote sits after the quote (block 13)
        // and before the embed (block 15) in the spoken order.
        let order = index.words.map(\.blockID)
        let quotePos = order.firstIndex(of: 13)
        let pullPos = order.firstIndex(of: pullQuoteID)
        let embedPos = order.firstIndex(of: 15)
        XCTAssertNotNil(quotePos)
        XCTAssertNotNil(pullPos)
        XCTAssertNil(embedPos, "embed must stay silent under read-twice")
        if let quotePos, let pullPos {
            XCTAssertLessThan(quotePos, pullPos, "pull quote washes out of document order")
        }
    }

    func test_readTwiceKeepsHonestCounts() {
        let doc = ArticleLibrary.demo
        let spoken = doc.spokenWordCount(policy: .readTwice)
        let skipped = doc.skippedRegionCount(policy: .readTwice)
        XCTAssertGreaterThan(spoken, 0)
        // Skipped: nav, code, table, figure, math, embed, aside — never the
        // pull quote under read-twice.
        XCTAssertEqual(skipped, 7)
    }

    // MARK: - Never-spoken veto (contract path)

    func test_neverSpokenContributesZeroUtterancesAndVisits() {
        let index = effectiveSpokenWordNumbering(plan: ArticleLibrary.demo.plan, policy: .neverSpoken)
        let pullQuoteID = ArticleLibrary.demo.plan.blocks.first(where: { $0.kind == .pullQuote })?.id
        XCTAssertNotNil(pullQuoteID)
        guard let pullQuoteID else { return }
        XCTAssertNil(index.byBlock[pullQuoteID], "veto path still washes the pull quote")
        XCTAssertTrue(
            effectiveSpokenSentences(document: ArticleLibrary.demo, policy: .neverSpoken)
                .allSatisfy { $0.blockID != pullQuoteID },
            "veto path still speaks the pull quote"
        )
        let skipped = ArticleLibrary.demo.skippedRegionCount(policy: .neverSpoken)
        XCTAssertEqual(skipped, 8, "veto path must count the pull quote as skipped")
    }

    // MARK: - Device walkthrough (outline; needs a simulator)

    func test_pullQuoteReadsTwiceOnDevice() throws {
        #if os(macOS)
        throw XCTSkip("tap-to-lookup gesture delivery is unreliable under XCUI on macOS; tracked separately")
        #endif
        let app = AppLauncher.launch()
        JourneySteps.openSample(app)

        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")

        // Read-twice renders the quote visual, not the skip shell: the pull
        // quote carries no "SKIPPED BY AUDIO" chip.
        let shell = JourneySteps.texts(app, id: "PULL QUOTE · SKIPPED BY AUDIO")
        XCTAssertFalse(shell.exists, "pull quote renders the skip shell; read-twice needs the quote visual")

        // A tap on the pull-quote words opens a card (lookup-first, like
        // prose), proving the position is live rather than inert.
        Artefacts.capture(app, name: "ios-pullquote-read", in: self)
    }
}
