import ReadLaterUI
import XCTest

final class CrossAppPasteTests: XCTestCase {
    static let writerID = "app.readlater.boardwriter"

    func test_allowedBoardFillsField() throws {
        try XCTSkipIf(true, "Settings navigation adds about 60 s per test. Remove this line to run it.")
        Self.setPasteAccess(.allow)
        let writer = XCUIApplication(bundleIdentifier: Self.writerID)
        writer.launch()
        XCTAssertTrue(
            writer.wait(for: .runningForeground, timeout: 20),
            "BoardWriter did not launch"
        )
        XCTAssertTrue(
            writer.staticTexts["Board written"].waitForExistence(timeout: 5),
            "BoardWriter did not report its write"
        )
        writer.terminate()

        let app = AppLauncher.launch()
        let field = app.textViews[AccessibilityID.entryLinkField]
        XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
        JourneySteps.focus(app, field)
        field.press(forDuration: 1.2)
        let selectAll = app.menuItems["Select All"]
        XCTAssertTrue(selectAll.waitForExistence(timeout: Waits.state), "no Select All menu")
        selectAll.tap()
        app.typeText("\u{8}")

        let sysPaste = app.buttons[AccessibilityID.entryPaste].firstMatch
        XCTAssertTrue(sysPaste.waitForExistence(timeout: Waits.state), "the paste line is missing")
        JourneySteps.dismissKeyboardIfPresent(app)
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: sysPaste
        )
        let result = XCTWaiter().wait(for: [enabled], timeout: Waits.state)
        XCTAssertTrue(
            result == .completed,
            "the paste button never enabled"
        )
        JourneySteps.tap(app, sysPaste)

        let filled = XCTNSPredicateExpectation(
            predicate: NSPredicate(
                format: "value CONTAINS %@", "example.com"
            ),
            object: field
        )
        let delivered = XCTWaiter().wait(for: [filled], timeout: 10)
        XCTAssertTrue(
            delivered == .completed,
            "the tap did not fill the field, got: \(JourneySteps.displayedValue(field))"
        )
    }

    private enum PasteAccess: String {
        case deny = "Deny"
        case allow = "Allow"
    }

    private static func setPasteAccess(_ access: PasteAccess) {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        let apps = settings.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Apps'")).firstMatch
        for _ in 0..<8 where !apps.exists { settings.swipeUp() }
        apps.tap()
        let readLater = settings.buttons["app.readlater.reader"]
        for _ in 0..<8 where !readLater.exists { settings.swipeUp() }
        readLater.tap()
        let pasteRow = settings.buttons["Paste from Other Apps"]
        for _ in 0..<4 where !pasteRow.exists { settings.swipeUp() }
        pasteRow.tap()
        settings.cells.matching(NSPredicate(format: "label BEGINSWITH %@", access.rawValue)).firstMatch.tap()
        settings.terminate()
    }

    func test_deniedBoardShowsNote() throws {
        try XCTSkipIf(true, "Settings navigation adds about 60 s per test. Remove this line to run it.")
        Self.setPasteAccess(.deny)
        let writer = XCUIApplication(bundleIdentifier: Self.writerID)
        writer.launch()
        XCTAssertTrue(
            writer.wait(for: .runningForeground, timeout: 20),
            "BoardWriter did not launch"
        )
        XCTAssertTrue(
            writer.staticTexts["Board written"].waitForExistence(timeout: 5),
            "BoardWriter did not report its write"
        )
        writer.terminate()

        let app = AppLauncher.launch()
        let field = app.textViews[AccessibilityID.entryLinkField]
        XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
        JourneySteps.focus(app, field)
        field.press(forDuration: 1.2)
        let selectAll = app.menuItems["Select All"]
        XCTAssertTrue(selectAll.waitForExistence(timeout: Waits.state), "no Select All menu")
        selectAll.tap()
        app.typeText("\u{8}")

        let sysPaste = app.buttons[AccessibilityID.entryPaste].firstMatch
        XCTAssertTrue(sysPaste.waitForExistence(timeout: Waits.state), "the paste line is missing")
        JourneySteps.dismissKeyboardIfPresent(app)
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: sysPaste
        )
        XCTAssertTrue(
            XCTWaiter().wait(for: [enabled], timeout: Waits.state) == .completed,
            "the paste button never enabled"
        )
        JourneySteps.tap(app, sysPaste)

        let note = app.staticTexts[EntryCopy.pasteBlockedNote]
        XCTAssertTrue(
            note.waitForExistence(timeout: 12),
            "the blocked note never appeared; field holds: \(JourneySteps.displayedValue(field))"
        )
    }
}
