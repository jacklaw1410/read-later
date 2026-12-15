import ReadLaterUI
import XCTest

/// Feature: Entry
/// Ticket: [e2e] Open the sample article from the entry screen
///
/// Scenario: First run opens the sample article
///   Given the app starts with no saved state
///   And the entry screen is showing
///   And the link field holds the sample link
///   When I tap "Open in Read Later"
///   Then the sample article is showing
final class EntryTests: XCTestCase {
    func test_firstRunOpensTheSampleArticle() {
        let app = AppLauncher.launch()

        let open = app.buttons[AccessibilityID.entryOpen]
        XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "entry screen did not appear")
        XCTAssertTrue(
            app.textViews[AccessibilityID.entryLinkField].exists,
            "the link field is missing"
        )
        JourneySteps.tap(app, open)

        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(title.waitForExistence(timeout: Waits.screen), "the article did not open")
        XCTAssertEqual(JourneySteps.displayed(title), "The Quiet Power of Slow Reading")
        Artefacts.capture(app, name: "ios-article", in: self)
    }

    /// Scenario: Leaving at once still keeps the article
    ///   Given the entry screen is showing
    ///   When I open the sample article
    ///   And I go back before playing a word
    ///   Then the library lists it
    ///
    /// The save runs on the writer queue, so the open returns before the row
    /// lands. The row must still be there when the reader is left at once.
    func test_immediateBackStillListsTheArticle() {
        let app = AppLauncher.launch()

        JourneySteps.openSample(app)
        JourneySteps.tap(app, app.buttons[AccessibilityID.readerBack])
        XCTAssertTrue(
            app.buttons[AccessibilityID.entryOpen].waitForExistence(timeout: Waits.screen),
            "exit did not return to entry"
        )

        JourneySteps.tap(app, app.buttons[AccessibilityID.entryLibrary])
        let row = JourneySteps.texts(app, id: ArticleLibrary.title)
        XCTAssertTrue(
            row.waitForExistence(timeout: Waits.state),
            "an immediate back lost the library row"
        )
    }

    /// Scenario: A refused Open shows no loadline (#193 E2)
    ///   Given the entry field is empty
    ///   When the reader taps Open
    ///   Then the error box shows
    ///   And no Fetch / Clean / Ready step is rendered
    func test_refusedOpenShowsErrorWithoutLoadline() {
        let app = AppLauncher.launch()

        let field = app.textViews[AccessibilityID.entryLinkField]
        XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
        clearField(field, in: app)

        let open = app.buttons[AccessibilityID.entryOpen]
        JourneySteps.tap(app, open)

        let error = app.descendants(matching: .any)[AccessibilityID.entryError]
        XCTAssertTrue(
            error.waitForExistence(timeout: Waits.state),
            "a refused Open showed no error"
        )
        XCTAssertFalse(
            app.descendants(matching: .any)[AccessibilityID.entryLoadline].exists,
            "the loadline stayed rendered above the error"
        )
        for step in [
            AccessibilityID.entryStepFetch,
            AccessibilityID.entryStepClean,
            AccessibilityID.entryStepReady,
        ] {
            XCTAssertFalse(
                app.descendants(matching: .any)[step].exists,
                "loadline step \(step) rendered after a refused Open"
            )
        }
    }

    /// Scenario: The keyboard leaves the chrome pinned (#193 E1)
    ///   Given the entry screen is showing with the keyboard down
    ///   When the reader focuses the link field
    ///   Then Library / Settings stay below the status bar, unmoved
    ///   And the focused field sits above the keyboard
    func test_keyboardLeavesChromePinned() throws {
#if os(iOS)
        let app = AppLauncher.launch()

        let field = app.textViews[AccessibilityID.entryLinkField]
        XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
        let library = app.buttons[AccessibilityID.entryLibrary]
        let settings = app.buttons[AccessibilityID.entrySettings]
        XCTAssertTrue(library.waitForExistence(timeout: Waits.state), "the Library chrome did not appear")
        XCTAssertTrue(settings.waitForExistence(timeout: Waits.state), "the Settings chrome did not appear")
        let libraryY = library.frame.minY
        let settingsY = settings.frame.minY

        JourneySteps.focus(app, field)

        // Let keyboard avoidance settle, then compare chrome frames.
        let deadline = Date().addingTimeInterval(Waits.state)
        var settledY = library.frame.minY
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            let y = library.frame.minY
            if abs(y - settledY) < 0.5 {
                settledY = y
                break
            }
            settledY = y
        }

        XCTAssertEqual(library.frame.minY, libraryY, accuracy: 1, "Library chrome moved when the keyboard rose")
        XCTAssertEqual(settings.frame.minY, settingsY, accuracy: 1, "Settings chrome moved when the keyboard rose")

        let statusBar = app.statusBars.firstMatch
        if statusBar.exists {
            XCTAssertGreaterThanOrEqual(
                library.frame.minY, statusBar.frame.maxY - 1,
                "Library chrome sits under the status bar with the keyboard up"
            )
        }

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.exists, "the software keyboard did not appear")
        XCTAssertLessThanOrEqual(
            field.frame.maxY, keyboard.frame.minY + 1,
            "the focused field is covered by the keyboard"
        )

        Artefacts.capture(app, name: "ios-entry-keyboard-focused", in: self)
        JourneySteps.dismissKeyboardIfPresent(app)
#else
        throw XCTSkip("software keyboard avoidance is iOS-only; no keyboard on macOS")
#endif
    }

    /// Empties the prefilled field: select all, then delete.
    private func clearField(_ field: XCUIElement, in app: XCUIApplication) {
        #if os(macOS)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
        #else
        JourneySteps.focus(app, field)
        field.press(forDuration: 1.2)
        let selectAll = app.menuItems["Select All"]
        XCTAssertTrue(
            selectAll.waitForExistence(timeout: Waits.state),
            "no Select All menu over the field"
        )
        selectAll.tap()
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        #endif
    }
}
