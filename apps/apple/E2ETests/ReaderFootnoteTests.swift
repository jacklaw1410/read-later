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

        // The AppKit control is a button; the iOS overlay surfaces as another
        // element type, so match on the identifier alone.
        let marker = app.descendants(matching: .any)[AccessibilityID.readerFootnoteMarker]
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
}
