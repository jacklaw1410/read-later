import Foundation
import ReadLaterCore

/// Stable identity for one slot in the Reader document.
enum ReaderSlotID: Hashable, Sendable {
    case header
    case block(Int)
    case notesHeading
    case note(Int)
}

/// The kind of content a slot carries. It drives deterministic height
/// estimation and keeps the layout value independent of SwiftUI.
enum ReaderSlotKind: Equatable, Sendable {
    case header
    case block(BlockKind)
    case notesHeading
    case note
}

/// One measured slot height tagged with the column width that produced it, so
/// stale reports from an earlier layout cannot corrupt the current width.
struct ReaderSlotMeasurement: Equatable, Sendable {
    var height: CGFloat
    var width: CGFloat
}

/// One ordered item supplied to `ReaderLayout`.
struct ReaderLayoutItem: Equatable, Sendable {
    let id: ReaderSlotID
    let kind: ReaderSlotKind
    let text: String
    /// A tracking pixel renders no content, so its estimate is zero until a
    /// real measurement arrives.
    let isTrackingPixel: Bool

    init(
        id: ReaderSlotID,
        kind: ReaderSlotKind,
        text: String,
        isTrackingPixel: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.isTrackingPixel = isTrackingPixel
    }
}

/// Pure vertical geometry and windowed-rendering state for one open Reader
/// document. It owns ordered slots, estimated and measured heights, anchor
/// correction, width invalidation, Wash visibility frames, and scroll targets.
/// It owns no SwiftUI views, platform scroll state, playback state, or Wash
/// state.
struct ReaderLayout: Equatable, Sendable {
    struct Metrics: Equatable, Sendable {
        var maxLineWidth: CGFloat
        var horizontalGutter: CGFloat
        var verticalPadding: CGFloat
        var bodySize: CGFloat
        var bodyLineHeight: CGFloat
        var titleSize: CGFloat
        var titleLineHeight: CGFloat
        var captionSize: CGFloat
        var captionLineHeight: CGFloat
        var codeSize: CGFloat
        var blockSpacing: CGFloat
        var noteSpacing: CGFloat
        var notesHeadingTopPadding: CGFloat
        /// Prepared overscan on each side, as a multiple of viewport height.
        var preparedOverscanFraction: CGFloat = 1
        /// Distance from a mounted edge before the window recentres, as a
        /// multiple of viewport height.
        var hysteresisFraction: CGFloat = 0.25
        /// Minimum prepared and hysteresis distances for very short viewports.
        var minimumOverscan: CGFloat = 80
        var minimumHysteresis: CGFloat = 60
    }

    struct Slot: Equatable, Sendable {
        let id: ReaderSlotID
        let kind: ReaderSlotKind
        let minY: CGFloat
        let height: CGFloat
        let isMeasured: Bool

        var maxY: CGFloat { minY + height }
        var midY: CGFloat { minY + height / 2 }
    }

    struct HeightChange: Equatable, Sendable {
        let changed: Bool
        let offsetCorrection: CGFloat
    }

    private struct MeasurementKey: Hashable, Sendable {
        let id: ReaderSlotID
        let width: CGFloat
    }

    private(set) var items: [ReaderLayoutItem]
    let metrics: Metrics
    private(set) var viewportWidth: CGFloat
    private(set) var viewportHeight: CGFloat
    private(set) var offset: CGFloat
    private(set) var columnWidth: CGFloat
    private(set) var columnOriginX: CGFloat
    private(set) var slots: [Slot]
    private(set) var contentHeight: CGFloat
    /// Indices into `slots` intersecting the viewport.
    private(set) var visibleRange: Range<Int>?
    /// Indices into `slots` intersecting the prepared window, including
    /// overscan, held with hysteresis so small scroll ticks change no IDs.
    private(set) var preparedRange: Range<Int>?
    /// Source-compatible name for the prepared window. Actual mounted slots
    /// are tracked by `ReaderMountState` in the view.
    var mountedRange: Range<Int>? { preparedRange }
    /// Measured heights keyed by both slot ID and column width. Entries for
    /// other widths stay cached so returning to a width restores positions.
    private var measuredHeights: [MeasurementKey: CGFloat]
    private var slotIndexByID: [ReaderSlotID: Int]
    private(set) var isScrubbing: Bool
    private(set) var scrubTarget: ReaderSlotID?
    private(set) var previewOffset: CGFloat?
    private(set) var stickyRange: Range<Int>?
    /// Slot kept fixed while post-Scrub mounts report measured heights.
    private(set) var scrollAnchor: ReaderSlotID?

    init(
        items: [ReaderLayoutItem],
        metrics: Metrics,
        viewportWidth: CGFloat,
        viewportHeight: CGFloat,
        offset: CGFloat = 0,
        anchor: ReaderSlotID? = nil
    ) {
        self.items = items
        self.metrics = metrics
        self.viewportWidth = max(0, viewportWidth)
        self.viewportHeight = max(0, viewportHeight)
        self.offset = 0
        self.columnWidth = 1
        self.columnOriginX = 0
        self.slots = []
        self.contentHeight = 0
        self.visibleRange = nil
        self.preparedRange = nil
        self.measuredHeights = [:]
        self.slotIndexByID = [:]
        self.isScrubbing = false
        self.scrubTarget = nil
        self.previewOffset = nil
        self.stickyRange = nil
        self.scrollAnchor = nil
        rebuildSlots()
        if let anchor, let target = scrollTarget(for: anchor) {
            self.offset = target
        } else {
            self.offset = clampedOffset(max(0, offset))
        }
        refreshRanges(force: true, preserveMounted: false)
    }

    /// Number of slots measured at the current column width.
    var measuredSlotCount: Int {
        slots.lazy.filter(\.isMeasured).count
    }

    var visibleIDs: [ReaderSlotID] {
        guard let range = visibleRange else { return [] }
        return slots[range].map(\.id)
    }

    var preparedIDs: [ReaderSlotID] {
        guard let range = preparedRange else { return [] }
        return slots[range].map(\.id)
    }

    var preparedSlots: [Slot] {
        guard let range = preparedRange else { return [] }
        return Array(slots[range])
    }

    /// Source-compatible aliases for the prepared window.
    var mountedIDs: [ReaderSlotID] { preparedIDs }
    var mountedSlots: [Slot] { preparedSlots }

    func slot(for id: ReaderSlotID) -> Slot? {
        guard let index = slotIndexByID[id] else { return nil }
        return slots[index]
    }

    func measuredHeight(for id: ReaderSlotID) -> CGFloat? {
        measuredHeights[MeasurementKey(id: id, width: columnWidth)]
    }

    func isPrepared(_ id: ReaderSlotID) -> Bool {
        guard let index = slotIndexByID[id], let preparedRange else { return false }
        return preparedRange.contains(index)
    }

    func isMounted(_ id: ReaderSlotID) -> Bool { isPrepared(id) }

    /// Content-space frame for a slot, used by Wash visibility and scrolling.
    func frame(of id: ReaderSlotID) -> CGRect? {
        guard let slot = slot(for: id) else { return nil }
        return CGRect(
            x: columnOriginX,
            y: slot.minY,
            width: columnWidth,
            height: slot.height
        )
    }

    /// Viewport-top offset that centres the slot and clamps to the document.
    func scrollTarget(for id: ReaderSlotID) -> CGFloat? {
        guard let slot = slot(for: id) else { return nil }
        let maxOffset = max(0, contentHeight - viewportHeight)
        return min(max(slot.midY - viewportHeight / 2, 0), maxOffset)
    }

    /// Whether the Wash slot's centre sits inside the viewport. A missing
    /// frame or unmeasured viewport stays visible, matching the old surface.
    func isWashVisible(
        _ id: ReaderSlotID?,
        offset: CGFloat? = nil,
        viewportHeight: CGFloat? = nil
    ) -> Bool {
        guard let id else { return true }
        return ReaderWashVisibility.isVisible(
            washFrame: frame(of: id),
            offset: offset ?? self.offset,
            viewportHeight: viewportHeight ?? self.viewportHeight
        )
    }

    /// Updates viewport size and live scroll offset. A width change keeps the
    /// width-keyed height cache, recomputes estimates for the new column width,
    /// and preserves the top visible reading position around its slot anchor.
    @discardableResult
    mutating func setViewport(width: CGFloat, height: CGFloat, offset: CGFloat) -> Bool {
        let newWidth = max(0, width)
        let newHeight = max(0, height)
        let widthChanged = abs(newWidth - viewportWidth) > 0.5
        let heightChanged = abs(newHeight - viewportHeight) > 0.5
        let reportedOffset = max(0, offset)
        let oldOffset = self.offset
        let oldVisible = visibleRange
        let oldMounted = preparedRange

        if widthChanged {
            let oldMaxOffset = max(0, contentHeight - viewportHeight)
            let liveOldOffset = min(reportedOffset, oldMaxOffset)
            let anchor = topVisibleSlot(at: liveOldOffset)
            let anchorID = anchor?.id
            let anchorDelta = anchor.map { liveOldOffset - $0.minY } ?? 0

            viewportWidth = newWidth
            viewportHeight = newHeight
            rebuildSlots()
            if let anchorID, let newAnchor = slot(for: anchorID) {
                let newOffset = newAnchor.minY + min(max(anchorDelta, 0), newAnchor.height)
                self.offset = clampedOffset(newOffset)
            } else {
                self.offset = clampedOffset(liveOldOffset)
            }
            stickyRange = nil
            scrollAnchor = nil
            refreshRanges(force: true, preserveMounted: false)
            return true
        }

        viewportHeight = newHeight
        self.offset = clampedOffset(reportedOffset)
        refreshRanges(force: false, preserveMounted: false)
        return heightChanged
            || abs(self.offset - oldOffset) > 0.01
            || visibleRange != oldVisible
            || preparedRange != oldMounted
    }

    @discardableResult
    mutating func setWidth(_ width: CGFloat) -> Bool {
        setViewport(width: width, height: viewportHeight, offset: offset)
    }

    /// Updates the scroll offset and advances or recentres the mounted window
    /// only when the visible range crosses a prepared boundary.
    @discardableResult
    mutating func setOffset(_ newOffset: CGFloat) -> Bool {
        let clamped = clampedOffset(max(0, newOffset))
        let oldOffset = offset
        let oldVisible = visibleRange
        let oldMounted = preparedRange
        if abs(clamped - oldOffset) > 0.5 {
            scrollAnchor = nil
        }
        offset = clamped
        refreshRanges(force: false, preserveMounted: false)
        return abs(offset - oldOffset) > 0.01
            || preparedRange != oldMounted
            || visibleRange != oldVisible
    }

    /// Records one batched measurement report from the mounted slots. Returns
    /// the scroll correction needed to keep the top visible slot still.
    @discardableResult
    mutating func recordMeasuredHeight(
        _ height: CGFloat,
        for id: ReaderSlotID
    ) -> HeightChange {
        recordMeasuredHeights([id: ReaderSlotMeasurement(height: height, width: columnWidth)])
    }

    @discardableResult
    mutating func recordMeasuredHeights(_ heights: [ReaderSlotID: CGFloat]) -> HeightChange {
        let measurements = heights.mapValues {
            ReaderSlotMeasurement(height: $0, width: columnWidth)
        }
        return recordMeasuredHeights(measurements)
    }

    @discardableResult
    mutating func recordMeasuredHeights(
        _ measurements: [ReaderSlotID: ReaderSlotMeasurement]
    ) -> HeightChange {
        var changed = false
        let currentWidth = columnWidth
        for (id, measurement) in measurements {
            guard slotIndexByID[id] != nil else { continue }
            let height = max(0, measurement.height)
            let key = MeasurementKey(id: id, width: measurement.width)
            if let existing = measuredHeights[key],
               abs(existing - height) <= 0.5 {
                continue
            }
            measuredHeights[key] = height
            if abs(measurement.width - currentWidth) <= 0.5 {
                changed = true
            }
        }
        guard changed else {
            return HeightChange(changed: false, offsetCorrection: 0)
        }

        let oldOffset = offset
        let oldAnchor = scrollAnchor.flatMap { slot(for: $0) } ?? topVisibleSlot(at: offset)
        let oldAnchorMinY = oldAnchor?.minY
        rebuildSlots()

        if let oldAnchor, let oldAnchorMinY, let newAnchor = slot(for: oldAnchor.id) {
            let correction = newAnchor.minY - oldAnchorMinY
            let desired = offset + correction
            offset = clampedOffset(desired)
        } else {
            offset = clampedOffset(offset)
        }
        let appliedCorrection = offset - oldOffset
        refreshRanges(force: false, preserveMounted: true)
        return HeightChange(changed: true, offsetCorrection: appliedCorrection)
    }

    /// Jumps directly to a slot without mounting blocks between the source and
    /// destination. Returns the centred, clamped target offset.
    @discardableResult
    mutating func scroll(to id: ReaderSlotID) -> CGFloat? {
        guard let target = scrollTarget(for: id) else { return nil }
        if scrollAnchor != id {
            scrollAnchor = nil
        }
        offset = target
        refreshRanges(force: true, preserveMounted: false)
        return target
    }

    /// Prepares a slot targeted by accessibility focus or navigation. An
    /// unmounted target jumps directly to the centred, clamped destination and
    /// becomes the scroll anchor while its height settles. The prepared window
    /// always includes the target and its immediate neighbours so the next
    /// accessibility target is mounted before focus reaches it. Returns the new
    /// offset when the viewport moved.
    @discardableResult
    mutating func accessibilityTarget(_ id: ReaderSlotID, margin: Int = 1) -> CGFloat? {
        guard let index = slotIndexByID[id] else { return nil }
        var movedOffset: CGFloat?
        if !isPrepared(id), let targetOffset = scrollTarget(for: id) {
            scrollAnchor = id
            offset = targetOffset
            refreshRanges(force: true, preserveMounted: false)
            movedOffset = targetOffset
        }
        let padding = max(0, margin)
        let lower = max(0, index - padding)
        let upper = min(slots.count, index + padding + 1)
        guard lower < upper else { return movedOffset }
        let current = preparedRange ?? (lower..<upper)
        var expanded = min(current.lowerBound, lower)..<max(current.upperBound, upper)
        if let visibleRange {
            expanded = min(expanded.lowerBound, visibleRange.lowerBound)..<max(expanded.upperBound, visibleRange.upperBound)
        }
        preparedRange = expanded
        return movedOffset
    }

    /// Clears geometry, measurements, window, and Scrub state for a new
    /// document while keeping the current viewport size.
    mutating func reset(items newItems: [ReaderLayoutItem], anchor: ReaderSlotID? = nil) {
        items = newItems
        measuredHeights.removeAll()
        visibleRange = nil
        preparedRange = nil
        isScrubbing = false
        scrubTarget = nil
        previewOffset = nil
        stickyRange = nil
        scrollAnchor = nil
        rebuildSlots()
        if let anchor, let target = scrollTarget(for: anchor) {
            offset = target
        } else {
            offset = 0
        }
        refreshRanges(force: true, preserveMounted: false)
    }

    // MARK: - Scrub window

    /// Starts a sticky working range around the current mounted area.
    mutating func beginScrubbing() {
        guard !isScrubbing else { return }
        isScrubbing = true
        stickyRange = preparedRange
        scrubTarget = nil
        previewOffset = nil
        scrollAnchor = nil
    }

    /// Coalesces a Scrub preview target without changing the mounted range.
    /// Repeated calls keep only the newest destination. Returns the preview
    /// offset the Reader may show without preparing intermediate blocks.
    @discardableResult
    mutating func previewScrub(to id: ReaderSlotID) -> CGFloat? {
        guard isScrubbing, let target = scrollTarget(for: id) else { return nil }
        scrubTarget = id
        previewOffset = target
        return target
    }

    /// Commits the last previewed destination. The destination window mounts
    /// directly, retaining a bounded sticky range around nearby earlier
    /// previews while the gesture is active.
    @discardableResult
    mutating func commitScrub() -> CGFloat? {
        guard let target = scrubTarget, let targetOffset = scrollTarget(for: target) else {
            return nil
        }
        offset = targetOffset
        scrollAnchor = target
        guard let visible = visibleIndexRange() else {
            scrubTarget = nil
            previewOffset = nil
            return targetOffset
        }
        visibleRange = visible
        let destination = preparedRange(around: visible)
        if isScrubbing, let sticky = stickyRange {
            preparedRange = boundedStickyRange(previous: sticky, destination: destination)
            stickyRange = preparedRange
        } else {
            preparedRange = destination
        }
        scrubTarget = nil
        previewOffset = nil
        return targetOffset
    }

    /// Releases the sticky range after the Scrub gesture ends.
    mutating func endScrubbing() {
        guard isScrubbing else { return }
        isScrubbing = false
        scrubTarget = nil
        previewOffset = nil
        stickyRange = nil
        refreshRanges(force: true, preserveMounted: false)
    }

    // MARK: - Geometry

    private var preparedOverscan: CGFloat {
        max(metrics.minimumOverscan, viewportHeight * metrics.preparedOverscanFraction)
    }

    private var hysteresis: CGFloat {
        max(metrics.minimumHysteresis, viewportHeight * metrics.hysteresisFraction)
    }

    private func clampedOffset(_ candidate: CGFloat) -> CGFloat {
        let maxOffset = max(0, contentHeight - viewportHeight)
        return min(max(candidate, 0), maxOffset)
    }

    private func topVisibleSlot(at offset: CGFloat) -> Slot? {
        guard let index = visibleIndex(at: offset) else { return nil }
        return slots[index]
    }

    private func visibleIndex(at offset: CGFloat) -> Int? {
        guard !slots.isEmpty, viewportHeight > 0 else { return nil }
        let bottom = offset + viewportHeight
        return slots.firstIndex { $0.maxY > offset && $0.minY < bottom }
    }

    private func visibleIndexRange() -> Range<Int>? {
        guard !slots.isEmpty, viewportHeight > 0 else { return nil }
        return indexRange(intersectingMinY: offset, maxY: offset + viewportHeight)
    }

    private func indexRange(intersectingMinY minY: CGFloat, maxY: CGFloat) -> Range<Int>? {
        guard !slots.isEmpty, maxY > minY else { return nil }

        var low = 0
        var high = slots.count
        while low < high {
            let mid = (low + high) / 2
            if slots[mid].maxY > minY {
                high = mid
            } else {
                low = mid + 1
            }
        }
        guard low < slots.count, slots[low].minY < maxY else { return nil }

        var upper = low
        while upper < slots.count, slots[upper].minY < maxY {
            upper += 1
        }
        return low..<upper
    }

    private func preparedRange(around visible: Range<Int>) -> Range<Int> {
        guard !visible.isEmpty else { return visible }
        let top = slots[visible.lowerBound].minY - preparedOverscan
        let bottom = slots[visible.upperBound - 1].maxY + preparedOverscan
        guard let expanded = indexRange(intersectingMinY: top, maxY: bottom) else {
            return visible
        }
        return min(expanded.lowerBound, visible.lowerBound)..<max(expanded.upperBound, visible.upperBound)
    }

    private mutating func refreshRanges(force: Bool, preserveMounted: Bool) {
        let newVisible = visibleIndexRange()
        visibleRange = newVisible
        guard let newVisible else {
            if force { preparedRange = nil }
            return
        }

        let desired = preparedRange(around: newVisible)
        if force || preparedRange == nil {
            preparedRange = desired
            return
        }
        guard let mounted = preparedRange else {
            preparedRange = desired
            return
        }

        let visibleOutside = newVisible.lowerBound < mounted.lowerBound
            || newVisible.upperBound > mounted.upperBound
        if visibleOutside {
            preparedRange = desired
            return
        }
        guard !preserveMounted else { return }

        let mountedTop = slots[mounted.lowerBound].minY
        let mountedBottom = slots[mounted.upperBound - 1].maxY
        let viewTop = offset
        let viewBottom = offset + viewportHeight
        let nearTop = viewTop - mountedTop < hysteresis
            && desired.lowerBound < mounted.lowerBound
        let nearBottom = mountedBottom - viewBottom < hysteresis
            && desired.upperBound > mounted.upperBound
        if nearTop || nearBottom {
            preparedRange = desired
        }
    }

    private func boundedStickyRange(
        previous: Range<Int>,
        destination: Range<Int>
    ) -> Range<Int> {
        guard !previous.isEmpty, !destination.isEmpty else { return destination }
        let previousTop = slots[previous.lowerBound].minY
        let previousBottom = slots[previous.upperBound - 1].maxY
        let destinationTop = slots[destination.lowerBound].minY
        let destinationBottom = slots[destination.upperBound - 1].maxY
        let limit = max(viewportHeight * 3, preparedOverscan)
        if destinationTop > previousBottom + limit || previousTop > destinationBottom + limit {
            return destination
        }

        var lower = min(previous.lowerBound, destination.lowerBound)
        var upper = max(previous.upperBound, destination.upperBound)
        let maxSpan = max(viewportHeight * 4, preparedOverscan * 2)
        while upper - lower > 1,
              slots[upper - 1].maxY - slots[lower].minY > maxSpan {
            let lowerDistance = abs(slots[lower].midY - slots[destination.lowerBound].midY)
            let upperDistance = abs(slots[upper - 1].midY - slots[destination.upperBound - 1].midY)
            if lowerDistance > upperDistance {
                lower += 1
            } else {
                upper -= 1
            }
        }
        return lower..<upper
    }

    private mutating func rebuildSlots() {
        let usableWidth = min(viewportWidth, metrics.maxLineWidth)
        columnWidth = max(1, usableWidth - 2 * metrics.horizontalGutter)
        columnOriginX = (viewportWidth - usableWidth) / 2 + metrics.horizontalGutter

        var rebuilt: [Slot] = []
        rebuilt.reserveCapacity(items.count)
        var indexByID: [ReaderSlotID: Int] = [:]
        indexByID.reserveCapacity(items.count)
        var y = metrics.verticalPadding
        for (index, item) in items.enumerated() {
            let measured = measuredHeights[MeasurementKey(id: item.id, width: columnWidth)]
            let height = measured ?? estimatedHeight(for: item)
            indexByID[item.id] = index
            rebuilt.append(Slot(
                id: item.id,
                kind: item.kind,
                minY: y,
                height: height,
                isMeasured: measured != nil
            ))
            y += height
            if index < items.count - 1 {
                y += spacing(after: item.kind)
            }
        }
        slots = rebuilt
        slotIndexByID = indexByID
        contentHeight = items.isEmpty ? metrics.verticalPadding * 2 : y + metrics.verticalPadding
    }

    private func spacing(after kind: ReaderSlotKind) -> CGFloat {
        switch kind {
        case .notesHeading, .note:
            return metrics.noteSpacing
        case .header, .block:
            return metrics.blockSpacing
        }
    }

    private func estimatedHeight(for item: ReaderLayoutItem) -> CGFloat {
        switch item.kind {
        case .header:
            let parts = item.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let title = parts.first.map(String.init) ?? item.text
            let meta = parts.dropFirst().first.map(String.init) ?? ""
            let titleHeight = textHeight(
                title,
                width: columnWidth,
                fontSize: metrics.titleSize,
                lineHeight: metrics.titleLineHeight
            ) + 8
            let metaHeight = textHeight(
                meta,
                width: columnWidth,
                fontSize: metrics.captionSize,
                lineHeight: metrics.captionLineHeight
            ) + 12
            return titleHeight + metrics.blockSpacing + metaHeight
        case .block(.footnoteMarker), .block(.footnoteBody):
            return 0
        case .block(.figure), .block(.image):
            return item.isTrackingPixel ? 0 : 220
        case .block(.code):
            return textHeight(
                item.text,
                width: max(1, columnWidth - 18),
                fontSize: metrics.codeSize,
                lineHeight: metrics.codeSize * 1.5
            ) + 16
        case .block(.table):
            let rows = max(1, item.text.split(separator: "\n", omittingEmptySubsequences: false).count)
            return CGFloat(rows) * 36 + 44
        case .block(.math):
            return textHeight(
                item.text,
                width: max(1, columnWidth - 18),
                fontSize: metrics.bodySize,
                lineHeight: metrics.bodyLineHeight
            ) + 44
        case .block(.embed):
            return textHeight(
                item.text,
                width: max(1, columnWidth - 18),
                fontSize: metrics.captionSize,
                lineHeight: metrics.captionLineHeight
            ) + 90
        case .block(.nav):
            return textHeight(
                item.text,
                width: columnWidth,
                fontSize: metrics.captionSize,
                lineHeight: metrics.captionLineHeight
            )
        case .block(.heading):
            return textHeight(
                item.text,
                width: columnWidth,
                fontSize: metrics.titleSize * 0.8,
                lineHeight: metrics.bodyLineHeight
            ) + 6
        case .block(.quote), .block(.pullQuote):
            return textHeight(
                item.text,
                width: max(1, columnWidth - 17),
                fontSize: metrics.bodySize,
                lineHeight: metrics.bodyLineHeight
            )
        case .block(.list):
            return textHeight(
                item.text,
                width: max(1, columnWidth - 28),
                fontSize: metrics.bodySize,
                lineHeight: metrics.bodyLineHeight
            )
        case .block:
            return textHeight(
                item.text,
                width: columnWidth,
                fontSize: metrics.bodySize,
                lineHeight: metrics.bodyLineHeight
            )
        case .notesHeading:
            return metrics.notesHeadingTopPadding + metrics.captionLineHeight
                + metrics.noteSpacing + 1
        case .note:
            return textHeight(
                item.text,
                width: columnWidth,
                fontSize: metrics.captionSize + 1,
                lineHeight: metrics.captionLineHeight * 1.4
            )
        }
    }

    private func textHeight(
        _ text: String,
        width: CGFloat,
        fontSize: CGFloat,
        lineHeight: CGFloat
    ) -> CGFloat {
        let averageCharacterWidth = max(1, fontSize * 0.54)
        let charactersPerLine = max(1, Int(width / averageCharacterWidth))
        let explicitLines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        let lines = explicitLines.reduce(0) { partial, line in
            partial + max(1, (line.count + charactersPerLine - 1) / charactersPerLine)
        }
        return CGFloat(max(1, lines)) * lineHeight
    }
}

/// Whether the wash slot sits inside the viewport. Both platforms read the
/// same layout frame and offsets, so the rule lives in one place.
enum ReaderWashVisibility {
    static func isVisible(
        washFrame: CGRect?,
        offset: CGFloat,
        viewportHeight: CGFloat
    ) -> Bool {
        guard let washFrame, viewportHeight > 0 else { return true }
        let onScreen = washFrame.midY - offset
        return onScreen >= 0 && onScreen <= viewportHeight
    }
}
