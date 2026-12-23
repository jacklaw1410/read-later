import ReadLaterUI
import XCTest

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

    func test_refusedOpenShowsErrorWithoutLoadline() {
        let app = AppLauncher.launch()

        let field = app.textViews[AccessibilityID.entryLinkField]
        XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
        JourneySteps.clearField(field, in: app)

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
    }

    func test_keyboardLeavesChromePinned() {
        let app = AppLauncher.launch()

        let field = app.textViews[AccessibilityID.entryLinkField]
        XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
        let library = app.buttons[AccessibilityID.entryLibrary]
        let settings = app.buttons[AccessibilityID.entrySettings]
        XCTAssertTrue(library.waitForExistence(timeout: Waits.state), "the Library chrome did not appear")
        XCTAssertTrue(settings.waitForExistence(timeout: Waits.state), "the Settings chrome did not appear")
        let libraryY = library.frame.minY
        let settingsY = settings.frame.minY

#if os(iOS)
        JourneySteps.focus(app, field)
#else
        field.click()
#endif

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

        XCTAssertEqual(library.frame.minY, libraryY, accuracy: 1, "Library chrome moved when the field took focus")
        XCTAssertEqual(settings.frame.minY, settingsY, accuracy: 1, "Settings chrome moved when the field took focus")

#if os(iOS)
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

        let open = app.buttons[AccessibilityID.entryOpen]
        XCTAssertTrue(open.waitForExistence(timeout: Waits.state), "the Open button did not appear")
        var attempts = 0
        while !open.isHittable && attempts < 3 {
            field.swipeUp()
            attempts += 1
        }
        XCTAssertTrue(open.isHittable, "Open is not reachable with the keyboard up")

        Artefacts.capture(app, name: "ios-entry-keyboard-focused", in: self)
        JourneySteps.dismissKeyboardIfPresent(app)
#endif
    }
}
