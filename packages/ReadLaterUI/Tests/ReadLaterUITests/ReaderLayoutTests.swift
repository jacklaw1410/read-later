import ReadLaterCore
@testable import ReadLaterUI
import XCTest

@MainActor
final class ReaderLayoutTests: XCTestCase {
    private let longText = String(repeating: "word ", count: 80)

    private func metrics(
        bodyLineHeight: CGFloat = 31,
        preparedOverscanFraction: CGFloat = 1,
        hysteresisFraction: CGFloat = 0.25,
        minimumOverscan: CGFloat = 80,
        minimumHysteresis: CGFloat = 60
    ) -> ReaderLayout.Metrics {
        ReaderLayout.Metrics(
            maxLineWidth: 640,
            horizontalGutter: 20,
            verticalPadding: 20,
            bodySize: 19,
            bodyLineHeight: bodyLineHeight,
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
            minimumOverscan: minimumOverscan,
            minimumHysteresis: minimumHysteresis
        )
    }

    private func items(
        blockCount: Int,
        noteCount: Int = 0,
        blockText: ((Int) -> String)? = nil
    ) -> [ReaderLayoutItem] {
        var result: [ReaderLayoutItem] = [
            ReaderLayoutItem(
                id: .header,
                kind: .header,
                text: "A long title\nhttps://example.com · 1000 words · 0 skipped"
            )
        ]
        for index in 1...blockCount {
            result.append(ReaderLayoutItem(
                id: .block(index),
                kind: .block(.prose),
                text: blockText?(index) ?? "\(longText) \(index)"
            ))
        }
        if noteCount > 0 {
            result.append(ReaderLayoutItem(id: .notesHeading, kind: .notesHeading, text: "Notes"))
            for index in 0..<noteCount {
                result.append(ReaderLayoutItem(
                    id: .note(1000 + index),
                    kind: .note,
                    text: "Footnote body \(index) with a few words."
                ))
            }
        }
        return result
    }

    func testSlotsCoverHeaderBlocksNotesAndContentHeight() {
        let layout = ReaderLayout(
            items: items(blockCount: 2, noteCount: 2),
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        XCTAssertEqual(layout.slots.map(\.id), [
            .header,
            .block(1),
            .block(2),
            .notesHeading,
            .note(1000),
            .note(1001),
        ])
        let header = layout.slot(for: .header)!
        let block1 = layout.slot(for: .block(1))!
        let block2 = layout.slot(for: .block(2))!
        let notes = layout.slot(for: .notesHeading)!
        let note0 = layout.slot(for: .note(1000))!
        let note1 = layout.slot(for: .note(1001))!

        XCTAssertEqual(header.minY, 20, accuracy: 0.01)
        XCTAssertEqual(block1.minY, header.maxY + 14, accuracy: 0.01)
        XCTAssertEqual(block2.minY, block1.maxY + 14, accuracy: 0.01)
        XCTAssertEqual(notes.minY, block2.maxY + 14, accuracy: 0.01)
        XCTAssertEqual(note0.minY, notes.maxY + 8, accuracy: 0.01)
        XCTAssertEqual(note1.minY, note0.maxY + 8, accuracy: 0.01)
        XCTAssertEqual(layout.contentHeight, note1.maxY + 20, accuracy: 0.01)
        XCTAssertFalse(header.isMeasured)

        XCTAssertEqual(layout.columnWidth, 600, accuracy: 0.01)
        XCTAssertEqual(layout.columnOriginX, 100, accuracy: 0.01)
        XCTAssertEqual(layout.frame(of: .block(1))?.minY, block1.minY)
        XCTAssertEqual(layout.frame(of: .block(1))?.height, block1.height)
        XCTAssertNil(layout.frame(of: .block(999)))
    }

    func testEstimatesAreDeterministicAndWidthSensitive() {
        let layoutA = ReaderLayout(
            items: items(blockCount: 4),
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        let layoutB = ReaderLayout(
            items: items(blockCount: 4),
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        XCTAssertEqual(layoutA.slots, layoutB.slots)
        XCTAssertEqual(layoutA.contentHeight, layoutB.contentHeight)

        let narrow = ReaderLayout(
            items: items(blockCount: 4),
            metrics: metrics(),
            viewportWidth: 300,
            viewportHeight: 400
        )
        XCTAssertEqual(narrow.columnWidth, 260, accuracy: 0.01)
        XCTAssertEqual(narrow.columnOriginX, 20, accuracy: 0.01)
        XCTAssertGreaterThan(
            narrow.slot(for: .block(1))!.height,
            layoutA.slot(for: .block(1))!.height
        )
    }

    func testTrackingPixelEstimatesZeroUntilMeasured() {
        let pixel = ReaderLayoutItem(
            id: .block(2),
            kind: .block(.image),
            text: "tracking",
            isTrackingPixel: true
        )
        var layout = ReaderLayout(
            items: [
                ReaderLayoutItem(id: .header, kind: .header, text: "Title\nmeta"),
                ReaderLayoutItem(id: .block(1), kind: .block(.prose), text: "Hello"),
                pixel,
            ],
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        XCTAssertEqual(layout.slot(for: .block(2))?.height ?? -1, 0)
        let change = layout.recordMeasuredHeight(0, for: .block(2))
        XCTAssertTrue(change.changed)
        XCTAssertEqual(layout.slot(for: .block(2))?.isMeasured, true)
    }

    func testInitialWindowAtTopIsBounded() {
        let all = items(blockCount: 40)
        let layout = ReaderLayout(
            items: all,
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        let visible = layout.visibleIDs
        let mounted = layout.mountedIDs
        XCTAssertEqual(visible.first, .header)
        XCTAssertTrue(visible.allSatisfy { mounted.contains($0) })
        XCTAssertTrue(mounted.contains(.header))
        XCTAssertFalse(mounted.contains(.block(40)))
        XCTAssertLessThan(mounted.count, all.count / 4)
    }

    func testDeepAnchorMountsAroundAnchorNotFromTop() {
        let all = items(blockCount: 40)
        let layout = ReaderLayout(
            items: all,
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400,
            anchor: .block(30)
        )
        XCTAssertEqual(layout.offset, layout.scrollTarget(for: .block(30)) ?? -1, accuracy: 0.01)
        XCTAssertGreaterThan(layout.offset, 0)
        let mounted = layout.mountedIDs
        XCTAssertTrue(mounted.contains(.block(30)))
        XCTAssertFalse(mounted.contains(.header))
        XCTAssertFalse(mounted.contains(.block(1)))
        XCTAssertFalse(mounted.contains(.block(40)))
        XCTAssertLessThan(mounted.count, all.count / 4)
        XCTAssertTrue(layout.visibleIDs.contains(.block(30)))
    }

    func testScrollCrossesWindowBoundaryWithHysteresis() {
        let all = items(blockCount: 40)
        var layout = ReaderLayout(
            items: all,
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        let initialRange = layout.mountedRange!
        let initialIDs = layout.mountedIDs
        XCTAssertEqual(initialRange.lowerBound, 0)

        for offset in stride(from: CGFloat(0), through: 60, by: 15) {
            _ = layout.setOffset(offset)
            XCTAssertEqual(layout.mountedIDs, initialIDs)
        }

        let mountedBottom = layout.slots[initialRange.upperBound - 1].maxY
        let hysteresis = max(metrics().minimumHysteresis, 400 * 0.25)
        let triggerOffset = mountedBottom - 400 + hysteresis / 2
        _ = layout.setOffset(triggerOffset)
        let newRange = layout.mountedRange!
        XCTAssertGreaterThan(newRange.upperBound, initialRange.upperBound)
        XCTAssertLessThan(layout.mountedIDs.count, all.count / 2)
        XCTAssertFalse(layout.mountedIDs.contains(.block(40)))
        XCTAssertTrue(layout.visibleIDs.allSatisfy { layout.isMounted($0) })
    }

    func testFarJumpExcludesIntermediateSlots() {
        let all = items(blockCount: 40)
        var layout = ReaderLayout(
            items: all,
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        let target = layout.scroll(to: .block(35))
        XCTAssertEqual(target ?? -1, layout.scrollTarget(for: .block(35)) ?? -1, accuracy: 0.01)
        XCTAssertEqual(layout.offset, target ?? -1, accuracy: 0.01)
        let mounted = layout.mountedIDs
        XCTAssertTrue(mounted.contains(.block(35)))
        XCTAssertFalse(mounted.contains(.header))
        XCTAssertFalse(mounted.contains(.block(1)))
        XCTAssertFalse(mounted.contains(.block(20)))
        XCTAssertLessThan(mounted.count, all.count / 4)
    }

    func testMeasuredHeightAboveViewportPreservesAnchor() {
        var layout = ReaderLayout(
            items: items(blockCount: 20),
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        let header = layout.slot(for: .header)!
        let block1 = layout.slot(for: .block(1))!
        _ = layout.setOffset(block1.minY + 10)
        XCTAssertEqual(layout.visibleIDs.first, .block(1))

        let oldOffset = layout.offset
        let oldBlock1MinY = layout.slot(for: .block(1))!.minY
        let oldMounted = layout.mountedIDs
        let newHeaderHeight = header.height + 120

        let change = layout.recordMeasuredHeights([.header: newHeaderHeight])
        XCTAssertTrue(change.changed)
        XCTAssertEqual(change.offsetCorrection, 120, accuracy: 0.01)
        XCTAssertEqual(layout.slot(for: .header)?.height, newHeaderHeight)
        XCTAssertEqual(layout.slot(for: .header)?.isMeasured, true)
        XCTAssertEqual(layout.offset, oldOffset + 120, accuracy: 0.01)
        XCTAssertEqual(
            layout.slot(for: .block(1))!.minY - layout.offset,
            oldBlock1MinY - oldOffset,
            accuracy: 0.01
        )
        XCTAssertEqual(layout.mountedIDs, oldMounted)

        let unchanged = layout.recordMeasuredHeights([.header: newHeaderHeight])
        XCTAssertFalse(unchanged.changed)
        XCTAssertEqual(unchanged.offsetCorrection, 0)

        let block1Height = layout.slot(for: .block(1))!.height
        let block2Height = layout.slot(for: .block(2))!.height
        let offsetBefore = layout.offset
        let batch = layout.recordMeasuredHeights([
            .block(1): block1Height + 50,
            .block(2): block2Height + 30,
        ])
        XCTAssertTrue(batch.changed)
        XCTAssertEqual(batch.offsetCorrection, 0, accuracy: 0.01)
        XCTAssertEqual(layout.offset, offsetBefore, accuracy: 0.01)
        XCTAssertEqual(layout.measuredSlotCount, 3)
    }

    func testWidthChangeInvalidatesMeasurementsAndPreservesAnchor() {
        var layout = ReaderLayout(
            items: items(blockCount: 20),
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        let block1 = layout.slot(for: .block(1))!
        _ = layout.setOffset(block1.minY + 20)
        _ = layout.recordMeasuredHeight(260, for: .header)
        _ = layout.recordMeasuredHeight(240, for: .block(1))
        XCTAssertEqual(layout.measuredSlotCount, 2)

        let topID = layout.visibleIDs.first!
        let topSlot = layout.slot(for: topID)!
        let relativeTop = layout.offset - topSlot.minY
        let oldBlock2Height = layout.slot(for: .block(2))!.height

        XCTAssertTrue(layout.setWidth(300))
        XCTAssertEqual(layout.viewportWidth, 300)
        XCTAssertEqual(layout.columnWidth, 260, accuracy: 0.01)
        XCTAssertEqual(layout.measuredSlotCount, 0)
        XCTAssertNil(layout.measuredHeight(for: .header))
        XCTAssertTrue(layout.slots.allSatisfy { !$0.isMeasured })
        XCTAssertEqual(layout.visibleIDs.first, topID)
        XCTAssertEqual(layout.offset - layout.slot(for: topID)!.minY, relativeTop, accuracy: 0.5)
        XCTAssertGreaterThan(layout.slot(for: .block(2))!.height, oldBlock2Height)
    }

    func testScrollTargetIsCentredAndClamped() {
        let layout = ReaderLayout(
            items: items(blockCount: 20, noteCount: 2),
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        let header = layout.slot(for: .header)!
        XCTAssertEqual(layout.scrollTarget(for: .header), 0)
        XCTAssertGreaterThanOrEqual(layout.scrollTarget(for: .header) ?? -1, 0)

        let middle = layout.slot(for: .block(10))!
        let middleTarget = layout.scrollTarget(for: .block(10))!
        XCTAssertEqual(middleTarget, middle.midY - 200, accuracy: 0.01)

        let last = layout.slot(for: .note(1001))!
        let maxOffset = max(0, layout.contentHeight - 400)
        XCTAssertEqual(layout.scrollTarget(for: .note(1001)) ?? -1, maxOffset, accuracy: 0.01)
        XCTAssertLessThan(last.midY, layout.contentHeight)
        XCTAssertNil(layout.scrollTarget(for: .block(999)))
        XCTAssertTrue(header.height > 0)
    }

    func testWashVisibilityUsesLayoutFrameAndEdges() {
        var layout = ReaderLayout(
            items: items(blockCount: 20),
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        XCTAssertTrue(layout.isWashVisible(.block(1)))
        let block1 = layout.slot(for: .block(1))!
        _ = layout.setOffset(block1.maxY + 200)
        XCTAssertFalse(layout.isWashVisible(.block(1)))
        XCTAssertTrue(layout.isWashVisible(nil))

        let frame = CGRect(x: 0, y: 0, width: 100, height: 20)
        XCTAssertTrue(ReaderWashVisibility.isVisible(washFrame: nil, offset: 0, viewportHeight: 400))
        XCTAssertTrue(ReaderWashVisibility.isVisible(washFrame: frame, offset: 10, viewportHeight: 400))
        XCTAssertFalse(ReaderWashVisibility.isVisible(washFrame: frame, offset: 10.5, viewportHeight: 400))
        XCTAssertFalse(ReaderWashVisibility.isVisible(washFrame: frame, offset: 400.1, viewportHeight: 400))
        XCTAssertFalse(ReaderWashVisibility.isVisible(washFrame: frame, offset: 11, viewportHeight: 400))
        XCTAssertTrue(ReaderWashVisibility.isVisible(washFrame: frame, offset: 0, viewportHeight: 0))
    }

    func testResetClearsMeasurementsGeometryAndWindow() {
        var layout = ReaderLayout(
            items: items(blockCount: 20),
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        _ = layout.recordMeasuredHeight(140, for: .header)
        _ = layout.setOffset(1200)
        XCTAssertEqual(layout.measuredSlotCount, 1)

        let newItems = [
            ReaderLayoutItem(id: .header, kind: .header, text: "New\nmeta"),
            ReaderLayoutItem(id: .block(99), kind: .block(.code), text: "let x = 1"),
        ]
        layout.reset(items: newItems)
        XCTAssertEqual(layout.slots.map(\.id), [.header, .block(99)])
        XCTAssertEqual(layout.measuredSlotCount, 0)
        XCTAssertEqual(layout.offset, 0)
        XCTAssertFalse(layout.mountedIDs.contains(.header) && layout.mountedIDs.contains(.block(1)))
        XCTAssertTrue(layout.mountedIDs.contains(.header))
        XCTAssertTrue(layout.mountedIDs.contains(.block(99)))
    }

    func testScrubPreviewCoalescesWithoutMountingIntermediateWindows() {
        let scrubMetrics = metrics(
            bodyLineHeight: 300,
            preparedOverscanFraction: 0,
            hysteresisFraction: 0,
            minimumOverscan: 0,
            minimumHysteresis: 0
        )
        let all = items(blockCount: 40) { _ in "one line" }
        var layout = ReaderLayout(
            items: all,
            metrics: scrubMetrics,
            viewportWidth: 800,
            viewportHeight: 400
        )
        layout.beginScrubbing()
        XCTAssertTrue(layout.isScrubbing)
        let beforeMounted = layout.mountedIDs
        let beforeOffset = layout.offset

        let firstPreview = layout.previewScrub(to: .block(5))
        XCTAssertNotNil(firstPreview)
        let secondPreview = layout.previewScrub(to: .block(25))
        XCTAssertEqual(secondPreview, layout.scrollTarget(for: .block(25)))
        XCTAssertEqual(layout.scrubTarget, .block(25))
        XCTAssertEqual(layout.previewOffset, secondPreview)
        XCTAssertEqual(layout.mountedIDs, beforeMounted)
        XCTAssertEqual(layout.offset, beforeOffset)

        let committed = layout.commitScrub()
        XCTAssertEqual(committed, secondPreview)
        XCTAssertEqual(layout.offset, secondPreview ?? -1, accuracy: 0.01)
        XCTAssertNil(layout.previewOffset)
        XCTAssertTrue(layout.mountedIDs.contains(.block(25)))
        XCTAssertFalse(layout.mountedIDs.contains(.block(1)))
        XCTAssertFalse(layout.mountedIDs.contains(.block(5)))
        XCTAssertFalse(layout.mountedIDs.contains(.block(15)))
        XCTAssertLessThan(layout.mountedIDs.count, all.count / 2)
        XCTAssertNotNil(layout.stickyRange)
    }

    func testScrubBackAndForthKeepsStickyRangeThenReleasesIt() {
        let scrubMetrics = metrics(
            bodyLineHeight: 300,
            preparedOverscanFraction: 0,
            hysteresisFraction: 0,
            minimumOverscan: 0,
            minimumHysteresis: 0
        )
        let all = items(blockCount: 40) { _ in "one line" }
        var layout = ReaderLayout(
            items: all,
            metrics: scrubMetrics,
            viewportWidth: 800,
            viewportHeight: 400,
            anchor: .block(2)
        )
        layout.beginScrubbing()
        XCTAssertTrue(layout.mountedIDs.contains(.block(2)))

        _ = layout.previewScrub(to: .block(4))
        _ = layout.commitScrub()
        XCTAssertTrue(layout.mountedIDs.contains(.block(2)))
        XCTAssertTrue(layout.mountedIDs.contains(.block(4)))
        let stickyCount = layout.mountedIDs.count
        XCTAssertNotNil(layout.stickyRange)

        _ = layout.previewScrub(to: .block(3))
        _ = layout.commitScrub()
        XCTAssertTrue(layout.mountedIDs.contains(.block(2)))
        XCTAssertTrue(layout.mountedIDs.contains(.block(4)))
        XCTAssertLessThanOrEqual(layout.mountedIDs.count, stickyCount + 2)

        XCTAssertTrue(layout.visibleIDs.contains(.block(3)))
        layout.endScrubbing()
        XCTAssertFalse(layout.isScrubbing)
        XCTAssertNil(layout.stickyRange)
        XCTAssertNil(layout.previewOffset)
        XCTAssertLessThanOrEqual(layout.mountedIDs.count, stickyCount)
    }

    func testScrubDestinationStaysFixedAcrossHeightCorrectionAndRevisitIsCached() {
        let scrubMetrics = metrics(
            bodyLineHeight: 300,
            preparedOverscanFraction: 0,
            hysteresisFraction: 0,
            minimumOverscan: 0,
            minimumHysteresis: 0
        )
        let all = items(blockCount: 40) { _ in "one line" }
        var layout = ReaderLayout(
            items: all,
            metrics: scrubMetrics,
            viewportWidth: 800,
            viewportHeight: 400,
            anchor: .block(2)
        )
        layout.beginScrubbing()
        _ = layout.previewScrub(to: .block(5))
        _ = layout.commitScrub()
        let target = ReaderSlotID.block(5)
        let targetSlot = layout.slot(for: target)!
        let above = layout.slots.last { $0.maxY <= targetSlot.minY + 0.01 }!
        let screenBefore = targetSlot.minY - layout.offset

        let newHeight = above.height + 180
        let change = layout.recordMeasuredHeights([
            above.id: ReaderSlotMeasurement(height: newHeight, width: layout.columnWidth),
        ])
        XCTAssertTrue(change.changed)
        XCTAssertGreaterThan(change.offsetCorrection, 0)
        let movedSlot = layout.slot(for: target)!
        XCTAssertEqual(movedSlot.minY - layout.offset, screenBefore, accuracy: 0.5)

        let repeatChange = layout.recordMeasuredHeights([
            above.id: ReaderSlotMeasurement(height: newHeight, width: layout.columnWidth),
        ])
        XCTAssertFalse(repeatChange.changed)
        XCTAssertEqual(repeatChange.offsetCorrection, 0)
        XCTAssertEqual(layout.slot(for: target)!.minY - layout.offset, screenBefore, accuracy: 0.5)

        layout.endScrubbing()
        _ = layout.recordMeasuredHeights([
            above.id: ReaderSlotMeasurement(height: newHeight + 80, width: layout.columnWidth),
        ])
        XCTAssertEqual(layout.slot(for: target)!.minY - layout.offset, screenBefore, accuracy: 0.5)
    }

    func testFollowingScrollKeepsTargetCenteredAcrossHeightCorrection() {
        let scrollMetrics = metrics(
            bodyLineHeight: 300,
            preparedOverscanFraction: 0,
            hysteresisFraction: 0,
            minimumOverscan: 0,
            minimumHysteresis: 0
        )
        let all = items(blockCount: 40) { _ in "one line" }
        var layout = ReaderLayout(
            items: all,
            metrics: scrollMetrics,
            viewportWidth: 800,
            viewportHeight: 400,
            anchor: .block(2)
        )
        let target = ReaderSlotID.block(20)
        XCTAssertNotNil(layout.scroll(to: target))
        let centerBefore = layout.slot(for: target)!.midY - layout.offset
        let change = layout.recordMeasuredHeights([
            target: ReaderSlotMeasurement(height: layout.slot(for: target)!.height + 180, width: layout.columnWidth),
        ])
        XCTAssertTrue(change.changed)
        XCTAssertGreaterThan(change.offsetCorrection, 0)
        XCTAssertEqual(layout.slot(for: target)!.midY - layout.offset, centerBefore, accuracy: 0.5)
    }

    func testFollowingScrollRecentersAfterReportedOffsetRounding() {
        let scrollMetrics = metrics(
            preparedOverscanFraction: 0,
            hysteresisFraction: 0,
            minimumOverscan: 0,
            minimumHysteresis: 0
        )
        let all = items(blockCount: 40) { _ in "one line" }
        var layout = ReaderLayout(
            items: all,
            metrics: scrollMetrics,
            viewportWidth: 800,
            viewportHeight: 400,
            anchor: .block(2)
        )
        let target = ReaderSlotID.block(20)
        XCTAssertNotNil(layout.scroll(to: target))
        let centered = layout.offset
        _ = layout.setViewport(width: 800, height: 400, offset: centered + 0.4)
        XCTAssertEqual(layout.offset, centered + 0.4, accuracy: 0.01)

        let change = layout.recordMeasuredHeights([
            target: ReaderSlotMeasurement(height: layout.slot(for: target)!.height + 180, width: layout.columnWidth),
        ])
        XCTAssertTrue(change.changed)
        XCTAssertEqual(layout.slot(for: target)!.midY - layout.offset, 200, accuracy: 0.01)
    }

    func testViewportReportBeyondHalfPointClearsScrollAnchor() {
        let scrollMetrics = metrics(
            preparedOverscanFraction: 0,
            hysteresisFraction: 0,
            minimumOverscan: 0,
            minimumHysteresis: 0
        )
        let all = items(blockCount: 40) { _ in "one line" }
        var layout = ReaderLayout(
            items: all,
            metrics: scrollMetrics,
            viewportWidth: 800,
            viewportHeight: 400,
            anchor: .block(2)
        )
        let target = ReaderSlotID.block(20)
        XCTAssertNotNil(layout.scroll(to: target))
        _ = layout.setViewport(width: 800, height: 400, offset: layout.offset - 2)
        XCTAssertNil(layout.scrollAnchor)
    }

    func testScrubFarJumpDropsOldStickyRange() {
        let scrubMetrics = metrics(
            bodyLineHeight: 300,
            preparedOverscanFraction: 0,
            hysteresisFraction: 0,
            minimumOverscan: 0,
            minimumHysteresis: 0
        )
        let all = items(blockCount: 40) { _ in "one line" }
        var layout = ReaderLayout(
            items: all,
            metrics: scrubMetrics,
            viewportWidth: 800,
            viewportHeight: 400,
            anchor: .block(2)
        )
        layout.beginScrubbing()
        XCTAssertTrue(layout.mountedIDs.contains(.block(2)))
        let target = layout.previewScrub(to: .block(30))
        XCTAssertEqual(layout.commitScrub(), target)
        XCTAssertTrue(layout.mountedIDs.contains(.block(30)))
        XCTAssertFalse(layout.mountedIDs.contains(.block(2)))
        XCTAssertFalse(layout.mountedIDs.contains(.block(15)))
        XCTAssertLessThan(layout.mountedIDs.count, all.count / 4)
    }

    func testAccessibilityTargetMountsOffScreenBlockAndImmediateNeighbours() {
        var layout = ReaderLayout(
            items: items(blockCount: 40),
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        let target = ReaderSlotID.block(30)
        XCTAssertFalse(layout.isPrepared(target))

        let moved = layout.accessibilityTarget(target)
        XCTAssertNotNil(moved)
        XCTAssertTrue(layout.isPrepared(target))
        XCTAssertTrue(layout.isPrepared(.block(29)))
        XCTAssertTrue(layout.isPrepared(.block(31)))
        XCTAssertTrue(layout.visibleIDs.contains(target))
        let slot = layout.slot(for: target)!
        XCTAssertGreaterThanOrEqual(slot.minY, layout.offset - 0.01)
        XCTAssertLessThanOrEqual(slot.maxY, layout.offset + 400 + 0.01)

        var mounts = ReaderMountState()
        XCTAssertTrue(mounts.reconcile(
            layout: layout,
            following: false,
            direction: .forward,
            anchor: target
        ))
        _ = mounts.mountNextChunk()
        XCTAssertTrue(mounts.mountedIDs.contains(target))
    }

    func testAccessibilityTargetHandlesHeaderAndNotesThroughSameSlotPath() {
        var layout = ReaderLayout(
            items: items(blockCount: 40, noteCount: 2),
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        _ = layout.accessibilityTarget(.block(30))
        XCTAssertFalse(layout.isPrepared(.header))

        let headerOffset = layout.accessibilityTarget(.header)
        XCTAssertEqual(headerOffset, 0)
        XCTAssertEqual(layout.offset, 0, accuracy: 0.01)
        XCTAssertTrue(layout.isPrepared(.header))

        let note = ReaderSlotID.note(1001)
        XCTAssertFalse(layout.isPrepared(note))
        let noteOffset = layout.accessibilityTarget(note)
        XCTAssertNotNil(noteOffset)
        XCTAssertTrue(layout.isPrepared(note))
        XCTAssertTrue(layout.isPrepared(.notesHeading))
        XCTAssertTrue(layout.visibleIDs.contains(note))

        var mounts = ReaderMountState()
        _ = mounts.reconcile(
            layout: layout,
            following: false,
            direction: .forward,
            anchor: note
        )
        _ = mounts.mountNextChunk()
        XCTAssertTrue(mounts.mountedIDs.contains(note))
    }

    func testAccessibilityFocusExpandsNeighbourhoodWithoutMovingOffset() {
        var layout = ReaderLayout(
            items: items(blockCount: 40) { _ in "one line" },
            metrics: metrics(),
            viewportWidth: 800,
            viewportHeight: 400
        )
        let initialOffset = layout.offset
        let edge = layout.preparedIDs.last!
        let edgeIndex = layout.slots.firstIndex { $0.id == edge }!
        let beyond = layout.slots[edgeIndex + 1].id
        XCTAssertFalse(layout.isPrepared(beyond))

        var mounts = ReaderMountState()
        _ = mounts.reconcile(layout: layout, following: false, direction: .forward)
        while mounts.mountNextChunk() {}

        let moved = layout.accessibilityTarget(edge)
        XCTAssertNil(moved)
        XCTAssertEqual(layout.offset, initialOffset, accuracy: 0.01)
        XCTAssertTrue(layout.isPrepared(beyond))

        XCTAssertTrue(mounts.reconcile(
            layout: layout,
            following: false,
            direction: .forward,
            anchor: edge
        ))
        _ = mounts.mountNextChunk()
        XCTAssertTrue(mounts.mountedIDs.contains(edge))
        XCTAssertTrue(mounts.mountedIDs.contains(beyond))
    }
}
