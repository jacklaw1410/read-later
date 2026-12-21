import Foundation

/// Direction the viewport is moving through document order.
enum ReaderScrollDirection: Equatable, Sendable {
    case forward
    case backward
}

/// Pure mounting schedule for the Reader window. Layout owns the visible and
/// prepared ranges; this value owns which slots have actually been handed to
/// SwiftUI and the bounded queue that prepares the rest a few at a time.
struct ReaderMountState: Equatable, Sendable {
    static let chunkLimit = 4

    private(set) var mountedIDs: Set<ReaderSlotID> = []
    private(set) var pendingIDs: [ReaderSlotID] = []
    private(set) var visibleIDs: Set<ReaderSlotID> = []

    var hasPending: Bool { !pendingIDs.isEmpty }

    /// Reconciles the real mounted set with the layout's prepared window. The
    /// following prefetch adds one slot beyond the prepared edge in the scroll
    /// direction so the next Block is mounted and measured while the current
    /// Block still holds the Wash.
    @discardableResult
    mutating func reconcile(
        layout: ReaderLayout,
        following: Bool,
        direction: ReaderScrollDirection
    ) -> Bool {
        let ordered = Self.orderedIDs(
            layout: layout,
            following: following,
            direction: direction
        )
        let target = Set(ordered)
        let retained = mountedIDs.intersection(target)
        var seen = Set<ReaderSlotID>()
        let pending = ordered.filter { id in
            !retained.contains(id) && seen.insert(id).inserted
        }
        let next = ReaderMountState(
            mountedIDs: retained,
            pendingIDs: pending,
            visibleIDs: Set(layout.visibleIDs)
        )
        guard next != self else { return false }
        let planChanged = next.mountedIDs != mountedIDs
            || next.pendingIDs != pendingIDs
        self = next
        return planChanged
    }

    /// Mounts the next bounded group. All visible slots in the pending queue
    /// are included in the same group so viewport navigation never waits for a
    /// later turn; the rest of the group and later groups stay bounded.
    @discardableResult
    mutating func mountNextChunk(limit: Int = ReaderMountState.chunkLimit) -> Bool {
        guard limit > 0, !pendingIDs.isEmpty else { return false }
        var mountedCount = 0
        var added = false
        while !pendingIDs.isEmpty {
            let id = pendingIDs[0]
            let isVisible = visibleIDs.contains(id)
            if mountedCount >= limit && !isVisible { break }
            pendingIDs.removeFirst()
            mountedIDs.insert(id)
            mountedCount += 1
            added = true
        }
        return added
    }

    private static func orderedIDs(
        layout: ReaderLayout,
        following: Bool,
        direction: ReaderScrollDirection
    ) -> [ReaderSlotID] {
        let slots = layout.slots
        let visible = layout.visibleRange
        let prepared = layout.preparedRange
        var ordered: [ReaderSlotID] = []
        var seen = Set<ReaderSlotID>()

        func append(_ ids: [ReaderSlotID]) {
            for id in ids where seen.insert(id).inserted {
                ordered.append(id)
            }
        }

        let visibleIDs = layout.visibleIDs
        append(visibleIDs)

        guard let prepared else {
            return ordered
        }
        let visibleSpan = visible ?? prepared

        func appendRange(_ range: Range<Int>, reversed: Bool = false) {
            guard range.lowerBound >= 0, range.upperBound <= slots.count else { return }
            let ids = slots[range].map(\.id)
            append(reversed ? Array(ids.reversed()) : ids)
        }

        let visibleUpper = max(prepared.lowerBound, min(visibleSpan.upperBound, prepared.upperBound))
        let visibleLower = max(prepared.lowerBound, min(visibleSpan.lowerBound, prepared.upperBound))
        switch direction {
        case .forward:
            appendRange(visibleUpper..<prepared.upperBound)
            if following, slots.indices.contains(prepared.upperBound) {
                append([slots[prepared.upperBound].id])
            }
            appendRange(prepared.lowerBound..<visibleLower, reversed: true)
        case .backward:
            appendRange(prepared.lowerBound..<visibleLower, reversed: true)
            if following, prepared.lowerBound > 0, slots.indices.contains(prepared.lowerBound - 1) {
                append([slots[prepared.lowerBound - 1].id])
            }
            appendRange(visibleUpper..<prepared.upperBound)
        }

        // Keep every prepared ID even if a visible range was clipped or empty.
        appendRange(prepared)
        return ordered
    }
}

/// One coalesced viewport report. Width/live-resize events replace the pending
/// value until the scheduled main-actor turn flushes it.
struct ReaderViewportChange: Equatable, Sendable {
    var width: CGFloat
    var height: CGFloat
    var offset: CGFloat
}

struct ReaderViewportSize: Equatable, Sendable {
    var width: CGFloat
    var height: CGFloat
}

struct ReaderViewportCoalescer: Equatable, Sendable {
    private(set) var lastSize: ReaderViewportSize?
    private(set) var pending: ReaderViewportChange?

    @discardableResult
    mutating func submit(width: CGFloat, height: CGFloat, offset: CGFloat) -> Bool {
        guard width > 0, height > 0 else { return false }
        if var pending {
            pending.width = width
            pending.height = height
            pending.offset = offset
            self.pending = pending
            return false
        }
        if let lastSize,
           abs(width - lastSize.width) <= 0.5,
           abs(height - lastSize.height) <= 0.5 {
            return false
        }
        pending = ReaderViewportChange(width: width, height: height, offset: offset)
        return true
    }

    mutating func take() -> ReaderViewportChange? {
        guard let change = pending else { return nil }
        pending = nil
        lastSize = ReaderViewportSize(width: change.width, height: change.height)
        return change
    }
}
