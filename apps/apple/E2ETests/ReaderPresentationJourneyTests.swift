import ReadLaterUI
import XCTest
#if os(macOS)
import AppKit
#endif

/// Feature: Fidelity — reader presentation.
///
/// Extends the reading journeys for the revamped inline blocks: table
/// captions below the scrollable grid, alt-named figure placeholders, the
/// fixed-height enlarge dialog, calm sentence-case skip shells, and the
/// tracking pixel that draws nothing. No earlier E2E suite opened a table,
/// figure or skip shell, so these cases extend the reading coverage rather
/// than duplicate it.
///
/// The pull-quote voice lives here too: the body position and the
/// pull-quote position each read once, in document order.
///
/// The footnote marker journey and the lookup miss-card journey also live
/// here, on the shipped sample and paste paths rather than the fixture.
///
/// Runs against the Debug and Developer only
/// `--debug.article=reader-presentation-fixture` article: one figure with
/// alt text, one wide table with a caption, one code block, one formula and
/// one tracking pixel. The demo article carries no figure alt and no table
/// caption, so these assertions cannot run against it.
///
/// Simulator proxies only: XCUI verifies frames, labels and control state.
/// True VoiceOver rotor order needs a physical iPhone; that leg is marked
/// below and stays open in STATUS.
final class ReaderPresentationJourneyTests: XCTestCase {
    // Mirrors `ReaderPresentationFixture` in the app target (the UITest bundle cannot see
    // app-target types). Change both together.
    private let fixtureTitle = "Reader Presentation Fixture"
    private let fixtureArgument = "--debug.article=reader-presentation-fixture"
    private let figureAlt = "Loss curves over three seeds"
    private let tableCaptionText = "Table 1 — Validation metrics, three seeds."
    private let enlargeLabel = "Enlarge image: Loss curves over three seeds"
    private let codeShellLabel = "Code block · skipped by audio"
    private let formulaShellLabel = "Formula · skipped by audio"

    // MARK: - Caption below the grid, outside the scroll view

    func test_tableCaptionSitsBelowGridOutsideScrollView() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        let app = AppLauncher.launch(extraArguments: [fixtureArgument])
        openFixture(app)

        let grid = app.scrollViews[AccessibilityID.tableScroll]
        XCTAssertTrue(grid.waitForExistence(timeout: Waits.screen), "the table grid did not appear")
        let caption = any(app, id: AccessibilityID.tableCaption)
        scrollIntoView(app, element: caption)
        XCTAssertTrue(caption.exists, "the table caption did not appear")

        XCTAssertGreaterThanOrEqual(
            caption.frame.minY, grid.frame.maxY - 1,
            "caption minY (\(caption.frame.minY)) is above grid maxY (\(grid.frame.maxY))"
        )
        let captionInsideGrid = grid.descendants(matching: .any)[AccessibilityID.tableCaption]
        XCTAssertFalse(captionInsideGrid.exists, "the caption lives inside the scroll view")
        Artefacts.capture(app, name: "ios-reader-presentation-table", in: self)
    }

    // MARK: - VoiceOver/read-order labels

    func test_skipShellsAndPlaceholderExposeSentenceCaseLabels() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        let app = AppLauncher.launch(extraArguments: [fixtureArgument])
        openFixture(app)

        let placeholder = app.buttons[AccessibilityID.figurePlaceholder]
        scrollIntoViewSettled(app, element: placeholder)
        XCTAssertTrue(placeholder.exists, "the figure placeholder button did not appear")
        XCTAssertEqual(placeholder.label, enlargeLabel, "placeholder does not name the alt text")
        // Nudge the page enough to show the whole loaded figure and caption
        // without throwing the figure off the top of the viewport.
        let wash = app.scrollViews[AccessibilityID.readerWash]
        let dragStart = wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        let dragEnd = wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        dragStart.press(
            forDuration: 0.05,
            thenDragTo: dragEnd,
            withVelocity: .slow,
            thenHoldForDuration: 0.4
        )
        Artefacts.capture(app, name: "ios-reader-presentation-figure", in: self)

        let shells = app.descendants(matching: .any).matching(identifier: AccessibilityID.skipShell)
        XCTAssertGreaterThanOrEqual(shells.count, 2, "expected at least the code and formula shells")
        var labels: [String] = []
        for index in 0..<shells.count {
            labels.append(shells.element(boundBy: index).label)
        }
        XCTAssertTrue(labels.contains(codeShellLabel), "code shell label missing in \(labels)")
        XCTAssertTrue(labels.contains(formulaShellLabel), "formula shell label missing in \(labels)")
        for label in labels where !label.isEmpty {
            XCTAssertFalse(label.contains("SKIPPED"), "shell shouts: \(label)")
            let tail = label.dropFirst()
            XCTAssertTrue(
                !tail.contains(where: { $0.isUppercase }),
                "shell is not sentence case: \(label)"
            )
        }
        scrollIntoViewSettled(app, element: shell(app, label: formulaShellLabel))
        Artefacts.capture(app, name: "ios-reader-presentation-shells", in: self)
    }

    func test_documentOrderMatchesVisualOrder() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        let app = AppLauncher.launch(extraArguments: [fixtureArgument])
        openFixture(app)

        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")
        // Back to the top: the fixture opens at the top, but a relaunch
        // restore could leave the offset elsewhere.
        for _ in 0..<5 { wash.swipeDown() }
        Artefacts.capture(app, name: "ios-reader-presentation-document-order", in: self)

        // First-hittable sweep: paging down must surface the blocks in
        // fixture document order: table grid, caption, figure, code,
        // formula. Labels pin the two same-identifier shells apart.
        let grid = app.scrollViews[AccessibilityID.tableScroll]
        let caption = any(app, id: AccessibilityID.tableCaption)
        let placeholder = app.buttons[AccessibilityID.figurePlaceholder]
        let codeShell = shell(app, label: codeShellLabel)
        let formulaShell = shell(app, label: formulaShellLabel)
        let targets = [grid, caption, placeholder, codeShell, formulaShell]
        var firstSeen = Array(repeating: -1, count: targets.count)
        for step in 0..<25 {
            for (index, element) in targets.enumerated() where firstSeen[index] < 0 {
                if element.exists, element.isHittable {
                    firstSeen[index] = step
                }
            }
            if !firstSeen.contains(-1) { break }
            wash.swipeUp()
        }
        XCTAssertFalse(firstSeen.contains(-1), "not every block surfaced: \(firstSeen)")
        XCTAssertEqual(firstSeen, firstSeen.sorted(), "blocks surface out of document order: \(firstSeen)")
    }

    // MARK: - Enlarge dialog: zoom controls and dismiss

    func test_enlargeDialogZoomAndClose() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        let app = AppLauncher.launch(extraArguments: [fixtureArgument])
        openFixture(app)

        let placeholder = app.buttons[AccessibilityID.figurePlaceholder]
        scrollIntoView(app, element: placeholder)
        let caption = any(app, id: AccessibilityID.tableCaption)
        scrollIntoView(app, element: caption)
        let captionBefore = caption.frame
        scrollIntoView(app, element: placeholder)

        JourneySteps.tap(app, placeholder)
        let dialog = any(app, id: AccessibilityID.figureEnlarge)
        XCTAssertTrue(dialog.waitForExistence(timeout: Waits.state), "the enlarge dialog did not open")

        let zoomIn = app.buttons[AccessibilityID.figureZoomIn]
        let zoomOut = app.buttons[AccessibilityID.figureZoomOut]
        let close = app.buttons[AccessibilityID.figureEnlargeClose]
        XCTAssertTrue(zoomIn.waitForExistence(timeout: Waits.state), "zoom-in is missing")
        XCTAssertTrue(zoomOut.waitForExistence(timeout: Waits.state), "zoom-out is missing")
        XCTAssertTrue(close.waitForExistence(timeout: Waits.state), "close is missing")
        XCTAssertEqual(zoomIn.label, "Zoom in")
        XCTAssertEqual(zoomOut.label, "Zoom out")
        XCTAssertEqual(close.label, "Close")
        XCTAssertFalse(zoomOut.isEnabled, "zoom-out starts enabled at minimum zoom")
        Artefacts.capture(app, name: "ios-reader-presentation-enlarge", in: self)

        JourneySteps.tap(app, zoomIn)
        XCTAssertTrue(
            waitForEnabled(zoomOut, enabled: true, timeout: Waits.state),
            "zoom-out stayed disabled after zoom-in"
        )
        JourneySteps.tap(app, zoomOut)
        XCTAssertTrue(
            waitForEnabled(zoomOut, enabled: false, timeout: Waits.state),
            "zoom-out stayed enabled after zooming back to minimum"
        )

        JourneySteps.tap(app, close)
        XCTAssertTrue(
            waitForGone(dialog, timeout: Waits.state),
            "the enlarge dialog did not dismiss"
        )
        scrollIntoView(app, element: caption)
        XCTAssertTrue(caption.exists, "the caption is gone after dismiss")
        XCTAssertLessThan(
            abs(caption.frame.minY - captionBefore.minY), 40,
            "scroll position moved on dismiss (was \(captionBefore.minY), now \(caption.frame.minY))"
        )
        Artefacts.capture(app, name: "ios-reader-presentation-enlarge-dismissed", in: self)
    }

    // MARK: - Tracking pixel draws nothing

    func test_trackingPixelDrawsNothing() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        let app = AppLauncher.launch(extraArguments: [fixtureArgument])
        openFixture(app)

        // The 1x1 beacon is not a block: no placeholder, no caption, no
        // enlarge label, no tap target. Only the real figure offers zoom.
        XCTAssertEqual(
            app.buttons.matching(identifier: AccessibilityID.figurePlaceholder).count,
            1,
            "the tracking pixel offered an enlarge button"
        )
        XCTAssertFalse(
            app.staticTexts["Tracking pixel caption."].exists,
            "the tracking pixel rendered its caption"
        )
        XCTAssertFalse(
            app.buttons["Enlarge image: Tracking pixel"].exists,
            "the tracking pixel carries the enlarge label"
        )
        let beacon = app.descendants(matching: .any)["Tracking pixel"]
        XCTAssertFalse(beacon.exists, "the tracking pixel left an accessibility element")
    }

    // MARK: - Pull quote reads twice

    func test_pullQuoteSpeaksAtItsOwnPosition() throws {
        let doc = ArticleLibrary.demo
        let quote = try XCTUnwrap(doc.plan.blocks.first(where: { $0.kind == .pullQuote }))
        let resolved = quote.resolvedSpokenSentences
        XCTAssertFalse(resolved.isEmpty, "the pull quote is silent")
        let queued = effectiveSpokenSentences(document: doc)
            .filter { $0.blockID == quote.id }
        XCTAssertEqual(
            queued.map(\.sentence.text),
            resolved.map(\.text),
            "the quote enters the queue once, at its own position"
        )
    }

    func test_pullQuoteWashVisitsBothPositionsInOrder() throws {
        let doc = ArticleLibrary.demo
        let index = effectiveSpokenWordNumbering(plan: doc.plan)
        let pullQuoteID = try XCTUnwrap(doc.plan.blocks.first(where: { $0.kind == .pullQuote })?.id)
        // The wash visits the pull-quote position: it has slots.
        XCTAssertNotNil(index.byBlock[pullQuoteID], "wash never visits the pull-quote block")
        // Document order: the pull quote sits after the quote (block 13).
        let order = index.words.map(\.blockID)
        let quotePos = try XCTUnwrap(order.firstIndex(of: 13))
        let pullPos = try XCTUnwrap(order.firstIndex(of: pullQuoteID))
        XCTAssertLessThan(quotePos, pullPos, "pull quote washes out of document order")
        XCTAssertFalse(order.contains(15), "embed must stay silent")
    }

    func test_pullQuoteKeepsHonestCounts() {
        let doc = ArticleLibrary.demo
        XCTAssertGreaterThan(doc.spokenWordCount, 0)
        // Skipped: nav, code, table, figure, math, embed, aside — never the
        // pull quote.
        XCTAssertEqual(doc.skippedRegionCount, 7)
    }

    func test_pullQuoteReadsOnDevice() throws {
        #if os(macOS)
        throw XCTSkip("tap-to-lookup gesture delivery is unreliable under XCUI on macOS; tracked separately")
        #endif
        let app = AppLauncher.launch()
        JourneySteps.openSample(app)

        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")

        // The pull quote renders the quote visual, not the skip shell.
        let shell = JourneySteps.texts(app, id: "PULL QUOTE · SKIPPED BY AUDIO")
        XCTAssertFalse(shell.exists, "pull quote renders the skip shell; it reads where it stands")

        // The quote sits below the fold, so the capture must scroll to the
        // quote text itself. A top-of-article frame proves nothing.
        let quote = blockText(containing: "refuse the attention economy", in: app)
        scrollIntoViewSettled(app, element: quote, dragSpan: 0.35, maxDrags: 60)
        XCTAssertTrue(quote.exists && quote.isHittable, "the pull quote never surfaced")
        Artefacts.capture(app, name: "ios-pullquote-read", in: self)
    }

    // MARK: - Lookup card for a linked word

    func test_linkedWordLookupShowsOpenLinkChip() throws {
        #if os(macOS)
        throw XCTSkip("tap-to-lookup gesture delivery is unreliable under XCUI on macOS; tracked separately")
        #endif
        let app = AppLauncher.launch(extraArguments: [fixtureArgument])
        openFixture(app)

        // The fixture's last block is one linked word per line: susurrus on
        // line one, zxqv on line two. That makes the tap point deterministic:
        // line one sits at 25% of the block height, line two at 75%.
        let block = blockText(containing: "zxqv", in: app)
        scrollIntoView(app, element: block)
        XCTAssertTrue(block.exists && block.isHittable, "the link paragraph never surfaced")

        let hitCard = app.otherElements[AccessibilityID.lookupCard]
        let missCard = app.otherElements[AccessibilityID.missCard]
        let word = JourneySteps.texts(app, id: AccessibilityID.lookupWord)
        let missWord = JourneySteps.texts(app, id: AccessibilityID.missWord)

        block.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.25)).tap()
        XCTAssertTrue(hitCard.waitForExistence(timeout: Waits.state), "the linked hit word opened no card")
        XCTAssertEqual(JourneySteps.displayed(word), "susurrus")
        XCTAssertTrue(
            app.buttons[AccessibilityID.lookupOpenLink].waitForExistence(timeout: Waits.state),
            "the hit card for a linked word has no open-link chip"
        )
        Artefacts.capture(app, name: "ios-lookup-link-hit", in: self)

        JourneySteps.tap(app, app.buttons.matching(NSPredicate(format: "label == %@", "Close")).firstMatch)
        XCTAssertTrue(hitCard.waitForNonExistence(timeout: Waits.state), "the hit card did not close")

        block.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.75)).tap()
        XCTAssertTrue(missCard.waitForExistence(timeout: Waits.state), "the linked miss word opened no card")
        XCTAssertEqual(JourneySteps.displayed(missWord), "zxqv")
        XCTAssertTrue(
            app.buttons[AccessibilityID.lookupOpenLink].waitForExistence(timeout: Waits.state),
            "the miss card for a linked word has no open-link chip"
        )
        Artefacts.capture(app, name: "ios-lookup-link-miss", in: self)
    }

    // MARK: - Physical-device leg (open by design)

    func test_trueVoiceOverRotorOrderNeedsPhysicalDevice() throws {
        throw XCTSkip("true VoiceOver rotor order needs a physical iPhone; the simulator run covers frame/label proxies only")
    }

    // MARK: - Footnote marker (#94)

    /// The footnote marker must be a real control that a pointer reaches, and
    /// the note it opens must close with the keyboard. Both checks run on the
    /// shipped control paths: no debug hook, no accessibility press.
    func test_markerOpensFootnoteAndEscapeClosesIt() {
        let app = AppLauncher.launch()
        JourneySteps.openSample(app)

        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")

        let marker = app.buttons[AccessibilityID.readerFootnoteMarker]
        var hittable = marker.exists && marker.isHittable
        var swipes = 0
        while !hittable && swipes < 20 {
            wash.swipeUp()
            swipes += 1
            hittable = marker.exists && marker.isHittable
        }
        XCTAssertTrue(hittable, "the footnote marker control did not become hittable")

        JourneySteps.tap(app, marker)

        let note = app.descendants(matching: .any)[AccessibilityID.readerFootnote]
        XCTAssertTrue(note.waitForExistence(timeout: Waits.state), "the footnote did not open")
        let close = app.buttons[AccessibilityID.readerFootnoteClose]
        XCTAssertTrue(close.exists, "the footnote has no Close control")

#if os(macOS)
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
#else
        JourneySteps.tap(app, close)
#endif

        XCTAssertTrue(
            note.waitForNonExistence(timeout: Waits.state),
            "Escape did not close the footnote"
        )
        XCTAssertFalse(close.exists, "the Close control outlived the footnote")
    }

    // MARK: - Lookup miss card and decline (extended)

    /// Given a pasted article whose every word is unknown ("zxqv" repeated)
    /// When the reader taps a word in the body
    /// Then the miss card names that word
    /// And tapping Not now closes the card and the reader remains
    ///
    /// Point method: the document is one long paragraph of one repeated token,
    /// so any tap in the paragraph body resolves to the same word. The test
    /// probes up to three horizontal offsets at the paragraph mid-height; the
    /// first tap that lands inside a token (not a space) opens the card.
    func test_missCardAndDecline() throws {
        let app = AppLauncher.launch()

        let open = app.buttons[AccessibilityID.entryOpen]
        XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "entry screen did not appear")

        // One field takes a link or a paragraph; no mode switch.
        let field = app.textViews[AccessibilityID.entryLinkField]
        XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
        JourneySteps.focus(app, field)
        // "zxqv" is word-shaped but in neither the system dictionary (which
        // never answers on iOS) nor the demo pack, so every tap is a miss.
#if os(macOS)
        // This host does not deliver synthesized keystrokes to the app, so
        // drive the same edit through the menu bar, which XCUI reaches with
        // mouse events. Click the field, select all, then paste a paragraph
        // tall enough that the mid-surface tap lands inside it.
        let tall = String(repeating: "zxqv ", count: 200)
        field.click()
        let edit = app.menuBars.menuBarItems["Edit"]
        let selectAll = edit.menuItems["Select All"]
        XCTAssertTrue(selectAll.waitForExistence(timeout: Waits.state), "no Select All menu item")
        selectAll.click()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(tall, forType: .string)
        let paste = edit.menuItems["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: Waits.state), "no Paste menu item")
        paste.click()
        let pasted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "zxqv"),
            object: field
        )
        XCTAssertTrue(
            XCTWaiter().wait(for: [pasted], timeout: Waits.state) == .completed,
            "the paste did not fill the entry field, got: \(JourneySteps.displayedValue(field))"
        )
#else
        // Eighty repetitions wrap a paragraph tall enough to cover the tap.
        field.typeText(String(repeating: "zxqv ", count: 80))
#endif

        JourneySteps.dismissKeyboardIfPresent(app)
        JourneySteps.tap(app, open)

        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(
            title.waitForExistence(timeout: Waits.screen),
            "the pasted article did not open"
        )

        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")

        // macOS exposes the SwiftUI card as a group, iOS as an other element.
        let miss = app.descendants(matching: .any)[AccessibilityID.missCard]
        var opened = false
        for dx in [0.5, 0.35, 0.65] {
            JourneySteps.front(app)
            #if os(macOS)
            wash.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.25)).click()
            #else
            wash.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5)).tap()
            #endif
            if miss.waitForExistence(timeout: Waits.state) {
                opened = true
                break
            }
        }
        XCTAssertTrue(opened, "the miss card did not open")

        let word = JourneySteps.texts(app, id: AccessibilityID.missWord)
        XCTAssertTrue(word.waitForExistence(timeout: Waits.state), "the card does not name the word")
        XCTAssertEqual(JourneySteps.displayed(word), "zxqv")

        let notNow = app.buttons[AccessibilityID.missNotNow]
        XCTAssertTrue(notNow.exists, "the Not now button is missing")
        Artefacts.capture(app, name: "ios-lookup-miss", in: self)
        let pronounce = app.buttons[AccessibilityID.missPronounce]
        XCTAssertTrue(pronounce.exists, "the miss card has no pronounce control")
        JourneySteps.tap(app, pronounce)
        XCTAssertTrue(miss.exists, "pronounce closed the miss card; it must leave the card open")
        JourneySteps.tap(app, notNow)

        XCTAssertTrue(
            miss.waitForNonExistence(timeout: Waits.state),
            "the miss card did not close"
        )
        XCTAssertTrue(
            JourneySteps.texts(app, id: AccessibilityID.readerTitle).exists,
            "the reader did not remain after declining"
        )
        Artefacts.capture(app, name: "ios-miss-declined", in: self)
    }

    // MARK: - Helpers

    /// The fixture is seeded into the store, so it opens from the library row.
    private func openFixture(_ app: XCUIApplication) {
        let library = app.buttons[AccessibilityID.entryLibrary]
        XCTAssertTrue(library.waitForExistence(timeout: Waits.screen), "the entry screen did not appear")
        JourneySteps.tap(app, library)
        let row = JourneySteps.texts(app, id: fixtureTitle)
        XCTAssertTrue(row.waitForExistence(timeout: Waits.screen), "the fixture row is missing")
        JourneySteps.tap(app, row)
        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(title.waitForExistence(timeout: Waits.screen), "the reader did not open")
        XCTAssertEqual(JourneySteps.displayed(title), fixtureTitle, "the reader presentation fixture is not the open article")
    }

    /// Type-agnostic lookup: captions are platform text views, not static
    /// texts, so a typed query would miss them.
    private func any(_ app: XCUIApplication, id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    /// One body block whose text contains the needle. The body blocks are
    /// platform text views, so the query targets that type: the scrolling
    /// wash is a scroll view and can carry the same words in its own label.
    private func blockText(containing needle: String, in app: XCUIApplication) -> XCUIElement {
        app.textViews
            .matching(NSPredicate(
                format: "value CONTAINS[c] %@ OR label CONTAINS[c] %@",
                needle, needle
            ))
            .firstMatch
    }

    /// One skip shell by its accessibility label.
    private func shell(_ app: XCUIApplication, label: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: AccessibilityID.skipShell)
            .matching(NSPredicate(format: "label == %@", label))
            .firstMatch
    }

    /// Pages the outer wash until the element is hittable. The grid caption
    /// and the figure sit below the first fold of the fixture.
    private func scrollIntoView(_ app: XCUIApplication, element: XCUIElement) {
        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")
        for _ in 0..<15 {
            if element.exists, element.isHittable { return }
            wash.swipeUp()
        }
    }

    private func scrollIntoViewSettled(
        _ app: XCUIApplication,
        element: XCUIElement,
        dragSpan: CGFloat = 0.14,
        maxDrags: Int = 15
    ) {
        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")
        let viewport = wash.frame
        let startY = 0.65 + dragSpan / 2
        let endY = 0.65 - dragSpan / 2
        for _ in 0..<maxDrags {
            if element.exists, element.isHittable {
                let frame = element.frame
                if frame.minY >= viewport.minY + 80, frame.maxY <= viewport.maxY - 80 {
                    return
                }
            }
            let start = wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY))
            let end = wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endY))
            start.press(
                forDuration: 0.05,
                thenDragTo: end,
                withVelocity: .slow,
                thenHoldForDuration: 0.4
            )
        }
        XCTFail("could not settle \(element) in the reader viewport")
    }

    private func waitForEnabled(_ element: XCUIElement, enabled: Bool, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == %@", NSNumber(value: enabled)),
            object: element
        )
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    private func waitForGone(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: element
        )
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
