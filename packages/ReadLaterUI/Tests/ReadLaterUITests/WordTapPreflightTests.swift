#if os(macOS)
import AppKit
@testable import ReadLaterUI
import XCTest

@MainActor
final class WordTapPreflightTests: XCTestCase {
    func test_clickAtDrawnWordRectReportsThatWord() {
        let textView = makeTextView()
        let coordinator = makeCoordinator(for: textView)

        for word in ["first", "second", "third"] {
            let drawn = drawnRect(of: word, in: textView)
            XCTAssertNotNil(drawn, "\(word) has no drawn rect")
            guard let drawn else { continue }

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
