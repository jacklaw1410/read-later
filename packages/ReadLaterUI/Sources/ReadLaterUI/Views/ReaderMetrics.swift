import Foundation

// MARK: - Reader metrics

/// The reader's line and type measurements, taken from the prototype so the
/// app and the prototype cannot drift apart on the thing a reader feels first.
public enum ReaderMetrics {
    // Type and target values come from `design/tokens.json`, so the reader and
    // the other platforms cannot drift. Only reader geometry stays local here:
    // it describes this surface, not the design language.
    public static let bodySize: CGFloat = Theme.bodySize
    public static let bodyLineHeight: CGFloat = Theme.bodyLine
    public static let bodyLeading: CGFloat = Theme.bodyLineSpacing
    public static let chipSize: CGFloat = Theme.chipSize
    public static let codeSize: CGFloat = Theme.codeSize
    public static let footnoteSize: CGFloat = Theme.captionSize
    public static let footnoteHitTarget: CGFloat = Theme.minTarget
    public static let quoteInset: CGFloat = 14
    public static let quoteBorder: CGFloat = 3
    /// Marker column for list items, wide enough for two-digit ordinals.
    public static let listMarkerGutter: CGFloat = 24
    public static let paragraphGap: CGFloat = 14
    /// Auto-scroll stops following once the reader's gesture has moved the
    /// page this far from where the gesture began.
    public static let autoScrollTolerance: CGFloat = HoldRules.autoScrollTolerance
    /// The wash is drawn half a word ahead of the audio clock so the eye lands
    /// on the word as it is spoken, not after it.
    public static let washLeadWords: Double = 0.5
}
