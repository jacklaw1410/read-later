#if os(macOS)
import AppKit
@testable import ReadLaterUI
import XCTest

/// #102: the macOS reader draws each block in an AppKit text view. A word tap
/// must report the word the layout manager draws under that point, so this
/// preflight compares the drawn glyph rect with the hit test the view runs.
@MainActor
final class WordTapPreflightTests: XCTestCase {
    func test_clickAtDrawnWordRectReportsThatWord() {
        let textView = makeTextView()
        let coordinator = makeCoordinator(for: textView)

        for word in ["first", "second", "third"] {
            let drawn = drawnRect(of: word, in: textView)
            XCTAssertNotNil(drawn, "\(word) has no drawn rect")
            guard let drawn else { continue }

            // The hit test resolves a point to a character index, so the point
            // the pointer uses must resolve inside the drawn word.
            let index = characterIndex(at: center(of: drawn), in: textView)
            let range = (textView.string as NSString).range(of: word)
            XCTAssertTrue(
                NSLocationInRange(index, range),
                "a click at the drawn \(word) resolves to index \(index), outside \(range)"
            )
            var tapped: String?
            coordinator.onTapWord = { _, tappedWord in tapped = tappedWord }
            XCTAssertEqual(tapped, nil, "the previous click leaked a report")
            coordinator.handleClick(at: center(of: drawn), in: textView)
            XCTAssertEqual(tapped, word, "the click at the drawn \(word) reported another word")
        }
    }

    func test_clickOutsideTextReportsNothing() {
        let textView = makeTextView()
        let coordinator = makeCoordinator(for: textView)
        var tapped: String?
        coordinator.onTapWord = { _, word in tapped = word }

        coordinator.handleClick(at: NSPoint(x: 197, y: 197), in: textView)

        XCTAssertNil(tapped, "a click past the text reported a word")
    }

    private func makeCoordinator(for textView: _WashedTextView) -> _WashableTextView.Coordinator {
        let coordinator = _WashableTextView.Coordinator()
        coordinator.bodyLength = (textView.string as NSString).length
        return coordinator
    }

    /// The rect the layout manager draws for `word`, in view coordinates.
    private func drawnRect(of word: String, in textView: _WashedTextView) -> NSRect? {
        guard let layoutManager = textView.layoutManager,
              let container = textView.textContainer
        else { return nil }
        let range = (textView.string as NSString).range(of: word)
        guard range.location != NSNotFound else { return nil }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
        rect.origin.x += textView.textContainerOrigin.x
        rect.origin.y += textView.textContainerOrigin.y
        return rect
    }

    private func characterIndex(at point: NSPoint, in textView: _WashedTextView) -> Int {
        guard let layoutManager = textView.layoutManager,
              let container = textView.textContainer
        else { return NSNotFound }
        return layoutManager.characterIndex(
            for: containerPoint(point, in: textView),
            in: container,
            fractionOfDistanceBetweenInsertionPoints: nil
        )
    }

    /// `handleClick` and the layout manager both work in container space.
    private func containerPoint(_ point: NSPoint, in textView: _WashedTextView) -> NSPoint {
        NSPoint(
            x: point.x - textView.textContainerOrigin.x,
            y: point.y - textView.textContainerOrigin.y
        )
    }

    private func center(of rect: NSRect) -> NSPoint {
        NSPoint(x: rect.midX, y: rect.midY)
    }

    private func makeTextView() -> _WashedTextView {
        let textView = _WashedTextView(usingTextLayoutManager: false)
        textView.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.containerSize = NSSize(
            width: 200, height: CGFloat.greatestFiniteMagnitude
        )
        textView.textStorage?.setAttributedString(NSAttributedString(
            string: "first second third",
            attributes: [.font: NSFont.systemFont(ofSize: 17)]
        ))
        return textView
    }
}
#endif
