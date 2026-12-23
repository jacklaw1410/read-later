import Foundation

enum ReaderScrollDirection: Equatable, Sendable {
    case forward
    case backward
}

struct ReaderMountState: Equatable, Sendable {
    static let chunkLimit = 4

    private(set) var mountedIDs: Set<ReaderSlotID> = []
    private(set) var pendingIDs: [ReaderSlotID] = []
    private(set) var visibleIDs: Set<ReaderSlotID> = []
    private(set) var anchorID: ReaderSlotID?

    var hasPending: Bool { !pendingIDs.isEmpty }

    @discardableResult
    mutating func reconcile(
        layout: ReaderLayout,
        following: Bool,
        direction: ReaderScrollDirection,
        anchor: ReaderSlotID? = nil
    ) -> Bool {
        let ordered = Self.orderedIDs(
            layout: layout,
            following: following,
            direction: direction,
            anchor: anchor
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
            visibleIDs: Set(layout.visibleIDs),
            anchorID: anchor
        )
        guard next != self else { return false }
        let planChanged = next.mountedIDs != mountedIDs
            || next.pendingIDs != pendingIDs
        self = next
        return planChanged
    }

    @discardableResult
    mutating func mountNextChunk(limit: Int = ReaderMountState.chunkLimit) -> Bool {
        guard limit > 0, !pendingIDs.isEmpty else { return false }
        if anchorID != nil {
            let count = min(limit, pendingIDs.count)
            let group = pendingIDs.prefix(count)
            pendingIDs.removeFirst(count)
            mountedIDs.formUnion(group)
            if pendingIDs.isEmpty { anchorID = nil }
            return !group.isEmpty
        }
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
        direction: ReaderScrollDirection,
        anchor: ReaderSlotID?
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
        if let anchor {
            append([anchor])
        }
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

        appendRange(prepared)
        return ordered
    }
}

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

struct ReaderScrubFrame: Equatable, Sendable {
    var target: ReaderSlotID
    var generation: UInt64
}

struct ReaderScrubCoalescer: Equatable, Sendable {
    private(set) var isActive = false
    private(set) var generation: UInt64 = 0
    private(set) var latestTarget: ReaderSlotID?
    private(set) var deliveredTarget: ReaderSlotID?
    private(set) var scheduled = false

    mutating func begin() {
        generation &+= 1
        isActive = true
        latestTarget = nil
        deliveredTarget = nil
        scheduled = false
    }

    @discardableResult
    mutating func submit(_ target: ReaderSlotID) -> Bool {
        guard isActive else { return false }
        generation &+= 1
        latestTarget = target
        guard !scheduled else { return false }
        scheduled = true
        return true
    }

    mutating func takeFrame() -> ReaderScrubFrame? {
        guard isActive, scheduled, let target = latestTarget else { return nil }
        latestTarget = nil
        scheduled = false
        deliveredTarget = target
        return ReaderScrubFrame(target: target, generation: generation)
    }

    func isCurrent(_ frame: ReaderScrubFrame) -> Bool {
        isActive && frame.generation == generation
    }

    mutating func end() -> ReaderSlotID? {
        let target = latestTarget ?? deliveredTarget
        generation &+= 1
        isActive = false
        latestTarget = nil
        deliveredTarget = nil
        scheduled = false
        return target
    }
}
