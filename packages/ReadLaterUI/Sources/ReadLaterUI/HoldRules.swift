import Foundation

/// Scroll rules that are pure enough for every platform.
public enum HoldRules {
    /// Auto-scroll stops following once the wash is this far from centre.
    /// The same value the reader surface reports as a metric.
    public static let autoScrollTolerance: CGFloat = 140
}

/// When the return-to-wash pill shows. The wash is off-screen and the
/// reader is not following it: paused, or held after a deliberate scroll.
/// Pure so tests cover the rule without a scroll view.
public func shouldShowReturnPill(washVisible: Bool, isHeld: Bool, isPlaying: Bool) -> Bool {
    !washVisible && (isHeld || !isPlaying)
}

/// Decides when a scroll counts as a deliberate move away from the wash.
///
/// Programmatic scrolls arrive as bursts, so one far event never holds.
/// Two consecutive far events hold. A near event resets the count.
public struct HoldDetector: Sendable {
    private var farCount = 0

    public init() {}

    /// Check one scroll event. Return true when this event holds the follow.
    public mutating func scrollEvent(
        distanceFromWash: CGFloat,
        isFollowing: Bool,
        isScrubbing: Bool
    ) -> Bool {
        if isScrubbing { return false }
        guard isFollowing else { return false }
        if abs(distanceFromWash) > HoldRules.autoScrollTolerance {
            farCount += 1
            return farCount >= 2
        }
        farCount = 0
        return false
    }
}
