import ReadLaterUI
import XCTest
#if os(macOS)
import AppKit
#endif

final class ReaderPresentationJourneyTests: XCTestCase {
    private let fixtureTitle = "Reader Presentation Fixture"
    private let fixtureArgument = "--debug.article=reader-presentation-fixture"
    private let figureAlt = "Loss curves over three seeds"
    private let tableCaptionText = "Table 1 — Validation metrics, three seeds."
    private let enlargeLabel = "Enlarge image: Loss curves over three seeds"
    private let codeShellLabel = "Code block · skipped by audio"
    private let formulaShellLabel = "Formula · skipped by audio"

    func test_tableCaptionSitsBelowGridOutsideScrollView() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            XCTContext.runActivity(named: "Scenario: Table caption sits below the grid outside the scroll view") { _ in
                let app = AppLauncher.launch(extraArguments: [fixtureArgument])
                let grid = app.scrollViews[AccessibilityID.tableScroll]
                let caption = any(app, id: AccessibilityID.tableCaption)
                XCTContext.runActivity(named: "Given the reader presentation fixture is showing") { _ in
                    openFixture(app)

                    XCTAssertTrue(grid.waitForExistence(timeout: Waits.screen), "the table grid did not appear")
                }
                XCTContext.runActivity(named: "When the table caption is scrolled into view") { _ in
                    scrollIntoView(app, element: caption)
                    XCTAssertTrue(caption.exists, "the table caption did not appear")
                }
                XCTContext.runActivity(named: "Then the caption sits below the grid and outside the scroll view") { _ in
                    XCTAssertGreaterThanOrEqual(
                        caption.frame.minY, grid.frame.maxY - 1,
                        "caption minY (\(caption.frame.minY)) is above grid maxY (\(grid.frame.maxY))"
                    )
                    let captionInsideGrid = grid.descendants(matching: .any)[AccessibilityID.tableCaption]
                    XCTAssertFalse(captionInsideGrid.exists, "the caption lives inside the scroll view")
                    Artefacts.capture(app, name: "ios-reader-presentation-table", in: self)
                }
            }
        }
    }

    func test_skipShellsAndPlaceholderExposeSentenceCaseLabels() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            XCTContext.runActivity(named: "Scenario: Skip shells and figure placeholder expose sentence-case labels") { _ in
                let app = AppLauncher.launch(extraArguments: [fixtureArgument])
                XCTContext.runActivity(named: "Given the reader presentation fixture is showing") { _ in
                    openFixture(app)
                }
                XCTContext.runActivity(named: "When the figure placeholder is revealed") { _ in
                    let placeholder = app.buttons[AccessibilityID.figurePlaceholder]
                    scrollIntoView(app, element: placeholder)
                    XCTAssertTrue(placeholder.exists, "the figure placeholder button did not appear")
                    XCTAssertEqual(placeholder.label, enlargeLabel, "placeholder does not name the alt text")
                    let wash = app.scrollViews[AccessibilityID.readerWash]
                    let dragStart = wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                    let dragEnd = wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
                    dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)
                    Artefacts.capture(app, name: "ios-reader-presentation-figure", in: self)
                }
                XCTContext.runActivity(named: "Then the skip shells expose sentence-case labels") { _ in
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
                    scrollIntoView(app, element: shell(app, label: formulaShellLabel))
                    Artefacts.capture(app, name: "ios-reader-presentation-shells", in: self)
                }
            }
        }
    }

    func test_documentOrderMatchesVisualOrder() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            XCTContext.runActivity(named: "Scenario: Document order matches visual order") { _ in
                let app = AppLauncher.launch(extraArguments: [fixtureArgument])
                let wash = app.scrollViews[AccessibilityID.readerWash]
                XCTContext.runActivity(named: "Given the reader presentation fixture is showing") { _ in
                    openFixture(app)
                }
                XCTContext.runActivity(named: "When the reader scrolls from the top of the article") { _ in
                    XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")
                    for _ in 0..<5 { wash.swipeDown() }
                    Artefacts.capture(app, name: "ios-reader-presentation-document-order", in: self)
                }
                XCTContext.runActivity(named: "Then the blocks surface in document order") { _ in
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
            }
        }
    }

    func test_enlargeDialogZoomAndClose() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            XCTContext.runActivity(named: "Scenario: Enlarge dialog zooms and closes without moving the page") { _ in
                let app = AppLauncher.launch(extraArguments: [fixtureArgument])
                let placeholder = app.buttons[AccessibilityID.figurePlaceholder]
                let caption = any(app, id: AccessibilityID.tableCaption)
                let dialog = any(app, id: AccessibilityID.figureEnlarge)
                let zoomIn = app.buttons[AccessibilityID.figureZoomIn]
                let zoomOut = app.buttons[AccessibilityID.figureZoomOut]
                let close = app.buttons[AccessibilityID.figureEnlargeClose]
                var captionBefore = CGRect.zero
                XCTContext.runActivity(named: "Given the figure placeholder and table caption are ready") { _ in
                    openFixture(app)

                    scrollIntoView(app, element: placeholder)
                    scrollIntoView(app, element: caption)
                    captionBefore = caption.frame
                    scrollIntoView(app, element: placeholder)
                }
                XCTContext.runActivity(named: "When I open the enlarge dialog and zoom") { _ in
                    JourneySteps.tap(app, placeholder)
                    XCTAssertTrue(dialog.waitForExistence(timeout: Waits.state), "the enlarge dialog did not open")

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
                }
                XCTContext.runActivity(named: "Then closing the dialog leaves the page in place") { _ in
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
            }
        }
    }

    func test_trackingPixelDrawsNothing() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            XCTContext.runActivity(named: "Scenario: Tracking pixel draws nothing") { _ in
                let app = AppLauncher.launch(extraArguments: [fixtureArgument])
                XCTContext.runActivity(named: "Given the reader presentation fixture is showing") { _ in
                    openFixture(app)
                }
                XCTContext.runActivity(named: "Then the tracking pixel draws nothing") { _ in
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
            }
        }
    }

    func test_pullQuoteSpeaksAtItsOwnPosition() throws {
        try XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            try XCTContext.runActivity(named: "Scenario: Pull quote speaks at its own position") { _ in
                let doc = ArticleLibrary.demo
                let quote = try XCTUnwrap(doc.plan.blocks.first(where: { $0.kind == .pullQuote }))
                let resolved = quote.resolvedSpokenSentences
                let queued = effectiveSpokenSentences(document: doc)
                    .filter { $0.blockID == quote.id }
                XCTContext.runActivity(named: "Given the demo article has a pull quote") { _ in
                }
                XCTContext.runActivity(named: "When the pull quote is resolved") { _ in
                    XCTAssertFalse(resolved.isEmpty, "the pull quote is silent")
                }
                XCTContext.runActivity(named: "Then the quote enters the queue once, at its own position") { _ in
                    XCTAssertEqual(
                        queued.map(\.sentence.text),
                        resolved.map(\.text),
                        "the quote enters the queue once, at its own position"
                    )
                }
            }
        }
    }

    func test_pullQuoteWashVisitsBothPositionsInOrder() throws {
        try XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            try XCTContext.runActivity(named: "Scenario: Pull quote wash visits both positions in order") { _ in
                let doc = ArticleLibrary.demo
                let index = effectiveSpokenWordNumbering(plan: doc.plan)
                let pullQuoteID = try XCTUnwrap(doc.plan.blocks.first(where: { $0.kind == .pullQuote })?.id)
                let order = index.words.map(\.blockID)
                let quotePos = try XCTUnwrap(order.firstIndex(of: 13))
                let pullPos = try XCTUnwrap(order.firstIndex(of: pullQuoteID))
                XCTContext.runActivity(named: "Given the demo article's pull quote block is numbered") { _ in
                    XCTAssertNotNil(index.byBlock[pullQuoteID], "wash never visits the pull-quote block")
                }
                XCTContext.runActivity(named: "When the wash order is collected") { _ in
                }
                XCTContext.runActivity(named: "Then the pull quote washes in document order") { _ in
                    XCTAssertLessThan(quotePos, pullPos, "pull quote washes out of document order")
                }
                XCTContext.runActivity(named: "And embed stays silent") { _ in
                    XCTAssertFalse(order.contains(15), "embed must stay silent")
                }
            }
        }
    }

    func test_pullQuoteKeepsHonestCounts() {
        XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            XCTContext.runActivity(named: "Scenario: Pull quote keeps honest counts") { _ in
                let doc = ArticleLibrary.demo
                XCTContext.runActivity(named: "Given the demo article is loaded") { _ in
                }
                XCTContext.runActivity(named: "Then the spoken word count is positive") { _ in
                    XCTAssertGreaterThan(doc.spokenWordCount, 0)
                }
                XCTContext.runActivity(named: "And the skipped region count stays honest") { _ in
                    XCTAssertEqual(doc.skippedRegionCount, 7)
                }
            }
        }
    }

    func test_pullQuoteReadsOnDevice() throws {
        #if os(macOS)
        throw XCTSkip("tap-to-lookup gesture delivery is unreliable under XCUI on macOS; tracked separately")
        #endif
        XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            XCTContext.runActivity(named: "Scenario: Pull quote reads on device") { _ in
                let app = AppLauncher.launch()
                let wash = app.scrollViews[AccessibilityID.readerWash]
                let shell = JourneySteps.texts(app, id: "PULL QUOTE · SKIPPED BY AUDIO")
                let quote = blockText(containing: "refuse the attention economy", in: app)
                XCTContext.runActivity(named: "Given the sample article is open") { _ in
                    JourneySteps.openSample(app)

                    XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")
                }
                XCTContext.runActivity(named: "When the reader reaches the pull quote in the body") { _ in
                    XCTAssertFalse(shell.exists, "pull quote renders the skip shell; it reads where it stands")

                    scrollIntoView(app, element: quote)
                }
                XCTContext.runActivity(named: "Then the pull quote reads where it stands") { _ in
                    XCTAssertTrue(quote.exists && quote.isHittable, "the pull quote never surfaced")
                    Artefacts.capture(app, name: "ios-pullquote-read", in: self)
                }
            }
        }
    }

    func test_linkedWordLookupShowsOpenLinkChip() throws {
        #if os(macOS)
        throw XCTSkip("tap-to-lookup gesture delivery is unreliable under XCUI on macOS; tracked separately")
        #endif
        XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            XCTContext.runActivity(named: "Scenario: Linked-word lookup shows the open-link chip") { _ in
                let app = AppLauncher.launch(extraArguments: [fixtureArgument])
                let block = blockText(containing: "zxqv", in: app)
                let hitCard = app.otherElements[AccessibilityID.lookupCard]
                let missCard = app.otherElements[AccessibilityID.missCard]
                let word = JourneySteps.texts(app, id: AccessibilityID.lookupWord)
                let missWord = JourneySteps.texts(app, id: AccessibilityID.missWord)
                XCTContext.runActivity(named: "Given the reader presentation fixture is showing") { _ in
                    openFixture(app)
                }
                XCTContext.runActivity(named: "When I tap the linked hit word in the block") { _ in
                    scrollIntoView(app, element: block)
                    XCTAssertTrue(block.exists && block.isHittable, "the link paragraph never surfaced")


                    block.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.25)).tap()
                }
                XCTContext.runActivity(named: "Then the hit card names its word and shows an open-link chip") { _ in
                    XCTAssertTrue(hitCard.waitForExistence(timeout: Waits.state), "the linked hit word opened no card")
                    XCTAssertEqual(JourneySteps.displayed(word), "susurrus")
                    XCTAssertTrue(
                        app.buttons[AccessibilityID.lookupOpenLink].waitForExistence(timeout: Waits.state),
                        "the hit card for a linked word has no open-link chip"
                    )
                    Artefacts.capture(app, name: "ios-lookup-link-hit", in: self)
                }
                XCTContext.runActivity(named: "When I close it and tap the linked miss word") { _ in
                    JourneySteps.tap(app, app.buttons.matching(NSPredicate(format: "label == %@", "Close")).firstMatch)
                    XCTAssertTrue(hitCard.waitForNonExistence(timeout: Waits.state), "the hit card did not close")

                    block.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.75)).tap()
                }
                XCTContext.runActivity(named: "Then the miss card names its word and shows an open-link chip") { _ in
                    XCTAssertTrue(missCard.waitForExistence(timeout: Waits.state), "the linked miss word opened no card")
                    XCTAssertEqual(JourneySteps.displayed(missWord), "zxqv")
                    XCTAssertTrue(
                        app.buttons[AccessibilityID.lookupOpenLink].waitForExistence(timeout: Waits.state),
                        "the miss card for a linked word has no open-link chip"
                    )
                    Artefacts.capture(app, name: "ios-lookup-link-miss", in: self)
                }
            }
        }
    }

    func test_trueVoiceOverRotorOrderNeedsPhysicalDevice() throws {
        try XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            try XCTContext.runActivity(named: "Scenario: True VoiceOver rotor order needs a physical device") { _ in
                throw XCTSkip("true VoiceOver rotor order needs a physical iPhone; the simulator run covers frame/label proxies only")
            }
        }
    }

    func test_markerOpensFootnoteAndEscapeClosesIt() {
        XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            XCTContext.runActivity(named: "Scenario: Footnote marker opens and Escape closes it") { _ in
                let app = AppLauncher.launch()
                let wash = app.scrollViews[AccessibilityID.readerWash]
                let marker = app.buttons[AccessibilityID.readerFootnoteMarker]
                let note = app.descendants(matching: .any)[AccessibilityID.readerFootnote]
                let close = app.buttons[AccessibilityID.readerFootnoteClose]
                XCTContext.runActivity(named: "Given the sample article is open") { _ in
                    JourneySteps.openSample(app)

                    XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")
                }
                XCTContext.runActivity(named: "When I scroll the footnote marker into view") { _ in
                    var hittable = marker.exists && marker.isHittable
                    var swipes = 0
                    while !hittable && swipes < 20 {
                        wash.swipeUp()
                        swipes += 1
                        hittable = marker.exists && marker.isHittable
                    }
                    XCTAssertTrue(hittable, "the footnote marker control did not become hittable")
                }
                XCTContext.runActivity(named: "And I tap the footnote marker") { _ in
                    JourneySteps.tap(app, marker)
                }
                XCTContext.runActivity(named: "Then the footnote opens with a Close control") { _ in
                    XCTAssertTrue(note.waitForExistence(timeout: Waits.state), "the footnote did not open")
                    XCTAssertTrue(close.exists, "the footnote has no Close control")
                }
                XCTContext.runActivity(named: "When I dismiss the footnote") { _ in
            #if os(macOS)
                    app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
            #else
                    JourneySteps.tap(app, close)
            #endif
                }
                XCTContext.runActivity(named: "Then the footnote closes") { _ in
                    XCTAssertTrue(
                        note.waitForNonExistence(timeout: Waits.state),
                        "Escape did not close the footnote"
                    )
                    XCTAssertFalse(close.exists, "the Close control outlived the footnote")
                }
            }
        }
    }

    func test_missCardAndDecline() throws {
        XCTContext.runActivity(named: "Feature: Fidelity — reader presentation.") { _ in
            XCTContext.runActivity(named: "Scenario: Miss card names the word and Not now closes it") { _ in
                let app = AppLauncher.launch()
                let open = app.buttons[AccessibilityID.entryOpen]
                let field = app.textViews[AccessibilityID.entryLinkField]
                let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
                let wash = app.scrollViews[AccessibilityID.readerWash]
                let miss = app.descendants(matching: .any)[AccessibilityID.missCard]
                let notNow = app.buttons[AccessibilityID.missNotNow]
                XCTContext.runActivity(named: "Given a pasted article whose every word is unknown (\"zxqv\" repeated)") { _ in
                    XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "entry screen did not appear")

                    XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
                    JourneySteps.focus(app, field)
            #if os(macOS)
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
                    field.typeText(String(repeating: "zxqv ", count: 80))
            #endif

                    JourneySteps.dismissKeyboardIfPresent(app)
                    JourneySteps.tap(app, open)

                    XCTAssertTrue(
                        title.waitForExistence(timeout: Waits.screen),
                        "the pasted article did not open"
                    )
                }
                XCTContext.runActivity(named: "When the reader taps a word in the body") { _ in
                    XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")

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
                }
                XCTContext.runActivity(named: "Then the miss card names that word") { _ in
                    let word = JourneySteps.texts(app, id: AccessibilityID.missWord)
                    XCTAssertTrue(word.waitForExistence(timeout: Waits.state), "the card does not name the word")
                    XCTAssertEqual(JourneySteps.displayed(word), "zxqv")

                    XCTAssertTrue(notNow.exists, "the Not now button is missing")
                    Artefacts.capture(app, name: "ios-lookup-miss", in: self)
                    let pronounce = app.buttons[AccessibilityID.missPronounce]
                    XCTAssertTrue(pronounce.exists, "the miss card has no pronounce control")
                    JourneySteps.tap(app, pronounce)
                    XCTAssertTrue(miss.exists, "pronounce closed the miss card; it must leave the card open")
                }
                XCTContext.runActivity(named: "And tapping Not now closes the card and the reader remains") { _ in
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
            }
        }
    }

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

    private func any(_ app: XCUIApplication, id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    private func blockText(containing needle: String, in app: XCUIApplication) -> XCUIElement {
        app.textViews
            .matching(NSPredicate(
                format: "value CONTAINS[c] %@ OR label CONTAINS[c] %@",
                needle, needle
            ))
            .firstMatch
    }

    private func shell(_ app: XCUIApplication, label: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: AccessibilityID.skipShell)
            .matching(NSPredicate(format: "label == %@", label))
            .firstMatch
    }

    private func scrollIntoView(_ app: XCUIApplication, element: XCUIElement) {
        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")
        for _ in 0..<15 {
            if element.exists, element.isHittable { return }
            wash.swipeUp()
        }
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
