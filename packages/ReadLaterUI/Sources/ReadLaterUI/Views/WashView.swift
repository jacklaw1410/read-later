import Foundation
import ReadLaterCore
import SwiftUI

/// One platform text view for a block of reader text.
///
/// The wash draws with temporary attributes plus a painted chip (macOS), or
/// with an ink-only attributed-string swap plus a painted chip (iOS). The
/// base string is built once per text change. The wash never changes layout:
/// no font change, no padding, no baseline shift.
public struct WashableText: View {
    private var text: String
    private var slots: [WordSlot]
    private var washCursor: BlockWashState
    private var playback: PlaybackState
    private var selectedWordIndex: Int?
    private var style: WashableTextStyle
    private var tone: WashableTextTone
    /// Paragraph alignment. Table cells centre; running text keeps natural.
    private var alignment: NSTextAlignment
    /// A footnote marker drawn as a superscript at the end of the text. It
    /// never enters `Block.text`, so the wash ranges and the spoken plan
    /// cannot see it. The text view places a real control over the drawn run:
    /// the glyph alone is not an accessibility element, and a SwiftUI overlay
    /// would be hit-tested against a different coordinate space.
    private var marker: String?
    /// True when this block holds the word the voice is on and the reader has
    /// not taken the page over. The platform view then keeps that word in view
    /// itself; SwiftUI's `scrollTo` cannot address a word inside one block.
    private var autoScroll: Bool
    private var onTapWord: (WordSlot?, String) -> Void
    private var onTapMarker: (() -> Void)?

    public init(
        text: String,
        slots: [WordSlot],
        washCursor: BlockWashState,
        playback: PlaybackState,
        selectedWordIndex: Int? = nil,
        style: WashableTextStyle = .body,
        tone: WashableTextTone = .ink,
        alignment: NSTextAlignment = .natural,
        marker: String? = nil,
        autoScroll: Bool = false,
        onTapWord: @escaping (WordSlot?, String) -> Void,
        onTapMarker: (() -> Void)? = nil
    ) {
        self.text = text
        self.slots = slots
        self.washCursor = washCursor
        self.playback = playback
        self.selectedWordIndex = selectedWordIndex
        self.style = style
        self.tone = tone
        self.alignment = alignment
        self.marker = marker
        self.autoScroll = autoScroll
        self.onTapWord = onTapWord
        self.onTapMarker = onTapMarker
    }

    public var body: some View {
        // The text view installs its own control over the marker run. A
        // SwiftUI overlay is hit-tested in the scroll transform's space, not
        // the text view's real frame, so the control must be a subview.
        _WashableTextView(
            text: text,
            slots: slots,
            marks: washMarks(
                slots: slots,
                wordIndex: washCursor.wordIndex,
                playback: playback,
                selectedWordIndex: selectedWordIndex
            ),
            style: style,
            tone: tone,
            alignment: alignment,
            marker: marker,
            followsWash: autoScroll && washCursor.wordIndex != nil,
            onTapWord: onTapWord,
            onTapMarker: onTapMarker
        )
    }
}

#if os(macOS)
import AppKit

extension NSColor {
    static func washHex(_ hex: UInt32) -> NSColor {
        NSColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}

extension Theme {
    static var platformPausedWash: NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.washHex(0x4A4030) : NSColor.washHex(0xE8D9B0) }
    }

    static var platformPausedRing: NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.washHex(0xC9A94E) : NSColor.washHex(0x8A6D1B) }
    }

    static var platformSelectionWash: NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.washHex(0x2C4A66) : NSColor.washHex(0xDCE9F5) }
    }

    static var platformCoincidenceRing: NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.washHex(0xF59E0B) : NSColor.washHex(0xB45309) }
    }

    /// Link and marker ink. The light value is the brand slate; the dark value
    /// is the lifted blue, so the marker stays visible on the dark page.
    static var platformBrandInk: NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.washHex(0x7FB3D5) : NSColor.washHex(0x334E68) }
    }

    /// The footnote marker's tile. Sits on the page, so it is a surface plus
    /// a hint of blue, never a second brand fill.
    static var platformMarkerFill: NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.washHex(0x2A3138) : NSColor.washHex(0xEEF3F8) }
    }

    static var platformSkipInk: NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.washHex(0xC9CDD2) : NSColor.washHex(0x191C1F) }
    }

    /// Secondary ink for meta lines (figure and table captions). Reads the
    /// generated `inkSecondary` pair so dark mode cannot be forgotten.
    static var platformMetaInk: NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.washHex(0xA8B0B8) : NSColor.washHex(0x5B6570) }
    }

    /// Base ink for a wash tone: spoken ink, reduced skip ink, or secondary
    /// meta ink. One switch so a new tone cannot silently render as ink.
    static func platformBaseInk(for tone: WashableTextTone) -> NSColor {
        switch tone {
        case .skip: return platformSkipInk
        case .meta: return platformMetaInk
        case .ink: return platformInk
        }
    }

    static func platformFont(for style: WashableTextStyle) -> NSFont {
        switch style {
        case .body:
            return Theme.platformSerifBody
        case .heading:
            let base = NSFont.systemFont(ofSize: 22, weight: .semibold)
            if let serif = base.fontDescriptor.withDesign(.serif), let font = NSFont(descriptor: serif, size: 22) {
                return font
            }
            return base
        case .note:
            return NSFont.systemFont(ofSize: 14, weight: .regular)
        case .small:
            return NSFont.systemFont(ofSize: 12, weight: .regular)
        }
    }
}

/// Temporary attributes for one emphasis. Temporary attributes change display
/// only, so the layout computed for the base string stays valid.
func temporaryAttributes(for emphasis: WordEmphasis) -> [NSAttributedString.Key: Any] {
    // Only the ink changes here. The wash itself is painted as a chip in
    // `_WashedTextView.drawBackground(in:)`, because a text background
    // attribute fills the whole 31 pt line box and turns a 19 pt word into a
    // slab. Temporary attributes must never change layout, and this set does
    // not.
    switch emphasis {
    case .current:
        return [.foregroundColor: Theme.platformWashForeground]
    case .paused, .selected, .coincide, .none:
        return [:]
    }
}

/// The chip behind one word: fill, and an inset ring when the state has one.
/// Source: prototype `.kw` rules (`background` plus `box-shadow: inset`).
/// The four states are told apart by fill and ring, never by alpha alone.
func washChip(for emphasis: WordEmphasis) -> (fill: NSColor, ring: NSColor?, ringWidth: CGFloat)? {
    switch emphasis {
    case .current:
        return (Theme.platformWashBackground, nil, 0)
    case .paused:
        // The prototype's grey amber with a 1.5 pt inset ring.
        return (Theme.platformPausedWash, Theme.platformPausedRing, 1.5)
    case .selected:
        return (Theme.platformSelectionWash, nil, 0)
    case .coincide:
        return (Theme.platformSelectionWash, Theme.platformCoincidenceRing, 2)
    case .none:
        return nil
    }
}

/// Keeps the wash word inside the enclosing scroll view. Free function so the
/// representable can call it without owning the subclass type.
@MainActor
func revealWash(in textView: NSTextView) {
    (textView as? _WashedTextView)?.revealWash()
}

/// An `NSTextView` that paints the wash itself.
///
/// TextKit's background attribute covers the full line fragment, so a 31 pt
/// line box gives a 31 pt highlight around a 19 pt word. Drawing the chip from
/// the glyph bounding rect gives the prototype's shape, keeps the layout
/// untouched, and lets the paused and coincidence states carry an edge rule.
final class _WashedTextView: NSTextView {
    weak var coordinator: _WashableTextView.Coordinator?
    /// Opens the footnote attached to the marker run. The pinned button uses
    /// it, and so does the text view's own click handling.
    var onTapMarker: (() -> Void)? {
        didSet { updateMarkerButton() }
    }
    /// The marker's real control. It is a subview so AppKit hit-tests it in the
    /// same coordinate space that draws the run.
    private var markerButton: NSButton?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        coordinator?.handleClick(at: point, in: self)
    }

    override func layout() {
        super.layout()
        updateMarkerButton()
    }

    /// `NSTextView` reports its text as the accessible content and ignores
    /// subviews. The marker control must still reach the accessibility tree, so
    /// append it explicitly. Mouse input stays with the text view, which owns
    /// the marker hit test; the control exists for accessibility activation.
    override func accessibilityChildren() -> [Any]? {
        var children = super.accessibilityChildren() ?? []
        guard let markerButton else { return children }
        if !children.contains(where: { ($0 as AnyObject) === markerButton }) {
            children.append(markerButton)
        }
        return children
    }
    /// UTF-16 length of the block text. Anything past it is the footnote
    /// marker run, which is a target, not a word.
    var bodyLength = 0 {
        didSet { if bodyLength != oldValue { needsDisplay = true } }
    }

    var washMarkList: [WashMark] = []

    /// Replaces the marks and asks for a redraw only when they changed.
    ///
    /// This is a method, not a `didSet`, on purpose. Comparing the new list
    /// with the captured `oldValue` inside a `didSet` on an `NSTextView`
    /// subclass read a corrupt array buffer (`_ArrayBuffer.count`, address
    /// `0x10`) and killed the app. The same comparison in a plain `NSObject`
    /// subclass is fine, so the trap is the `oldValue` capture in an
    /// Objective-C subclass, not the comparison. A signature avoids the
    /// captured array and keeps the redraw guard.
    func setWashMarks(_ marks: [WashMark]) {
        var hasher = Hasher()
        for mark in marks { hasher.combine(mark) }
        let signature = hasher.finalize()
        washMarkList = marks
        guard signature != washMarkSignature else { return }
        washMarkSignature = signature
        needsDisplay = true
    }

    private var washMarkSignature = 0

    /// Rect of the footnote marker run, in this view's coordinates.
    func markerRect() -> NSRect? {
        guard bodyLength > 0, bodyLength < (textStorage?.length ?? 0),
              let layoutManager, let container = textContainer, let storage = textStorage
        else { return nil }
        layoutManager.ensureLayout(for: container)
        let range = NSRange(location: bodyLength, length: storage.length - bodyLength)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var box = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
        guard !box.isEmpty else { return nil }
        box.origin.x += textContainerOrigin.x
        box.origin.y += textContainerOrigin.y
        return box
    }

    /// The prototype's 44 pt target around the drawn run, not the glyph box.
    func markerHitRect() -> NSRect? {
        guard let hit = markerRect() else { return nil }
        return hit.insetBy(
            dx: -max(0, (44 - hit.width) / 2),
            dy: -max(0, (44 - hit.height) / 2)
        )
    }

    /// Keeps the marker's 44 pt control over the drawn run. The button must be
    /// an AppKit subview: a SwiftUI overlay is hit-tested against the scrolled
    /// content's transform, which never reaches this view's real frame.
    func updateMarkerButton() {
        guard onTapMarker != nil, let rect = markerHitRect() else {
            markerButton?.removeFromSuperview()
            markerButton = nil
            return
        }
        let button: NSButton
        if let existing = markerButton {
            button = existing
        } else {
            button = NSButton(title: "", target: self, action: #selector(markerPressed))
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.refusesFirstResponder = true
            button.setAccessibilityLabel("Footnote")
            button.setAccessibilityIdentifier(AccessibilityID.readerFootnoteMarker)
            addSubview(button)
            markerButton = button
        }
        if button.frame != rect {
            button.frame = rect
        }
    }

    @objc private func markerPressed() {
        onTapMarker?()
    }

    /// Scrolls the enclosing scroll view so the wash word sits about 40 % down
    /// the viewport. Called from the block that currently holds the word, so
    /// only the visible block ever asks, and only when the reader is following.
    func revealWash(anchorFraction: CGFloat = 0.5) {
        guard let mark = washMarkList.first(where: { $0.emphasis == .current || $0.emphasis == .paused }),
              let layoutManager, let container = textContainer,
              let scrollView = enclosingScrollView,
              let document = scrollView.documentView
        else { return }

        // The enclosing scroll view can still carry the previous frame size
        // until AppKit runs the pending SwiftUI layout pass. Settle it here so
        // the anchor fraction and dead band measure the viewport that is
        // actually on screen.
        scrollView.window?.contentView?.layoutSubtreeIfNeeded()

        let glyphRange = layoutManager.glyphRange(forCharacterRange: mark.range, actualCharacterRange: nil)
        // First fragment, not the union box: a wrapping mark's union midY
        // sits between lines. Revealing its first row is enough.
        layoutManager.ensureLayout(for: container)
        guard var box = lineFragmentGlyphBoxes(
            for: glyphRange,
            manager: layoutManager,
            container: container
        ).first else { return }
        box.origin.x += textContainerOrigin.x
        box.origin.y += textContainerOrigin.y
        let inDocument = convert(box, to: document)

        let clip = scrollView.contentView.bounds
        let maxOffset = max(0, document.frame.height - clip.height)
        let target = inDocument.midY - clip.height * anchorFraction
        let y = min(max(target, 0), maxOffset)

        // A small dead band stops the page twitching on every word while the
        // wash moves inside the comfortable middle of the viewport.
        guard abs(y - clip.origin.y) > 32 else { return }
        scrollView.contentView.scroll(to: NSPoint(x: clip.origin.x, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// The chips go under the text. `drawBackground` runs after the glyphs on
    /// a non-editable `NSTextView`, so painting there hid the washed word under
    /// its own chip; overriding `draw` puts the wash behind the ink.
    override func draw(_ dirtyRect: NSRect) {
        drawWashChips(in: dirtyRect)
        super.draw(dirtyRect)
    }

    /// A width change re-lays the paragraph, and the chip is drawn from glyph
    /// rects. Without a repaint the wash keeps the box it computed at the old
    /// width, which is how a chip ends up beside its word.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    /// Glyph boxes, in container coordinates, one per line fragment the
    /// glyph range touches. `washFragmentGlyphRanges` owns the split.
    private func lineFragmentGlyphBoxes(
        for glyphRange: NSRange,
        manager: NSLayoutManager,
        container: NSTextContainer
    ) -> [CGRect] {
        var fragmentRanges: [NSRange] = []
        manager.enumerateLineFragments(forGlyphRange: glyphRange) { _, _, _, lineRange, _ in
            fragmentRanges.append(lineRange)
        }
        return washFragmentGlyphRanges(
            markGlyphRange: glyphRange,
            lineFragmentGlyphRanges: fragmentRanges
        ).compactMap { fragmentRange in
            let box = manager.boundingRect(forGlyphRange: fragmentRange, in: container)
            return box.isEmpty ? nil : box
        }
    }

    private func drawWashChips(in rect: NSRect) {
        guard let layoutManager, let container = textContainer, let storage = textStorage else { return }
        // Geometry queries below read the layout manager. Mid-scroll it can be
        // partially invalid, so force the paragraph out first.
        layoutManager.ensureLayout(for: container)
        let origin = textContainerOrigin

        for mark in washMarkList {
            guard mark.range.length > 0,
                  NSMaxRange(mark.range) <= storage.length,
                  let chip = washChip(for: mark.emphasis)
            else { continue }

            let glyphRange = layoutManager.glyphRange(forCharacterRange: mark.range, actualCharacterRange: nil)
            // One chip per line fragment the mark touches. A wrapping slot's
            // whole-range bounding rect is the union of its lines and lands
            // between them; per-fragment boxes sit on the glyphs in every row.
            let glyphBoxes = lineFragmentGlyphBoxes(
                for: glyphRange,
                manager: layoutManager,
                container: container
            )
            guard !glyphBoxes.isEmpty else { continue }

            let font = storage.attribute(.font, at: mark.range.location, effectiveRange: nil) as? NSFont
                ?? NSFont.systemFont(ofSize: 17)
            // The inline box, not the line box. A washed word is drawn from the
            // type's own ascent and descent, so a 19 pt word on a 31 pt line
            // gets a 23 pt chip. The line box would give a slab.
            //
            // The y comes from the glyph box because
            // `location(forGlyphAt:)` reports the baseline inside the line
            // fragment, not inside the container: on the fifth line it still
            // says 26, which put every chip on the first line. `washChipBox`
            // owns the nudge that puts the chip on the type box.
            for glyphBox in glyphBoxes {
                let box = washChipBox(
                    glyphBox: glyphBox,
                    origin: origin,
                    ascender: font.ascender,
                    descender: font.descender
                )

                let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
                chip.fill.setFill()
                path.fill()

                if let ring = chip.ring {
                    // An inset ring, as the prototype draws it: a shape cue that
                    // survives greyscale, so which word holds the voice never
                    // depends on telling amber from grey amber.
                    let width = chip.ringWidth
                    let inner = NSBezierPath(
                        roundedRect: box.insetBy(dx: width / 2, dy: width / 2),
                        xRadius: 4,
                        yRadius: 4
                    )
                    ring.setStroke()
                    inner.lineWidth = width
                    inner.stroke()
                }

                if mark.emphasis == .paused {
                    drawDottedUnderline(in: NSRect(
                        x: box.minX + 3,
                        y: box.minY,
                        width: box.width - 6,
                        height: box.height
                    ), colour: Theme.platformPausedRing, baseline: box.maxY)
                }
            }
        }

        drawMarkerChip(layoutManager: layoutManager, container: container, storage: storage)
    }

    /// The footnote marker's chip, drawn under the superscript run that
    /// follows the block text. The prototype gives the marker its own 26 pt
    /// tile (`fnmark`), so the reader can see a target without aiming.
    private func drawMarkerChip(layoutManager: NSLayoutManager, container: NSTextContainer, storage: NSTextStorage) {
        guard bodyLength > 0, bodyLength < storage.length else { return }
        let range = NSRange(location: bodyLength, length: storage.length - bodyLength)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let glyphBox = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
        guard !glyphBox.isEmpty else { return }
        let height: CGFloat = 20
        let box = NSRect(
            x: glyphBox.minX + textContainerOrigin.x - 3,
            y: glyphBox.minY + textContainerOrigin.y + (glyphBox.height - height) / 2,
            width: glyphBox.width + 6,
            height: height
        )
        Theme.platformMarkerFill.setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
    }

    /// The paused state's second non-colour cue, in place of a text underline
    /// attribute: a dotted rule under the word.
    private func drawDottedUnderline(in box: NSRect, colour: NSColor, baseline: CGFloat) {
        colour.setFill()
        let y = baseline - 1
        var x = box.minX
        while x < box.maxX {
            NSRect(x: x, y: y, width: 1.5, height: 1.5).fill()
            x += 4
        }
    }
}

/// One paragraph in a non-editable NSTextView (TextKit 1).
struct _WashableTextView: NSViewRepresentable {
    var text: String
    var slots: [WordSlot]
    var marks: [WashMark]
    var style: WashableTextStyle
    var tone: WashableTextTone
    var alignment: NSTextAlignment
    var marker: String?
    var followsWash: Bool
    var onTapWord: (WordSlot?, String) -> Void
    var onTapMarker: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        let textView = _WashedTextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        let click = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleClick(_:)))
        textView.addGestureRecognizer(click)
        textView.coordinator = context.coordinator
        textView.onTapMarker = onTapMarker
        context.coordinator.onTapWord = onTapWord
        context.coordinator.onTapMarker = onTapMarker
        context.coordinator.bodyLength = (text as NSString).length
        textView.bodyLength = (text as NSString).length
        applyBaseStyle(to: textView)
        context.coordinator.lastText = text
        context.coordinator.lastStyle = style
        context.coordinator.lastTone = tone
        context.coordinator.lastAlignment = alignment
        context.coordinator.slots = slots
        textView.setWashMarks(marks)
        context.coordinator.applyMarks(marks, to: textView)
        textView.updateMarkerButton()
        if followsWash {
            DispatchQueue.main.async { revealWash(in: textView) }
        }
        return textView
    }

    func updateNSView(_ textView: NSTextView, context: Context) {
        context.coordinator.onTapWord = onTapWord
        context.coordinator.onTapMarker = onTapMarker
        context.coordinator.bodyLength = (text as NSString).length
        context.coordinator.slots = slots
        (textView as? _WashedTextView)?.onTapMarker = onTapMarker
        if context.coordinator.lastText != text
            || context.coordinator.lastStyle != style
            || context.coordinator.lastTone != tone
            || context.coordinator.lastAlignment != alignment
        {
            applyBaseStyle(to: textView)
            context.coordinator.lastText = text
            context.coordinator.lastStyle = style
            context.coordinator.lastTone = tone
            context.coordinator.lastAlignment = alignment
            context.coordinator.lastMarks = []
            // The marker run moved even when the block kept its height, so a
            // size change alone cannot be trusted to reposition the control.
            (textView as? _WashedTextView)?.updateMarkerButton()
        }
        context.coordinator.applyMarks(marks, to: textView)
        if followsWash {
            if marks != context.coordinator.lastRevealedMarks {
                context.coordinator.lastRevealedMarks = marks
                DispatchQueue.main.async { revealWash(in: textView) }
            }
        } else {
            // Losing the wash and later regaining it at the same word must
            // reveal again; keeping the old marks would skip the scroll.
            context.coordinator.lastRevealedMarks = []
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context _: Context) -> NSSize? {
        let width = proposal.width ?? Theme.maxLineWidth
        return nsView.fittingHeight(forWidth: width)
    }

    private func applyBaseStyle(to textView: NSTextView) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        if style == .body {
        // Fixed 31 pt line box, no extra line spacing on top of it.
        paragraph.lineSpacing = 0
        paragraph.minimumLineHeight = ReaderMetrics.bodyLineHeight
        paragraph.maximumLineHeight = ReaderMetrics.bodyLineHeight
        }
        let ink = Theme.platformBaseInk(for: tone)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Theme.platformFont(for: style),
            .foregroundColor: ink,
            .paragraphStyle: paragraph,
        ]
        let built = NSMutableAttributedString(string: text, attributes: attributes)
        if let marker, !marker.isEmpty {
            // A thin space keeps the superscript off the final full stop
            // without changing the word before it.
            let superscript: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: max(10, ReaderMetrics.bodySize - 8), weight: .semibold),
                .foregroundColor: Theme.platformBrandInk,
                .baselineOffset: 7,
                .paragraphStyle: paragraph,
            ]
            built.append(NSAttributedString(string: "\u{2009}" + marker, attributes: superscript))
        }
        textView.textStorage?.setAttributedString(built)
    }

    @MainActor
    final class Coordinator: NSObject {
        var onTapWord: ((WordSlot?, String) -> Void)?
        var onTapMarker: (() -> Void)?
        /// UTF-16 length of the block text, without the marker suffix.
        var bodyLength = 0
        var slots: [WordSlot] = []
        var lastText: String?
        var lastStyle: WashableTextStyle?
        var lastTone: WashableTextTone?
        var lastAlignment: NSTextAlignment?
        var lastMarks: [WashMark] = []
        var lastRevealedMarks: [WashMark] = []

        @objc func handleClick(_ gesture: NSClickGestureRecognizer) {
            guard let view = gesture.view as? NSTextView else { return }
            handleClick(at: gesture.location(in: view), in: view)
        }

        func handleClick(at point: NSPoint, in view: NSTextView) {
            guard let layoutManager = view.layoutManager,
                  let container = view.textContainer
            else { return }
            let index = layoutManager.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            // The marker is a target, not a word, and the prototype grows it to
            // 44 pt for the finger. A tap inside that grown rect counts even
            // when it lands on the character before the marker.
            if onTapMarker != nil {
                let hit = (view as? _WashedTextView)?.markerRect() ?? .zero
                let grown = hit.insetBy(
                    dx: -max(0, (44 - hit.width) / 2),
                    dy: -max(0, (44 - hit.height) / 2)
                )
                if !hit.isEmpty, grown.contains(point) {
                    onTapMarker?()
                    return
                }
            }
            if index >= bodyLength {
                if onTapMarker != nil { onTapMarker?() }
                return
            }
            // Below the drawn text the layout manager clamps to the last
            // character, so an empty-area click would report the last word.
            let used = layoutManager.usedRect(for: container)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            guard used.contains(point) else { return }
            let nsText = view.string as NSString
            guard let (word, _) = wordAt(nsText, index: index) else { return }
            onTapWord?(slotAt(slots: slots, utf16Index: index), word)
        }

        /// Clears and reapplies the whole ink set.
        ///
        /// An incremental diff left the previous word amber whenever two
        /// updates arrived in one run-loop turn, because the "which marks went
        /// away" test compared against a list that had already moved on. A
        /// paragraph is a few hundred characters, so a full reset costs nothing
        /// and cannot go stale.
        func applyMarks(_ marks: [WashMark], to view: NSTextView) {
            guard marks != lastMarks,
                  let layoutManager = view.layoutManager,
                  let storage = view.textStorage
            else { return }
            let length = storage.length
            layoutManager.removeTemporaryAttribute(
                .foregroundColor,
                forCharacterRange: NSRange(location: 0, length: length)
            )
            for mark in marks {
                guard mark.range.length > 0, NSMaxRange(mark.range) <= length else { continue }
                for (key, value) in temporaryAttributes(for: mark.emphasis) {
                    layoutManager.addTemporaryAttribute(key, value: value, forCharacterRange: mark.range)
                }
            }
            lastMarks = marks
            (view as? _WashedTextView)?.setWashMarks(marks)

        }
    }
}

private extension NSTextView {
    func fittingHeight(forWidth width: CGFloat) -> NSSize {
        guard let container = textContainer, let layoutManager = layoutManager else {
            return NSSize(width: width, height: 40)
        }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        let height = ceil(layoutManager.usedRect(for: container).height)
        return NSSize(width: width, height: max(height, 24))
    }
}

#else
import UIKit

extension UIColor {
    static func washHex(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}

extension Theme {
    static var platformPausedWash: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor.washHex(0x4A4030) : UIColor.washHex(0xE8D9B0) }
    }

    static var platformPausedRing: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor.washHex(0xC9A94E) : UIColor.washHex(0x8A6D1B) }
    }

    static var platformSelectionWash: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor.washHex(0x2C4A66) : UIColor.washHex(0xDCE9F5) }
    }

    static var platformCoincidenceRing: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor.washHex(0xF59E0B) : UIColor.washHex(0xB45309) }
    }

    static var platformBrandInk: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor.washHex(0x7FB3D5) : UIColor.washHex(0x334E68) }
    }

    static var platformMarkerFill: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor.washHex(0x2A3138) : UIColor.washHex(0xEEF3F8) }
    }

    static var platformSkipInk: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor.washHex(0xC9CDD2) : UIColor.washHex(0x191C1F) }
    }

    /// Secondary ink for meta lines (figure and table captions).
    static var platformMetaInk: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor.washHex(0xA8B0B8) : UIColor.washHex(0x5B6570) }
    }

    /// Base ink for a wash tone: spoken ink, reduced skip ink, or secondary
    /// meta ink. One switch so a new tone cannot silently render as ink.
    static func platformBaseInk(for tone: WashableTextTone) -> UIColor {
        switch tone {
        case .skip: return platformSkipInk
        case .meta: return platformMetaInk
        case .ink: return platformInk
        }
    }

    static func platformFont(for style: WashableTextStyle) -> UIFont {
        switch style {
        case .body:
            return Theme.platformSerifBody
        case .heading:
            let base = UIFont.systemFont(ofSize: 22, weight: .semibold)
            if let serif = base.fontDescriptor.withDesign(.serif) {
                return UIFont(descriptor: serif, size: 22)
            }
            return base
        case .note:
            return UIFont.systemFont(ofSize: 14, weight: .regular)
        case .small:
            return UIFont.systemFont(ofSize: 12, weight: .regular)
        }
    }
}

/// Attributes for one emphasis. Ink only: the wash itself is painted as a
/// chip in `_WashedTextView.draw(_:)`, because a text background attribute
/// fills the whole 31 pt line box and turns a 19 pt word into a slab.
func washAttributes(for emphasis: WordEmphasis) -> [NSAttributedString.Key: Any] {
    switch emphasis {
    case .none:
        return [:]
    case .current:
        return [.foregroundColor: Theme.platformWashForeground]
    case .paused:
        return [
            .foregroundColor: Theme.platformInk,
            .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
            .underlineColor: Theme.platformPausedRing,
        ]
    case .selected:
        return [:]
    case .coincide:
        return [
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: Theme.platformCoincidenceRing,
        ]
    }
}

/// The chip behind one word: fill, and an inset ring when the state has one.
/// Mirrors the macOS `washChip`. The four states are told apart by fill and
/// ring, never by alpha alone.
func washChip(for emphasis: WordEmphasis) -> (fill: UIColor, ring: UIColor?, ringWidth: CGFloat)? {
    switch emphasis {
    case .current:
        return (Theme.platformWashBackground, nil, 0)
    case .paused:
        return (Theme.platformPausedWash, Theme.platformPausedRing, 1.5)
    case .selected:
        return (Theme.platformSelectionWash, nil, 0)
    case .coincide:
        return (Theme.platformSelectionWash, Theme.platformCoincidenceRing, 2)
    case .none:
        return nil
    }
}

/// Keeps the wash word inside the enclosing scroll view. Free function so the
/// representable can call it without owning the subclass type.
@MainActor
func revealWash(in textView: UITextView, anchorFraction: CGFloat = 0.5) {
    (textView as? _WashedTextView)?.revealWash(anchorFraction: anchorFraction)
}

/// A `UITextView` that knows its wash marks and can scroll its enclosing
/// scroll view to them. Mirrors the macOS `_WashedTextView.revealWash`:
/// per-tick, glyph-rect based, with a 32 pt dead band.
final class _WashedTextView: UITextView {
    /// Builds the view on a TextKit 1 stack.
    ///
    /// Do not build it with `init(usingTextLayoutManager:)`. That initializer
    /// leaves this subclass's stored properties zeroed: `washMarkList` holds no
    /// array buffer and `bodyLength` holds no value. Reading either one traps.
    /// That was the reader open crash on device: `_ArrayBuffer.count` on
    /// address `0x10`, SIGSEGV, on the first mark assignment. The frame and
    /// container initializer is a designated initializer, so the Swift defaults
    /// do run, and the wash chip needs TextKit 1 glyph rects anyway.
    static func makeWashView() -> _WashedTextView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer()
        layoutManager.addTextContainer(container)
        return _WashedTextView(frame: .zero, textContainer: container)
    }

    /// UTF-16 length of the block text. Anything past it is the footnote
    /// marker run, which is a target, not a word.
    var bodyLength = 0

    var washMarkList: [WashMark] = []

    /// Replaces the marks and asks for a redraw only when they changed.
    ///
    /// A method, not a `didSet`, for the reason proven by the crash on device:
    /// `Array.==` against the captured `oldValue` inside a `didSet` on a
    /// `UITextView` subclass read a corrupt buffer (`_ArrayBuffer.count` at
    /// address `0x10`, SIGSEGV) on the first assignment, so every reader open
    /// died. The same comparison in an `NSObject` subclass passes, so the trap
    /// is the `oldValue` capture in an Objective-C subclass. A signature keeps
    /// the redraw guard without the captured array.
    func setWashMarks(_ marks: [WashMark]) {
        var hasher = Hasher()
        for mark in marks { hasher.combine(mark) }
        let signature = hasher.finalize()
        washMarkList = marks
        guard signature != washMarkSignature else { return }
        washMarkSignature = signature
        setNeedsDisplay()
    }

    private var washMarkSignature = 0

    /// Opens the footnote attached to the marker run.
    var onTapMarker: (() -> Void)?

    /// The marker's real control. A SwiftUI overlay cannot be used: it is hit
    /// tested in the scroll transform's space, not this view's frame.
    private var markerButton: UIButton?

    override func layoutSubviews() {
        super.layoutSubviews()
        updateMarkerButton()
    }

    private func updateMarkerButton() {
        guard let rect = markerHitRect() else {
            markerButton?.removeFromSuperview()
            markerButton = nil
            return
        }
        let button: UIButton
        if let existing = markerButton {
            button = existing
        } else {
            button = UIButton(type: .custom)
            button.accessibilityIdentifier = AccessibilityID.readerFootnoteMarker
            button.accessibilityLabel = "Footnote"
            button.addTarget(self, action: #selector(markerPressed), for: .touchUpInside)
            addSubview(button)
            markerButton = button
        }
        if button.frame != rect {
            button.frame = rect
        }
    }

    @objc private func markerPressed() {
        onTapMarker?()
    }

    /// `UITextView` exposes its text and drops its subviews from the tree. The
    /// marker control must still reach VoiceOver, so add it explicitly without
    /// replacing the text elements.
    override var accessibilityElements: [Any]? {
        get {
            var elements = super.accessibilityElements ?? []
            if let markerButton, !elements.contains(where: { ($0 as AnyObject) === markerButton }) {
                elements.append(markerButton)
            }
            return elements
        }
        set { super.accessibilityElements = newValue }
    }

    /// Rect of the footnote marker run, in this view's coordinates.
    func markerRect() -> CGRect? {
        guard bodyLength > 0, bodyLength < textStorage.length else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let range = NSRange(location: bodyLength, length: textStorage.length - bodyLength)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var box = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        guard !box.isEmpty else { return nil }
        box.origin.x += textContainerInset.left
        box.origin.y += textContainerInset.top
        return box
    }

    /// The prototype's 44 pt target around the drawn run, not the glyph box.
    func markerHitRect() -> CGRect? {
        guard let hit = markerRect() else { return nil }
        return hit.insetBy(
            dx: -max(0, (44 - hit.width) / 2),
            dy: -max(0, (44 - hit.height) / 2)
        )
    }

    /// Scrolls the enclosing scroll view so the wash word sits at
    /// `anchorFraction` of the viewport. Called from the block that currently
    /// holds the word, so only the visible block ever asks, and only when the
    /// reader is following.
    func revealWash(anchorFraction: CGFloat = 0.5) {
        guard let mark = washMarkList.first(where: { $0.emphasis == .current || $0.emphasis == .paused }),
              mark.range.length > 0,
              let scrollView = enclosingScrollView()
        else { return }

        let glyphRange = layoutManager.glyphRange(forCharacterRange: mark.range, actualCharacterRange: nil)
        // First fragment, not the union box, as on macOS.
        textContainer.layoutManager?.ensureLayout(for: textContainer)
        guard var box = lineFragmentGlyphBoxes(
            for: glyphRange,
            manager: layoutManager,
            container: textContainer
        ).first else { return }
        box.origin.x += textContainerInset.left
        box.origin.y += textContainerInset.top
        let inScroll = convert(box, to: scrollView)

        let maxOffset = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        guard let target = washScrollTarget(
            washMidY: inScroll.midY,
            viewportOriginY: scrollView.bounds.origin.y,
            viewportHeight: scrollView.bounds.height,
            maxOffset: maxOffset,
            anchorFraction: anchorFraction
        ) else { return }
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: target), animated: false)
    }

    private func enclosingScrollView() -> UIScrollView? {
        var view = superview
        while let current = view {
            if let scrollView = current as? UIScrollView { return scrollView }
            view = current.superview
        }
        return nil
    }

    /// The chips go under the text. Painting here runs before the text
    /// system draws the glyphs, so the wash sits behind the ink it marks.
    override func draw(_ rect: CGRect) {
        drawWashChips(in: rect)
        super.draw(rect)
    }

    /// Glyph boxes, in container coordinates, one per line fragment the
    /// glyph range touches. `washFragmentGlyphRanges` owns the split.
    private func lineFragmentGlyphBoxes(
        for glyphRange: NSRange,
        manager: NSLayoutManager,
        container: NSTextContainer
    ) -> [CGRect] {
        var fragmentRanges: [NSRange] = []
        manager.enumerateLineFragments(forGlyphRange: glyphRange) { _, _, _, lineRange, _ in
            fragmentRanges.append(lineRange)
        }
        return washFragmentGlyphRanges(
            markGlyphRange: glyphRange,
            lineFragmentGlyphRanges: fragmentRanges
        ).compactMap { fragmentRange in
            let box = manager.boundingRect(forGlyphRange: fragmentRange, in: container)
            return box.isEmpty ? nil : box
        }
    }

    private func drawWashChips(in rect: CGRect) {
        let storage: NSTextStorage = textStorage
        let manager = layoutManager
        let container = textContainer
        manager.ensureLayout(for: container)
        let origin = CGPoint(x: textContainerInset.left, y: textContainerInset.top)

        for mark in washMarkList {
            guard mark.range.length > 0,
                  NSMaxRange(mark.range) <= storage.length,
                  let chip = washChip(for: mark.emphasis)
            else { continue }

            let glyphRange = manager.glyphRange(forCharacterRange: mark.range, actualCharacterRange: nil)
            // One chip per line fragment the mark touches, as on macOS: the
            // whole-range union box lands between lines for a wrapping slot.
            let glyphBoxes = lineFragmentGlyphBoxes(
                for: glyphRange,
                manager: manager,
                container: container
            )
            guard !glyphBoxes.isEmpty else { continue }

            let font = storage.attribute(.font, at: mark.range.location, effectiveRange: nil) as? UIFont
                ?? UIFont.systemFont(ofSize: 17)
            for glyphBox in glyphBoxes {
                let box = washChipBox(
                    glyphBox: glyphBox,
                    origin: origin,
                    ascender: font.ascender,
                    descender: font.descender
                )
                guard box.intersects(rect) else { continue }

                let path = UIBezierPath(roundedRect: box, cornerRadius: Theme.chipRadius)
                chip.fill.setFill()
                path.fill()

                if let ring = chip.ring {
                    // An inset ring, as the prototype draws it: a shape cue that
                    // survives greyscale, so which word holds the voice never
                    // depends on telling amber from grey amber.
                    let inner = UIBezierPath(
                        roundedRect: box.insetBy(dx: chip.ringWidth / 2, dy: chip.ringWidth / 2),
                        cornerRadius: Theme.chipRadius
                    )
                    ring.setStroke()
                    inner.lineWidth = chip.ringWidth
                    inner.stroke()
                }

                if mark.emphasis == .paused {
                    drawDottedUnderline(in: CGRect(
                        x: box.minX + 3,
                        y: box.minY,
                        width: box.width - 6,
                        height: box.height
                    ), colour: Theme.platformPausedRing, baseline: box.maxY)
                }
            }
        }

        drawMarkerChip(manager: manager, container: container, storage: storage)
    }

    /// The footnote marker's chip, drawn under the superscript run that
    /// follows the block text. The prototype gives the marker its own 26 pt
    /// tile, so the reader can see a target without aiming.
    private func drawMarkerChip(manager: NSLayoutManager, container: NSTextContainer, storage: NSTextStorage) {
        guard bodyLength > 0, bodyLength < storage.length else { return }
        let range = NSRange(location: bodyLength, length: storage.length - bodyLength)
        let glyphRange = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let glyphBox = manager.boundingRect(forGlyphRange: glyphRange, in: container)
        guard !glyphBox.isEmpty else { return }
        let height: CGFloat = 20
        let box = CGRect(
            x: glyphBox.minX + textContainerInset.left - 3,
            y: glyphBox.minY + textContainerInset.top + (glyphBox.height - height) / 2,
            width: glyphBox.width + 6,
            height: height
        )
        Theme.platformMarkerFill.setFill()
        UIBezierPath(roundedRect: box, cornerRadius: 6).fill()
    }

    /// The paused state's second non-colour cue, in place of a text underline
    /// attribute: a dotted rule under the word.
    private func drawDottedUnderline(in box: CGRect, colour: UIColor, baseline: CGFloat) {
        colour.setFill()
        let y = baseline - 1
        var x = box.minX
        while x < box.maxX {
            UIRectFill(CGRect(x: x, y: y, width: 1.5, height: 1.5))
            x += 4
        }
    }
}

/// One paragraph in a non-editable UITextView (TextKit 1).
struct _WashableTextView: UIViewRepresentable {
    var text: String
    var slots: [WordSlot]
    var marks: [WashMark]
    var style: WashableTextStyle
    var tone: WashableTextTone
    var alignment: NSTextAlignment
    var marker: String?
    var followsWash: Bool
    var onTapWord: (WordSlot?, String) -> Void
    var onTapMarker: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let textView = _WashedTextView.makeWashView()
        textView.isEditable = false
        textView.isSelectable = false
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        textView.addGestureRecognizer(tap)
        context.coordinator.view = textView
        context.coordinator.onTapWord = onTapWord
        context.coordinator.onTapMarker = onTapMarker
        context.coordinator.slots = slots
        textView.onTapMarker = onTapMarker
        context.coordinator.rebuildBase(text: text, style: style, tone: tone, alignment: alignment, marker: marker)
        textView.attributedText = context.coordinator.baseText
        context.coordinator.applyMarks(marks)
        textView.bodyLength = (text as NSString).length
        textView.setWashMarks(marks)
        if followsWash {
            context.coordinator.lastRevealedMarks = marks
            DispatchQueue.main.async { revealWash(in: textView) }
        }
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.view = textView
        context.coordinator.onTapWord = onTapWord
        context.coordinator.onTapMarker = onTapMarker
        context.coordinator.bodyLength = (text as NSString).length
        context.coordinator.slots = slots
        (textView as? _WashedTextView)?.onTapMarker = onTapMarker
        if context.coordinator.lastText != text
            || context.coordinator.lastStyle != style
            || context.coordinator.lastTone != tone
            || context.coordinator.lastAlignment != alignment
            || context.coordinator.lastMarker != marker
        {
            context.coordinator.rebuildBase(text: text, style: style, tone: tone, alignment: alignment, marker: marker)
            textView.attributedText = context.coordinator.baseText
            (textView as? _WashedTextView)?.bodyLength = (text as NSString).length
            context.coordinator.lastMarks = []
        }
        context.coordinator.applyMarks(marks)
        (textView as? _WashedTextView)?.setWashMarks(marks)
        if marker != nil, let washed = textView as? _WashedTextView {
            // Layout may not run again when only the marker changed, so place
            // the control once after this update as well.
            DispatchQueue.main.async { washed.setNeedsLayout() }
        }
        if followsWash, marks != context.coordinator.lastRevealedMarks {
            context.coordinator.lastRevealedMarks = marks
            DispatchQueue.main.async { revealWash(in: textView) }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context _: Context) -> CGSize? {
        let width = proposal.width ?? Theme.maxLineWidth
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        // The intrinsic height is the laid-out text. No artificial floor:
        // a small-text row must not carry slack below the glyphs, or the
        // text sits high inside its row (table cells).
        return CGSize(width: width, height: ceil(size.height))
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var view: UITextView?
        var onTapWord: ((WordSlot?, String) -> Void)?
        var onTapMarker: (() -> Void)?
        /// UTF-16 length of the block text, without the marker suffix.
        var bodyLength = 0
        var slots: [WordSlot] = []
        var baseText = NSAttributedString(string: "")
        var lastText: String?
        var lastStyle: WashableTextStyle?
        var lastTone: WashableTextTone?
        var lastAlignment: NSTextAlignment?
        var lastMarker: String?
        var lastMarks: [WashMark] = []
        var lastRevealedMarks: [WashMark] = []

        func rebuildBase(
            text: String,
            style: WashableTextStyle,
            tone: WashableTextTone,
            alignment: NSTextAlignment,
            marker: String?
        ) {
            defer { bodyLength = (text as NSString).length }
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = alignment
            if style == .body {
            // The line box is fixed at 31 pt, so the leading is the
            // difference between the type size and that box. Setting
            // `lineSpacing` as well would add it on top and open the
            // paragraph to 43 pt, which is not the prototype's rhythm.
            paragraph.lineSpacing = 0
            paragraph.minimumLineHeight = ReaderMetrics.bodyLineHeight
            paragraph.maximumLineHeight = ReaderMetrics.bodyLineHeight
            }
            let ink = Theme.platformBaseInk(for: tone)
            let built = NSMutableAttributedString(string: text, attributes: [
                .font: Theme.platformFont(for: style),
                .foregroundColor: ink,
                .paragraphStyle: paragraph,
            ])
            if let marker, !marker.isEmpty {
                built.append(NSAttributedString(string: "\u{2009}" + marker, attributes: [
                    .font: UIFont.systemFont(ofSize: max(10, ReaderMetrics.bodySize - 8), weight: .semibold),
                    .foregroundColor: Theme.platformBrandInk,
                    .baselineOffset: 7,
                    .paragraphStyle: paragraph,
                ]))
            }
            baseText = built
            lastText = text
            lastStyle = style
            lastTone = tone
            lastAlignment = alignment
            lastMarker = marker
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view else { return }
            let point = gesture.location(in: view)
            // The marker's 44 pt target sits over the drawn superscript, and a
            // tap there must open the note rather than look up the last word.
            if let marker = (view as? _WashedTextView)?.markerHitRect(), marker.contains(point) {
                onTapMarker?()
                return
            }
            let layoutManager = view.layoutManager
            let container = view.textContainer
            let index = layoutManager.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            if index >= bodyLength {
                if onTapMarker != nil { onTapMarker?() }
                return
            }
            let nsText = (view.text ?? "") as NSString
            guard let (word, _) = wordAt(nsText, index: index) else { return }
            onTapWord?(slotAt(slots: slots, utf16Index: index), word)
        }

        /// Restores the changed-away ranges to the cached base, then applies
        /// the new marks. Untouched ranges keep their laid-out storage.
        func applyMarks(_ marks: [WashMark]) {
            guard let view, marks != lastMarks else { return }
            let storage = view.textStorage
            guard storage.length == baseText.length else {
                lastMarks = marks
                return
            }
            for mark in lastMarks where !marks.contains(mark) {
                baseText.enumerateAttributes(in: mark.range, options: []) { attributes, subrange, _ in
                    storage.setAttributes(attributes, range: subrange)
                }
            }
            for mark in marks where !lastMarks.contains(mark) {
                storage.addAttributes(washAttributes(for: mark.emphasis), range: mark.range)
            }
            lastMarks = marks
        }
    }
}
#endif
