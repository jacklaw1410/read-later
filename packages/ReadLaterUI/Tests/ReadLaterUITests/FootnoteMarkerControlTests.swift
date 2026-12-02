#if os(macOS)
import AppKit
@testable import ReadLaterUI
import XCTest

/// #94: the footnote marker needs a real 44 pt target over the drawn
/// superscript. The control is an AppKit subview of the text view, so it is
/// hit-tested in the same coordinate space that draws the run. These pin the
/// target and the control the text view installs for it.
@MainActor
final class FootnoteMarkerControlTests: XCTestCase {
    func test_markerHitRectIsTheGrownTarget() {
        let textView = makeTextView()
        let drawn = textView.markerRect()
        let hit = textView.markerHitRect()

        XCTAssertNotNil(drawn)
        XCTAssertNotNil(hit)
        guard let drawn, let hit else { return }
        XCTAssertGreaterThanOrEqual(hit.width, 44, "the marker target is 44 pt wide")
        XCTAssertGreaterThanOrEqual(hit.height, 44, "the marker target is 44 pt tall")
        XCTAssertTrue(hit.contains(NSPoint(x: drawn.midX, y: drawn.midY)))
    }

    func test_markerHitRectNeedsAMarkerRun() {
        let textView = makeTextView()
        textView.bodyLength = (textView.string as NSString).length

        XCTAssertNil(textView.markerHitRect(), "no marker run means no target")
    }

    func test_markerControlPinsTheHitRect() {
        let textView = makeTextView()
        var tapped = false
        textView.onTapMarker = { tapped = true }

        textView.updateMarkerButton()

        let button = textView.subviews.compactMap { $0 as? NSButton }.first
        XCTAssertNotNil(button, "the text view installs the marker control")
        XCTAssertEqual(button?.frame, textView.markerHitRect())
        XCTAssertEqual(button?.accessibilityIdentifier(), AccessibilityID.readerFootnoteMarker)
        XCTAssertTrue(
            textView.accessibilityChildren()?.contains { ($0 as AnyObject) === button } == true,
            "the text view exposes the marker control to the accessibility tree"
        )
        button?.performClick(nil)
        XCTAssertTrue(tapped, "the control runs the footnote action")
    }

    func test_clearingMarkerActionRemovesTheControl() {
        let textView = makeTextView()
        textView.onTapMarker = {}
        XCTAssertTrue(textView.subviews.contains { $0 is NSButton })

        textView.onTapMarker = nil

        XCTAssertFalse(textView.subviews.contains { $0 is NSButton })
    }

    private func makeTextView() -> _WashedTextView {
        // Narrow enough that the body wraps: the marker then sits on a later
        // line, so the target must follow the glyphs rather than the block's
        // first line.
        let textView = _WashedTextView(usingTextLayoutManager: false)
        textView.frame = NSRect(x: 0, y: 0, width: 120, height: 200)
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.containerSize = NSSize(width: 120, height: CGFloat.greatestFiniteMagnitude)

        let body = "A sentence ends here"
        let composed = NSMutableAttributedString(
            string: body,
            attributes: [.font: NSFont.systemFont(ofSize: 17)]
        )
        // Matches `applyBaseStyle`: the marker is a thin space plus the
        // superscript digit, appended after the body text.
        composed.append(NSAttributedString(
            string: "\u{2009}1",
            attributes: [.font: NSFont.systemFont(ofSize: 11)]
        ))
        textView.textStorage?.setAttributedString(composed)
        textView.bodyLength = (body as NSString).length
        return textView
    }
}
#endif
