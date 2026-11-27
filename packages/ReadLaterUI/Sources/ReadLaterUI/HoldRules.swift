import Foundation

/// Scroll rules that are pure enough for every platform.
public enum HoldRules {
    /// Auto-scroll stops following once the reader's gesture has moved the
    /// page this far from where the gesture began. The same value the reader
    /// surface reports as a metric.
    public static let autoScrollTolerance: CGFloat = 140
}

/// When the wash resume control shows: the wash is off-screen and playback is
/// paused. While playing, the Hold resume control covers the held case.
/// Pure so tests cover the rule without a scroll view.
public func shouldShowWashResumeControl(washVisible: Bool, isPlaying: Bool) -> Bool {
    !washVisible && !isPlaying
}

/// Decides when a scroll gesture has moved the page far enough to enter Hold.
///
/// `scrollEvent` records the offset at the first event of a gesture. It holds
/// once the move from that baseline passes the tolerance, in either direction.
/// `endGesture` clears the baseline when the reader's scroll phase ends.
public struct HoldDetector: Sendable {
    private var baseline: CGFloat?

    public init() {}

    /// Clear the baseline when the gesture ends.
    public mutating func endGesture() {
        baseline = nil
    }

    /// Feed the current offset. Return true when this gesture should hold.
    public mutating func scrollEvent(
        offset: CGFloat,
        isDriving: Bool,
        isFollowing: Bool
    ) -> Bool {
        guard isDriving else {
            baseline = nil
            return false
        }
        guard isFollowing else {
            baseline = nil
            return false
        }
        guard let baseline else {
            self.baseline = offset
            return false
        }
        guard abs(offset - baseline) > HoldRules.autoScrollTolerance else { return false }
        self.baseline = nil
        return true
    }
}
