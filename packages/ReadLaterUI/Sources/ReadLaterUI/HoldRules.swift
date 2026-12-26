import Foundation

public enum HoldRules {
    public static let autoScrollTolerance: CGFloat = 140
}

public func shouldShowWashResumeControl(washVisible: Bool, isPlaying: Bool) -> Bool {
    !washVisible && !isPlaying
}

public struct HoldDetector: Sendable {
    private var baseline: CGFloat?

    public init() {}

    public mutating func endGesture() {
        baseline = nil
    }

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
