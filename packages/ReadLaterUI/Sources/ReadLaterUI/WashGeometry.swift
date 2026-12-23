import Foundation
import ReadLaterCore

public struct WashPosition: Hashable, Sendable {
    public var blockID: Int
    public var range: NSRange

    public init(blockID: Int, range: NSRange) {
        self.blockID = blockID
        self.range = range
    }
}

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

public enum WashableTextStyle: Sendable, Hashable {
    case body
    case heading
    case note
    case small
}

public enum WashableTextTone: Sendable, Hashable {
    case ink
    case skip
    case meta
}

struct WashMark: Hashable, Sendable {
    var range: NSRange
    var emphasis: WordEmphasis
}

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

func slotAt(slots: [WordSlot], utf16Index: Int) -> WordSlot? {
    for slot in slots where utf16Index >= slot.range.location && utf16Index < NSMaxRange(slot.range) {
        return slot
    }
    return nil
}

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
