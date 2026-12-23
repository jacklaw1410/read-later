import ReadLaterUI
import XCTest

final class EntryExtendedTests: XCTestCase {
    func test_reopenFromLibraryAfterRelaunch() {
        var app = AppLauncher.launch(extraArguments: ["--debug.voice-pace=60000"])
        JourneySteps.openSample(app)
        XCTAssertEqual(
            JourneySteps.displayed(JourneySteps.texts(app, id: AccessibilityID.readerTitle)),
            "The Quiet Power of Slow Reading"
        )

        let play = app.buttons[AccessibilityID.readerPlayPause]
        XCTAssertTrue(play.waitForExistence(timeout: Waits.screen), "the play button is missing")
        JourneySteps.tap(app, play)
        waitForLabel("Pause", on: play, "playback did not start")
        JourneySteps.tap(app, play)
        waitForLabel("Play", on: play, "pause did not land")

        JourneySteps.tap(app, app.buttons[AccessibilityID.readerBack])
        XCTAssertTrue(
            app.buttons[AccessibilityID.entryOpen].waitForExistence(timeout: Waits.screen),
            "back did not return to the entry screen"
        )

        app.terminate()
        app = AppLauncher.launch(extraArguments: ["--debug.reset=none"])

        JourneySteps.openLibraryRow(app, title: "The Quiet Power of Slow Reading")

        let reopened = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(
            reopened.waitForExistence(timeout: Waits.screen),
            "the library row did not reopen the article"
        )
        XCTAssertEqual(JourneySteps.displayed(reopened), "The Quiet Power of Slow Reading")
        Artefacts.capture(app, name: "ios-reopened", in: self)
    }

    func test_rawTextEntry() {
        let app = AppLauncher.launch()

        let open = app.buttons[AccessibilityID.entryOpen]
        XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "entry screen did not appear")

        let field = app.textViews[AccessibilityID.entryLinkField]
        XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
        JourneySteps.focus(app, field)
        JourneySteps.clearField(field, in: app)
        field.typeText("S")
        field.typeText("low readers keep the whole field")

        JourneySteps.dismissKeyboardIfPresent(app)
        let openAgain = app.buttons[AccessibilityID.entryOpen]
        JourneySteps.tap(app, openAgain)

        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(
            title.waitForExistence(timeout: Waits.screen),
            "the pasted article did not open"
        )
        XCTAssertEqual(JourneySteps.displayed(title), "Slow readers keep the whole field")
        Artefacts.capture(app, name: "ios-raw", in: self)
    }

    func test_pasteButtonFillsField() throws {
#if os(iOS)
        throw XCTSkip("iOS 27 edit menu no longer exposes Select All as a MenuItem; see #133")
#endif
        let app = AppLauncher.launch()

        let field = app.textViews[AccessibilityID.entryLinkField]
        XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
        JourneySteps.focus(app, field)
        cut(field, in: app)

        let line = app.buttons[AccessibilityID.entryPaste].firstMatch
        XCTAssertTrue(
            line.waitForExistence(timeout: Waits.state),
            "the paste line is missing on the empty field"
        )
        XCTAssertEqual(JourneySteps.displayed(line), EntryCopy.pasteFromClipboard)

        JourneySteps.dismissKeyboardIfPresent(app)
        let sysPaste = app.buttons[AccessibilityID.entryPaste].firstMatch
        XCTAssertTrue(sysPaste.waitForExistence(timeout: Waits.state), "no paste button")
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: sysPaste
        )
        XCTAssertTrue(
            XCTWaiter().wait(for: [enabled], timeout: Waits.state) == .completed,
            "the paste button never enabled with a link on the board"
        )
        JourneySteps.tap(app, sysPaste)
        XCTAssertTrue(
            JourneySteps.displayedValue(field).contains("theatlantic"),
            "the tap did not fill the field, got: \(JourneySteps.displayedValue(field))"
        )
        XCTAssertFalse(
            app.buttons[AccessibilityID.entryPaste].firstMatch
                .waitForExistence(timeout: 2),
            "the paste line stayed after the field filled"
        )
    }

    private func cut(_ field: XCUIElement, in app: XCUIApplication) {
        #if os(macOS)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeKey("x", modifierFlags: .command)
        #else
        JourneySteps.focus(app, field)
        JourneySteps.selectAll(in: app)
        let cut = app.menuItems["Cut"]
        XCTAssertTrue(cut.waitForExistence(timeout: Waits.state), "no Cut menu over the selection")
        cut.tap()
        #endif
    }

    private func waitForLabel(
        _ expected: String,
        on element: XCUIElement,
        _ message: String
    ) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", expected),
            object: element
        )
        let result = XCTWaiter().wait(for: [expectation], timeout: Waits.state)
        XCTAssertTrue(result == .completed, message)
    }
}
