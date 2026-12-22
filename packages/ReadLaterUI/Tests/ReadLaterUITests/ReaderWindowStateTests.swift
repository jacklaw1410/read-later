import ReadLaterCore
@testable import ReadLaterUI
import XCTest

@MainActor
final class ReaderWindowStateTests: XCTestCase {
    private func metrics(
        preparedOverscanFraction: CGFloat = 1,
        hysteresisFraction: CGFloat = 0.25
    ) -> ReaderLayout.Metrics {
        ReaderLayout.Metrics(
            maxLineWidth: 640,
            horizontalGutter: 20,
            verticalPadding: 20,
            bodySize: 19,
            bodyLineHeight: 31,
            titleSize: 28,
            titleLineHeight: 34,
            captionSize: 13,
            captionLineHeight: 18,
            codeSize: 12,
            blockSpacing: 14,
            noteSpacing: 8,
            notesHeadingTopPadding: 18,
            preparedOverscanFraction: preparedOverscanFraction,
            hysteresisFraction: hysteresisFraction,
            minimumOverscan: 80,
            minimumHysteresis: 60
        )
    }

    private func items(
        blockCount: Int,
        blockText: (Int) -> String = { "Block \($0) text." }
    ) -> [ReaderLayoutItem] {
        var result: [ReaderLayoutItem] = [
            ReaderLayoutItem(id: .header, kind: .header, text: "Title\nmeta"),
        ]
        for index in 1...blockCount {
            result.append(ReaderLayoutItem(
                id: .block(index),
                kind: .block(.prose),
                text: blockText(index)
            ))
        }
        return result
    }

    private func layout(
        blockCount: Int = 40,
        anchor: ReaderSlotID? = nil,
        offset: CGFloat = 0,
        blockText: @escaping (Int) -> String = { "Block \($0) text." }
    ) -> ReaderLayout {
        ReaderLayout(
            items: items(blockCount: blockCount, blockText: blockText),
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400,
            offset: offset,
            anchor: anchor
        )
    }

    // MARK: - Visible and prepared ranges

    func testVisibleAndPreparedRangesAreSeparate() {
        let layout = layout()
        let visible = layout.visibleRange
        let prepared = layout.preparedRange

        XCTAssertNotNil(visible)
        XCTAssertNotNil(prepared)
        XCTAssertGreaterThan(prepared!.count, visible!.count)
        XCTAssertTrue(prepared!.contains(visible!.lowerBound))
        XCTAssertTrue(prepared!.contains(visible!.upperBound - 1))
        XCTAssertNotEqual(layout.preparedRange, layout.visibleRange)
    }

    func testSmallScrollInsidePreparedRangeChangesNoMountedIDs() {
        let layout = layout()
        var mounts = ReaderMountState()
        XCTAssertTrue(mounts.reconcile(layout: layout, following: false, direction: .forward))
        while mounts.mountNextChunk() {}
        let initialMounted = mounts.mountedIDs
        let initialPrepared = layout.preparedRange
        let initialVisible = layout.visibleRange
        let initialLayout = layout

        var foundVisibleShiftInsidePrepared = false
        for delta in stride(from: 10, through: 300, by: 10) {
            var candidate = initialLayout
            _ = candidate.setOffset(CGFloat(delta))
            guard candidate.preparedRange == initialPrepared,
                  candidate.visibleRange != initialVisible else { continue }
            foundVisibleShiftInsidePrepared = true
            XCTAssertFalse(mounts.reconcile(
                layout: candidate,
                following: false,
                direction: .forward
            ))
            XCTAssertEqual(mounts.mountedIDs, initialMounted)
            XCTAssertFalse(mounts.hasPending)
            break
        }
        XCTAssertTrue(foundVisibleShiftInsidePrepared)
    }

    // MARK: - Chunked mounting

    func testPreparedSlotsMountInBoundedChunksAcrossTurns() {
        let layout = layout(blockCount: 80)
        var mounts = ReaderMountState()
        XCTAssertTrue(mounts.reconcile(layout: layout, following: false, direction: .forward))
        let visible = Set(layout.visibleIDs)
        XCTAssertTrue(mounts.hasPending)

        var turns = 0
        while mounts.hasPending {
            let before = mounts.mountedIDs
            XCTAssertTrue(mounts.mountNextChunk())
            let added = mounts.mountedIDs.subtracting(before)
            turns += 1
            if turns == 1 {
                let nonVisibleAdded = added.subtracting(visible)
                XCTAssertLessThanOrEqual(
                    nonVisibleAdded.count,
                    ReaderMountState.chunkLimit
                )
            } else {
                XCTAssertLessThanOrEqual(added.count, ReaderMountState.chunkLimit)
            }
        }

        XCTAssertTrue(visible.isSubset(of: mounts.mountedIDs))
        XCTAssertTrue(Set(layout.preparedIDs).isSubset(of: mounts.mountedIDs))
        XCTAssertGreaterThan(turns, 1)
        XCTAssertLessThanOrEqual(
            mounts.mountedIDs.subtracting(Set(layout.preparedIDs)).count,
            1
        )
    }

    func testFirstChunkIncludesEveryVisibleSlotEvenPastChunkLimit() {
        let layout = layout(
            blockCount: 40,
            blockText: { "one line \($0)" }
        )
        let visible = layout.visibleIDs
        XCTAssertGreaterThan(visible.count, ReaderMountState.chunkLimit)
        var mounts = ReaderMountState()
        XCTAssertTrue(mounts.reconcile(layout: layout, following: false, direction: .forward))
        XCTAssertTrue(mounts.mountNextChunk())
        XCTAssertEqual(mounts.mountedIDs, Set(visible))
    }

    func testDirectionOrdersChunksAheadOfVisibleEdge() {
        let forwardLayout = layout(anchor: .block(20))
        let backwardLayout = forwardLayout
        let visible = forwardLayout.visibleRange!

        var forward = ReaderMountState()
        _ = forward.reconcile(layout: forwardLayout, following: false, direction: .forward)
        _ = forward.mountNextChunk()
        let forwardNext = forward.pendingIDs.first.flatMap(forwardLayout.slotIndex(for:))
        XCTAssertNotNil(forwardNext)
        XCTAssertGreaterThanOrEqual(forwardNext!, visible.upperBound)

        var backward = ReaderMountState()
        _ = backward.reconcile(layout: backwardLayout, following: false, direction: .backward)
        _ = backward.mountNextChunk()
        let backwardNext = backward.pendingIDs.first.flatMap(backwardLayout.slotIndex(for:))
        XCTAssertNotNil(backwardNext)
        XCTAssertLessThan(backwardNext!, visible.lowerBound)
    }

    // MARK: - Following prefetch

    func testFollowingPrefetchesNextSlotBeyondPreparedWindow() {
        let layout = layout(anchor: .block(20))
        let prepared = layout.preparedRange!
        XCTAssertLessThan(prepared.upperBound, layout.slots.count)
        let expected = layout.slots[prepared.upperBound].id

        var following = ReaderMountState()
        XCTAssertTrue(following.reconcile(layout: layout, following: true, direction: .forward))
        while following.hasPending {
            _ = following.mountNextChunk()
        }
        XCTAssertTrue(following.mountedIDs.contains(expected))
        XCTAssertLessThanOrEqual(
            following.mountedIDs.count,
            layout.preparedIDs.count + 1
        )

        var notFollowing = ReaderMountState()
        XCTAssertTrue(notFollowing.reconcile(layout: layout, following: false, direction: .forward))
        while notFollowing.hasPending {
            _ = notFollowing.mountNextChunk()
        }
        XCTAssertFalse(notFollowing.mountedIDs.contains(expected))
        XCTAssertEqual(notFollowing.mountedIDs, Set(layout.preparedIDs))
    }

    func testPrefetchedFollowingBlockIsMeasuredBeforeEnteringViewport() {
        var layout = layout(anchor: .block(20))
        let prepared = layout.preparedRange!
        let nextID = layout.slots[prepared.upperBound].id
        let nextIndex = layout.slotIndex(for: nextID)!

        let measured = ReaderSlotMeasurement(height: 240, width: layout.columnWidth)
        let change = layout.recordMeasuredHeights([nextID: measured])
        XCTAssertTrue(change.changed)
        XCTAssertEqual(change.offsetCorrection, 0, accuracy: 0.01)
        XCTAssertEqual(layout.slot(for: nextID)?.height ?? -1, 240, accuracy: 0.01)
        let nextMinY = layout.slots[nextIndex].minY

        _ = layout.scroll(to: nextID)
        XCTAssertEqual(layout.slot(for: nextID)?.height ?? -1, 240, accuracy: 0.01)
        let expectedCorrection = layout.slot(for: nextID)!.minY - nextMinY
        XCTAssertEqual(expectedCorrection, 0, accuracy: 0.01)
        XCTAssertEqual(layout.slot(for: nextID)?.isMeasured, true)
    }

    // MARK: - Height cache and width changes

    func testMeasuredHeightsCacheByBlockIDAndWidth() {
        var layout = layout(blockCount: 10)
        let width = layout.columnWidth
        let first = layout.recordMeasuredHeights([
            .header: ReaderSlotMeasurement(height: 180, width: width),
            .block(1): ReaderSlotMeasurement(height: 220, width: width),
        ])
        XCTAssertTrue(first.changed)
        XCTAssertEqual(layout.measuredHeight(for: .header)!, 180, accuracy: 0.01)
        XCTAssertEqual(layout.measuredHeight(for: .block(1))!, 220, accuracy: 0.01)

        _ = layout.setWidth(300)
        XCTAssertEqual(layout.measuredSlotCount, 0)
        XCTAssertNil(layout.measuredHeight(for: .header))
        XCTAssertNil(layout.measuredHeight(for: .block(1)))

        _ = layout.setWidth(800)
        XCTAssertEqual(layout.columnWidth, width, accuracy: 0.01)
        XCTAssertEqual(layout.measuredHeight(for: .header)!, 180, accuracy: 0.01)
        XCTAssertEqual(layout.measuredHeight(for: .block(1))!, 220, accuracy: 0.01)
        XCTAssertEqual(layout.slot(for: .header)?.isMeasured, true)
    }

    func testUnmountedMeasuredBlockReturnsWithCachedHeight() {
        var layout = layout(blockCount: 30)
        let width = layout.columnWidth
        _ = layout.recordMeasuredHeights([
            .block(2): ReaderSlotMeasurement(height: 260, width: width),
        ])
        XCTAssertTrue(layout.isPrepared(.block(2)))

        _ = layout.scroll(to: .block(27))
        XCTAssertFalse(layout.isPrepared(.block(2)))

        let change = layout.recordMeasuredHeights(
            [.block(27): ReaderSlotMeasurement(height: 200, width: width)]
        )
        XCTAssertTrue(change.changed)
        _ = layout.scroll(to: .block(2))
        XCTAssertTrue(layout.isPrepared(.block(2)))
        XCTAssertEqual(layout.slot(for: .block(2))?.height ?? -1, 260, accuracy: 0.01)
        XCTAssertEqual(layout.slot(for: .block(2))?.isMeasured, true)
    }

    func testWideViewportWidthChangeReusesSameColumnMeasurements() {
        var layout = layout(blockCount: 8)
        let width = layout.columnWidth
        _ = layout.recordMeasuredHeights([
            .header: ReaderSlotMeasurement(height: 170, width: width),
        ])
        XCTAssertEqual(layout.measuredSlotCount, 1)

        _ = layout.setWidth(1100)
        XCTAssertEqual(layout.columnWidth, width, accuracy: 0.01)
        XCTAssertEqual(layout.measuredSlotCount, 1)
        XCTAssertEqual(layout.measuredHeight(for: .header)!, 170, accuracy: 0.01)
    }

    func testStaleWidthMeasurementDoesNotEnterCurrentWidthLayout() {
        var layout = layout(blockCount: 8)
        let oldWidth = layout.columnWidth - 80
        let change = layout.recordMeasuredHeights([
            .header: ReaderSlotMeasurement(height: 999, width: oldWidth),
        ])
        XCTAssertFalse(change.changed)
        XCTAssertNil(layout.measuredHeight(for: .header))
        XCTAssertEqual(layout.slot(for: .header)?.isMeasured, false)

        _ = layout.setWidth(560)
        XCTAssertEqual(layout.columnWidth, oldWidth, accuracy: 0.01)
        XCTAssertEqual(layout.measuredHeight(for: .header) ?? -1, 999, accuracy: 0.01)
        XCTAssertEqual(layout.slot(for: .header)?.isMeasured, true)
    }

    func testScrubCommitPrioritisesAnchorAndFillsVisibleNeighboursWithinBudget() {
        var layout = layout(blockCount: 40, blockText: { _ in "one line" })
        layout.beginScrubbing()
        _ = layout.previewScrub(to: .block(25))
        _ = layout.commitScrub()
        let visibleIDs = Set(layout.visibleIDs)
        XCTAssertGreaterThan(visibleIDs.count, ReaderMountState.chunkLimit)

        var mounts = ReaderMountState()
        XCTAssertTrue(mounts.reconcile(
            layout: layout,
            following: false,
            direction: .forward,
            anchor: .block(25)
        ))
        XCTAssertTrue(mounts.mountNextChunk())
        XCTAssertTrue(mounts.mountedIDs.contains(.block(25)))
        XCTAssertEqual(mounts.mountedIDs.count, ReaderMountState.chunkLimit)
        XCTAssertTrue(mounts.hasPending)
        XCTAssertTrue(mounts.pendingIDs.contains { visibleIDs.contains($0) })

        var turns = 1
        while mounts.hasPending {
            XCTAssertTrue(mounts.mountNextChunk())
            XCTAssertLessThanOrEqual(mounts.mountedIDs.count, ReaderMountState.chunkLimit * (turns + 1))
            turns += 1
        }
        XCTAssertGreaterThan(turns, 1)
        XCTAssertTrue(visibleIDs.isSubset(of: mounts.mountedIDs))
    }

    // MARK: - Scrub coalescing

    func testScrubCoalescerDeliversOnlyNewestTargetPerFrame() {
        var coalescer = ReaderScrubCoalescer()
        XCTAssertFalse(coalescer.submit(.block(1)))
        coalescer.begin()
        XCTAssertTrue(coalescer.submit(.block(1)))
        XCTAssertFalse(coalescer.submit(.block(2)))
        XCTAssertFalse(coalescer.submit(.block(3)))

        let first = coalescer.takeFrame()
        XCTAssertEqual(first?.target, .block(3))
        XCTAssertTrue(first.map { coalescer.isCurrent($0) } ?? false)
        XCTAssertNil(coalescer.takeFrame())
    }

    func testScrubCoalescerCancelsStaleGenerationAndEndReturnsNewestTarget() {
        var coalescer = ReaderScrubCoalescer()
        coalescer.begin()
        XCTAssertTrue(coalescer.submit(.block(1)))
        let first = coalescer.takeFrame()!
        XCTAssertEqual(first.target, .block(1))
        XCTAssertTrue(coalescer.isCurrent(first))

        XCTAssertTrue(coalescer.submit(.block(4)))
        XCTAssertFalse(coalescer.isCurrent(first))
        let next = coalescer.takeFrame()!
        XCTAssertEqual(next.target, .block(4))
        XCTAssertTrue(coalescer.isCurrent(next))

        XCTAssertTrue(coalescer.submit(.block(5)))
        let latest = coalescer.end()
        XCTAssertEqual(latest, .block(5))
        XCTAssertFalse(coalescer.isActive)
        XCTAssertNil(coalescer.takeFrame())
        XCTAssertFalse(coalescer.isCurrent(first))
        XCTAssertFalse(coalescer.isCurrent(next))
    }

    // MARK: - Accessibility window mounting

    func testAccessibilityTargetMountsBeforeVisibleNeighboursWithinBudget() {
        var layout = layout(
            blockCount: 40,
            blockText: { "Block \($0) one line." }
        )
        let target = ReaderSlotID.block(20)
        XCTAssertNotNil(layout.accessibilityTarget(target))
        XCTAssertGreaterThan(layout.visibleIDs.count, 1)

        var mounts = ReaderMountState()
        XCTAssertTrue(mounts.reconcile(
            layout: layout,
            following: false,
            direction: .forward,
            anchor: target
        ))
        XCTAssertTrue(mounts.mountNextChunk())
        XCTAssertTrue(mounts.mountedIDs.contains(target))
        XCTAssertTrue(mounts.hasPending, "visible neighbours fill after the focused target")
    }

    // MARK: - Viewport coalescing

    func testWidthAndLiveResizeReportsCoalesceToLatestSize() {
        var coalescer = ReaderViewportCoalescer()
        XCTAssertTrue(coalescer.submit(width: 800, height: 600, offset: 10))
        XCTAssertFalse(coalescer.submit(width: 700, height: 600, offset: 20))
        XCTAssertFalse(coalescer.submit(width: 640, height: 580, offset: 30))
        let change = coalescer.take()
        XCTAssertEqual(change?.width, 640)
        XCTAssertEqual(change?.height, 580)
        XCTAssertEqual(change?.offset, 30)

        XCTAssertFalse(coalescer.submit(width: 640, height: 580, offset: 50))
        XCTAssertTrue(coalescer.submit(width: 900, height: 580, offset: 60))
        XCTAssertFalse(coalescer.submit(width: 900, height: 580, offset: 70))
        let next = coalescer.take()
        XCTAssertEqual(next?.width, 900)
        XCTAssertEqual(next?.offset, 70)
    }

    func testViewportCoalescerDropsSameSizeTicksWithoutPendingReport() {
        var coalescer = ReaderViewportCoalescer()
        XCTAssertTrue(coalescer.submit(width: 800, height: 600, offset: 0))
        _ = coalescer.take()
        XCTAssertFalse(coalescer.submit(width: 800, height: 600, offset: 300))
        XCTAssertNil(coalescer.pending)
    }
}

private extension ReaderLayout {
    func slotIndex(for id: ReaderSlotID) -> Int? {
        slots.firstIndex { $0.id == id }
    }
}
