import ReadLaterUI
import XCTest

/// #94: the footnote marker must be a real control that a pointer reaches,
/// and the note it opens must close with the keyboard. Both checks run on the
/// shipped control paths: no debug hook, no accessibility press.
final class ReaderFootnoteTests: XCTestCase {
    func test_markerOpensFootnoteAndEscapeClosesIt() {
        let app = AppLauncher.launch()
        JourneySteps.openSample(app)

        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")

        let marker = app.buttons[AccessibilityID.readerFootnoteMarker]
        var appeared = marker.waitForExistence(timeout: Waits.state)
        var swipes = 0
        while !appeared && swipes < 12 {
            wash.swipeUp()
            swipes += 1
            appeared = marker.waitForExistence(timeout: 0.5)
        }
        XCTAssertTrue(appeared, "the footnote marker control did not appear")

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
}
