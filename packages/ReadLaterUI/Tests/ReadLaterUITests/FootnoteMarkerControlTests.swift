#if os(macOS)
import AppKit
@testable import ReadLaterUI
import XCTest

/// #94: the footnote marker needs a real 44 pt target that SwiftUI can place
/// as a control over the drawn superscript. A control added inside
/// `NSTextView` never reaches the accessibility tree, and a SwiftUI overlay
/// left the glyph untappable. These pin the target the SwiftUI button uses.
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

    func test_reportSendsTheHitRect() {
        let textView = makeTextView()
        var reported: NSRect?
        textView.onMarkerRect = { reported = $0 }

        textView.reportMarkerRect()

        XCTAssertEqual(reported, textView.markerHitRect())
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
