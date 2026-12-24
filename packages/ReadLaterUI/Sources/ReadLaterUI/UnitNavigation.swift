public enum UnitNavigation {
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

    public static func clampedBlock(currentID: Int?, delta: Int, orderedIDs: [Int]) -> Int? {
        guard !orderedIDs.isEmpty else { return nil }
        guard let currentID, let index = orderedIDs.firstIndex(of: currentID) else {
            return delta > 0 ? orderedIDs.first : orderedIDs.last
        }
        return orderedIDs[min(max(index + delta, 0), orderedIDs.count - 1)]
    }
}
