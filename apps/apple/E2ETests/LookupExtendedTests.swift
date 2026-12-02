import ReadLaterUI
import XCTest
#if os(macOS)
import AppKit
#endif

/// Feature: Lookup (extended)
/// Ticket: [p2] Lookup-extended nightly journey
///
/// Scenario: Miss card and decline
///   Given a pasted article whose every word is unknown ("zxqv" repeated)
///   When the reader taps a word in the body
///   Then the miss card names that word
///   And tapping Not now closes the card and the reader remains
///
/// Point method: the document is one long paragraph of one repeated token, so
/// any tap in the paragraph body resolves to the same word. The test probes
/// up to three horizontal offsets at the paragraph mid-height; the first tap
/// that lands inside a token (not a space) opens the card.
final class LookupExtendedTests: XCTestCase {
    func test_missCardAndDecline() throws {
        let app = AppLauncher.launch()

        let open = app.buttons[AccessibilityID.entryOpen]
        XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "entry screen did not appear")

        // One field takes a link or a paragraph; no mode switch.
        let field = app.textViews[AccessibilityID.entryLinkField]
        XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
        JourneySteps.tap(app, field)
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
}
