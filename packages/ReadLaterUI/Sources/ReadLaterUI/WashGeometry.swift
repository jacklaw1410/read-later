import Foundation
import ReadLaterCore

/// Position of the karaoke wash inside one block's text (UTF-16, block space).
public struct WashPosition: Hashable, Sendable {
    public var blockID: Int
    public var range: NSRange

    public init(blockID: Int, range: NSRange) {
        self.blockID = blockID
        self.range = range
    }
}

/// Finds the whole word token around a UTF-16 character index.
func wordAt(_ nsText: NSString, index: Int) -> (String, NSRange)? {
    guard index >= 0, index < nsText.length else { return nil }
    let wordChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'-\u{2019}"))
    func isWordChar(_ i: Int) -> Bool {
        guard i >= 0, i < nsText.length else { return false }
        return wordChars.contains(Unicode.Scalar(nsText.character(at: i)) ?? Unicode.Scalar(0))
    }
    guard isWordChar(index) else { return nil }
    var start = index
    while isWordChar(start - 1) { start -= 1 }
    var end = index
    while isWordChar(end + 1) { end += 1 }
    let range = NSRange(location: start, length: end - start + 1)
    return (nsText.substring(with: range), range)
}

/// Type roles for the platform text view. Only `body` carries the fixed
/// 19/31 line box the wash aligns to. The other roles render skipped or
/// ancillary text and never carry the wash.
public enum WashableTextStyle: Sendable, Hashable {
    case body
    case heading
    case note
    case small
}

/// Ink for the platform text view. Skipped blocks use reduced ink;
/// captions and other meta lines use secondary ink.
public enum WashableTextTone: Sendable, Hashable {
    case ink
    case skip
    case meta
}

/// One marked range inside a text view, with the emphasis to draw.
struct WashMark: Hashable, Sendable {
    var range: NSRange
    var emphasis: WordEmphasis
}

/// Returns the marked ranges for one block: every slot whose emphasis is not
/// `none`. A block normally carries zero to two marks (current/paused word,
/// selected word).
@MainActor
func washMarks(slots: [WordSlot], wordIndex: Int?, playback: PlaybackState, selectedWordIndex: Int?) -> [WashMark] {
    slots.compactMap { slot in
        let emphasis = WashState.emphasis(
            for: slot.index,
            wordIndex: wordIndex,
            isPlaying: playback.isPlaying,
            selectedWordIndex: selectedWordIndex
        )
        guard emphasis.isMarked else { return nil }
        return WashMark(range: slot.range, emphasis: emphasis)
    }
}

/// Finds the tapped slot with the same rule as `SpokenWordNumbering.word(inBlock:)`.
func slotAt(slots: [WordSlot], utf16Index: Int) -> WordSlot? {
    for slot in slots where utf16Index >= slot.range.location && utf16Index < NSMaxRange(slot.range) {
        return slot
    }
    return nil
}

/// Target content offset that puts the wash mid-line at `anchorFraction` of
/// the viewport. Nil when already inside the dead band, so the page does
/// not jitter while the wash moves inside the comfortable middle.
/// Pure so tests cover the dead band without a scroll view.
public func washScrollTarget(
    washMidY: CGFloat,
    viewportOriginY: CGFloat,
    viewportHeight: CGFloat,
    maxOffset: CGFloat,
    anchorFraction: CGFloat = 0.5,
    deadBand: CGFloat = 60
) -> CGFloat? {
    let target = min(max(washMidY - viewportHeight * anchorFraction, 0), maxOffset)
    guard abs(target - viewportOriginY) > deadBand else { return nil }
    return target
}

/// Per-line pieces of one mark's glyph range, in line order.
///
/// A wrapping slot (a long unbroken token, or a whitespace-free CJK run the
/// tokenizer keeps as one slot) spans several line fragments. The chip must
/// be drawn once per fragment, intersected with the mark, never as the union
/// box of the whole glyph range: the union lands between lines. A mark on
/// one line returns exactly itself, so single-line chips are unchanged.
/// Pure so tests pin the split without a text view.
public func washFragmentGlyphRanges(
    markGlyphRange: NSRange,
    lineFragmentGlyphRanges: [NSRange]
) -> [NSRange] {
    guard markGlyphRange.location != NSNotFound, markGlyphRange.length > 0 else {
        return []
    }
    return lineFragmentGlyphRanges.compactMap { fragmentRange in
        guard fragmentRange.location != NSNotFound, fragmentRange.length > 0 else {
            return nil
        }
        let intersection = NSIntersectionRange(markGlyphRange, fragmentRange)
        return intersection.length > 0 ? intersection : nil
    }
}

/// The chip behind one word: the type's own box, not the line box. A washed
/// word is drawn from its font's ascent and descent, so a 19 pt word on a
/// 31 pt line gets a 23 pt chip. Pure so tests pin the word-not-slab rule.
///
/// `verticalNudge` moves the chip down. The line box does not centre the type
/// box: TextKit puts the extra leading above the glyphs. On a 19 pt word in a
/// 31 pt line the baseline sits 26 pt from the glyph box top, so the type box
/// starts 7.9 pt down, not the 4.2 pt that centring gives. A 4 pt nudge puts
/// the chip on the type box. Without it the chip sits high and looks tight
/// below the word.
public func washChipBox(
    glyphBox: CGRect,
    origin: CGPoint,
    ascender: CGFloat,
    descender: CGFloat,
    sidePad: CGFloat = 2,
    verticalNudge: CGFloat = 4
) -> CGRect {
    let height = ascender - descender
    return CGRect(
        x: glyphBox.minX + origin.x - sidePad,
        y: glyphBox.minY + origin.y + (glyphBox.height - height) / 2 + verticalNudge,
        width: glyphBox.width + sidePad * 2,
        height: height
    )
}
