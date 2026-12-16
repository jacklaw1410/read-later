/// Utterance and block stepping targets. Pure clamps, so tests pin the
/// edges without a session. Callers resolve the utterance to a word through
/// `firstWordOfUtterance` and the block to a word through `byBlock`.
public enum UnitNavigation {
    /// Target utterance stepping `delta` from `current`. Clamped to the
    /// spoken range. Stepping back while mid-utterance targets the current
    /// utterance so the wash restarts it first. Nil only when nothing spoken.
    public static func clampedUtterance(
        current: Int,
        atFirstWord: Bool,
        delta: Int,
        count: Int
    ) -> Int? {
        guard count > 0 else { return nil }
        let target = delta < 0 && !atFirstWord ? current : current + delta
        return min(max(target, 0), count - 1)
    }

    /// Target block id stepping `delta` through `orderedIDs`. An unknown
    /// current block jumps to the near end in the step direction, so a
    /// lookup tap cannot strand the stepper. Nil only when nothing speaks.
    public static func clampedBlock(currentID: Int?, delta: Int, orderedIDs: [Int]) -> Int? {
        guard !orderedIDs.isEmpty else { return nil }
        guard let currentID, let index = orderedIDs.firstIndex(of: currentID) else {
            return delta > 0 ? orderedIDs.first : orderedIDs.last
        }
        return orderedIDs[min(max(index + delta, 0), orderedIDs.count - 1)]
    }
}
