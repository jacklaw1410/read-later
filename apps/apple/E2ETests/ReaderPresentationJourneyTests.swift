import ReadLaterUI
import XCTest

/// Feature: Fidelity — reader presentation.
///
/// Extends the reading journeys for the revamped inline blocks: table
/// captions below the scrollable grid, alt-named figure placeholders, the
/// fixed-height enlarge dialog, calm sentence-case skip shells, and an
/// inert tracking pixel. No earlier E2E suite opened a table, figure or
/// skip shell, so these cases extend the reading coverage rather than
/// duplicate it.
///
/// Runs against the DEBUG-only `--debug.reader-presentation-fixture`
/// article: one figure with alt text, one wide table with a caption, one
/// code block and one formula. The demo article carries no figure alt and
/// no table caption, so these assertions cannot run against it.
///
/// Simulator proxies only: XCUI verifies frames, labels and control state.
/// True VoiceOver rotor order needs a physical iPhone; that leg is marked
/// below and stays open in STATUS.
final class ReaderPresentationJourneyTests: XCTestCase {
    // Mirrors `ReaderPresentationFixture` in the app target (the UITest bundle cannot see
    // app-target types). Change both together.
    private let fixtureTitle = "Reader Presentation Fixture"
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
        let app = AppLauncher.launch(extraArguments: ["--debug.reader-presentation-fixture"])
        assertFixtureOpen(app)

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
        let app = AppLauncher.launch(extraArguments: ["--debug.reader-presentation-fixture"])
        assertFixtureOpen(app)

        let placeholder = app.buttons[AccessibilityID.figurePlaceholder]
        scrollIntoView(app, element: placeholder)
        XCTAssertTrue(placeholder.exists, "the figure placeholder button did not appear")
        XCTAssertEqual(placeholder.label, enlargeLabel, "placeholder does not name the alt text")
        // Nudge the page enough to show the whole loaded figure and caption
        // without throwing the figure off the top of the viewport.
        let wash = app.scrollViews[AccessibilityID.readerWash]
        let dragStart = wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        let dragEnd = wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)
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
        scrollIntoView(app, element: shell(app, label: formulaShellLabel))
        Artefacts.capture(app, name: "ios-reader-presentation-shells", in: self)
    }

    func test_documentOrderMatchesVisualOrder() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        let app = AppLauncher.launch(extraArguments: ["--debug.reader-presentation-fixture"])
        assertFixtureOpen(app)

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
        let app = AppLauncher.launch(extraArguments: ["--debug.reader-presentation-fixture"])
        assertFixtureOpen(app)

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

    // MARK: - Pixel hint: no fetch, no enlarge

    func test_pixelHintFigureStaysInert() throws {
        #if os(macOS)
        throw XCTSkip("reader presentation revamp journeys run on the iOS simulator; macOS tracked separately")
        #endif
        let app = AppLauncher.launch(extraArguments: ["--debug.reader-presentation-fixture"])
        assertFixtureOpen(app)

        // The normal figure is the only enlarge button. The 1x1 tracking
        // figure renders its calm placeholder and offers no zoom.
        let pixel = app.descendants(matching: .any)["Tracking pixel"]
        scrollIntoView(app, element: pixel)
        XCTAssertTrue(pixel.exists, "the pixel-hint figure did not render")
        XCTAssertEqual(
            app.buttons.matching(identifier: AccessibilityID.figurePlaceholder).count,
            1,
            "the pixel-hint figure offered an enlarge button"
        )
        XCTAssertFalse(
            app.buttons["Enlarge image: Tracking pixel"].exists,
            "the pixel-hint figure carries the enlarge label"
        )
        Artefacts.capture(app, name: "ios-reader-presentation-pixel", in: self)
    }

    // MARK: - Physical-device leg (open by design)

    func test_trueVoiceOverRotorOrderNeedsPhysicalDevice() throws {
        throw XCTSkip("true VoiceOver rotor order needs a physical iPhone; the simulator run covers frame/label proxies only")
    }

    // MARK: - Helpers

    /// The fixture opens itself at launch; the entry screen never appears.
    private func assertFixtureOpen(_ app: XCUIApplication) {
        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(title.waitForExistence(timeout: Waits.screen), "the reader did not open")
        XCTAssertEqual(JourneySteps.displayed(title), fixtureTitle, "the reader presentation fixture is not the open article")
    }

    /// Type-agnostic lookup: captions are platform text views, not static
    /// texts, so a typed query would miss them.
    private func any(_ app: XCUIApplication, id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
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
