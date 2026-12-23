import ReadLaterUI
import XCTest
#if os(macOS)
import AppKit
#endif

enum JourneySteps {
    static func openSample(_ app: XCUIApplication) {
        let open = app.buttons[AccessibilityID.entryOpen]
        XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "entry screen did not appear")
        tap(app, open)
        #if os(macOS)
        if open.waitForExistence(timeout: 3) {
            JourneySteps.tap(app, open)
        }
        #endif
        XCTAssertTrue(
            JourneySteps.texts(app, id: AccessibilityID.readerTitle).waitForExistence(timeout: Waits.screen),
            "the article did not open"
        )
    }

    static func texts(_ app: XCUIApplication, id: String) -> XCUIElement {
        #if os(macOS)
        app.descendants(matching: .any)[id]
        #else
        app.staticTexts[id]
        #endif
    }

    static func displayed(_ element: XCUIElement) -> String {
        if !element.label.isEmpty { return element.label }
        return (element.value as? String) ?? ""
    }

    static func displayedValue(_ element: XCUIElement) -> String {
        (element.value as? String) ?? ""
    }

    static func tap(_ app: XCUIApplication, _ element: XCUIElement) {
        front(app)
        XCTAssertTrue(
            element.waitForExistence(timeout: Waits.state),
            "the tap target did not exist: \(element)"
        )
        let deadline = Date().addingTimeInterval(Waits.state)
        while Date() < deadline && (!element.isHittable || !element.isEnabled) {
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertTrue(element.isEnabled, "the tap target stayed disabled: \(element)")
        tapOnce(element)
    }

    static func focus(_ app: XCUIApplication, _ field: XCUIElement) {
        #if os(iOS)
        for _ in 0..<3 {
            tap(app, field)
            if app.keyboards.firstMatch.waitForExistence(timeout: Waits.state) {
                return
            }
        }
        XCTFail("the keyboard did not focus \(field) after 3 taps")
        #else
        tap(app, field)
        #endif
    }

    private static func tapOnce(_ element: XCUIElement) {
        #if os(macOS)
        let deadline = Date().addingTimeInterval(Waits.state)
        while Date() < deadline && !element.isHittable {
            Thread.sleep(forTimeInterval: 0.25)
        }
        if element.isHittable {
            element.click()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }
        #else
        if element.isHittable {
            element.tap()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        #endif
    }

    static func front(_ app: XCUIApplication) {
        #if os(macOS)
        let appURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("ReadLater.app", isDirectory: true)
            .standardizedFileURL
        for _ in 0..<10 {
            if NSWorkspace.shared.frontmostApplication?.bundleURL?.standardizedFileURL == appURL {
                return
            }
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-a", appURL.path]
            try? open.run()
            Thread.sleep(forTimeInterval: 1)
        }
        #endif
    }

    static func openLibraryRow(_ app: XCUIApplication, title: String) {
        let library = app.buttons[AccessibilityID.entryLibrary]
        XCTAssertTrue(library.waitForExistence(timeout: Waits.screen), "the library button is missing")
        tap(app, library)
        #if os(macOS)
        let row = app.buttons.containing(.any, identifier: title).firstMatch
        #else
        let row = app.buttons.containing(.staticText, identifier: title).firstMatch
        #endif
        XCTAssertTrue(row.waitForExistence(timeout: Waits.screen), "no library row for \(title)")
        tap(app, row)
        XCTAssertTrue(
            texts(app, id: AccessibilityID.readerTitle).waitForExistence(timeout: Waits.screen),
            "the library row did not open"
        )
    }

    static func dismissKeyboardIfPresent(_ app: XCUIApplication) {
        #if os(iOS)
        let done = doneButton(app)
        guard done.exists else { return }
        tapOnce(done)
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: done)
        _ = XCTWaiter.wait(for: [gone], timeout: Waits.state)
        #endif
    }

    static func clearField(_ field: XCUIElement, in app: XCUIApplication) {
        #if os(macOS)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
        #else
        focus(app, field)
        // A tap that only raises the keyboard does not open the edit menu.
        // A second tap in the focused field opens it, exposing Select All.
        if !app.menuItems["Select All"].waitForExistence(timeout: 1) {
            tap(app, field)
        }
        selectAll(in: app)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        #endif
    }

    static func selectAll(in app: XCUIApplication) {
        let selectAll = app.menuItems["Select All"]
        XCTAssertTrue(
            selectAll.waitForExistence(timeout: Waits.state),
            "no Select All menu over the field"
        )
        selectAll.tap()
    }

    private static func doneButton(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[AccessibilityID.entryFieldDone].firstMatch
    }

    static func settingsControl(_ app: XCUIApplication, id: String) -> XCUIElement {
        #if os(macOS)
        app.radioGroups[id]
        #else
        app.segmentedControls[id]
        #endif
    }

    static func settingsOption(in control: XCUIElement, label: String) -> XCUIElement {
        #if os(macOS)
        control.radioButtons[label]
        #else
        control.buttons[label]
        #endif
    }

    static func speedChoice(_ app: XCUIApplication, label: String) -> XCUIElement {
        #if os(macOS)
        app.menuItems[label]
        #else
        app.buttons[label]
        #endif
    }
}
