import ReadLaterCore
import SwiftUI

/// Height reports from the mounted slots inside the fixed-height canvas.
/// Preferences cannot cross the hosting-view boundary, so the canvas reads
/// these and hands the batch to the Reader.
struct ReaderSlotHeightKey: PreferenceKey {
    static let defaultValue: [ReaderSlotID: ReaderSlotMeasurement] = [:]

    static func reduce(
        value: inout [ReaderSlotID: ReaderSlotMeasurement],
        nextValue: () -> [ReaderSlotID: ReaderSlotMeasurement]
    ) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Reads a document in order. The body renders `input.blocks`; notes
/// render in a `Notes` section at the end. The caller owns the player and any
/// overlay: the player sits below the scroll view, the overlay layers on top.
public struct ReaderView<Player: View, Overlay: View>: View {
    /// Article-wide data and one input per block. Built once when the document
    /// opens. It holds no document-wide wash model, so a wash tick cannot
    /// invalidate this view.
    private let input: ReaderInput
    private let playback: PlaybackState
    private let selectedWordIndex: Int?
    private let autoScroll: Bool
    private let isScrubbing: Bool
    /// Bumped by the caller to scroll back to the wash block. Leaving Hold
    /// writes it, so play alone never yanks.
    private let returnToken: Int
    /// Telemetry and ingress name for the one Reader-entry event.
    private let telemetry: TelemetryHub
    private let source: EntrySource
    private let onTapWord: (Int, WordSlot?, String) -> Void
    private let onTapNote: (Int) -> Void
    /// Opens an external URL (link chip is separate; this is the embed
    /// open-original action). Nil keeps embed shells inert.
    private let onOpenExternal: ((URL) -> Void)?
    /// Fired when the reader's own scroll trips the hold detector. The caller
    /// sets held state; programmatic reveals never reach here.
    private let onHold: () -> Void
    /// Fired when the wash block enters or leaves the viewport.
    private let onWashVisibilityChanged: (Bool) -> Void
    /// Closes the open card or note. AppKit's scroll surface sees Escape first
    /// when focus is inside the reader, so it needs the same action SwiftUI's
    /// key handler runs.
    private let onDismissOverlay: () -> Void
    private let player: () -> Player
    private let overlay: () -> Overlay

    /// Viewport metrics written by the platform scroll coordinator on every
    /// tick without invalidating SwiftUI state.
    @State private var viewport = ReaderViewportState()
    /// Pure slot geometry and prepared window. Nil until the real viewport
    /// size arrives, so opening never lays out the whole document.
    @State private var layout: ReaderLayout?
    /// Slots actually handed to SwiftUI. Prepared slots enter in bounded
    /// main-actor chunks ahead of the visible edge rather than all at once.
    @State private var mounts = ReaderMountState()
    @State private var mountTurn = 0
    @State private var scrollDirection: ReaderScrollDirection = .forward
    @State private var scrollRequest: ReaderScrollRequest?
    @State private var scrollToken = 0
    /// Coalesced Scrub destination state. Newly mounted preview slots render a
    /// lightweight placeholder until the drag dwells there or commits.
    @State private var scrubCoalescer = ReaderScrubCoalescer()
    @State private var scrubPlaceholderIDs: Set<ReaderSlotID> = []
    @State private var scrubDwelledTarget: ReaderSlotID?
    @State private var scrubDwellToken = 0
    @State private var scrubActiveTarget: ReaderSlotID?
    /// Accessibility focus drives on-demand mounting for off-screen slots.
    @AccessibilityFocusState private var accessibilityFocus: ReaderSlotID?
    @State private var didMarkEntered = false
    /// One per open: records `reader.first_frame` on the first presented frame.
    @State private var firstFrameProbe: ReaderFirstFrameProbe?
    @State private var firstFrameProbeStarted = false

    public init(
        input: ReaderInput,
        playback: PlaybackState,
        selectedWordIndex: Int? = nil,
        autoScroll: Bool,
        isScrubbing: Bool = false,
        returnToken: Int = 0,
        telemetry: TelemetryHub,
        source: EntrySource,
        onTapWord: @escaping (_ blockID: Int, _ slot: WordSlot?, _ word: String) -> Void,
        onTapNote: @escaping (Int) -> Void,
        onOpenExternal: ((URL) -> Void)? = nil,
        onHold: @escaping () -> Void = {},
        onWashVisibilityChanged: @escaping (Bool) -> Void = { _ in },
        onDismissOverlay: @escaping () -> Void = {},
        @ViewBuilder player: @escaping () -> Player,
        @ViewBuilder overlay: @escaping () -> Overlay
    ) {
        self.input = input
        self.playback = playback
        self.selectedWordIndex = selectedWordIndex
        self.autoScroll = autoScroll
        self.isScrubbing = isScrubbing
        self.returnToken = returnToken
        self.telemetry = telemetry
        self.source = source
        self.onTapWord = onTapWord
        self.onTapNote = onTapNote
        self.onOpenExternal = onOpenExternal
        self.onHold = onHold
        self.onWashVisibilityChanged = onWashVisibilityChanged
        self.onDismissOverlay = onDismissOverlay
        self.player = player
        self.overlay = overlay
    }

    private var metaLine: String {
        let host = input.document.url?.host() ?? "pasted text"
        // Short enough for one line at the narrowest window. The counts are
        // the voice's own numbers, so the subhead cannot claim a word the
        // reader will not hear.
        return "\(host) · \(input.blockRoles.spokenWordCount) words · \(input.blockRoles.skippedRegionCount) skipped"
    }

    /// The embed open-original action for one block. Nil unless the caller
    /// supplies an opener and the block carries a target, so the shell
    /// stays inert calm type until both halves land.
    private func openOriginalAction(for block: ReadLaterCore.Block) -> (() -> Void)? {
        guard let opener = onOpenExternal, let target = block.embedTargetURL else { return nil }
        return { opener(target) }
    }

    /// The block holding the wash word, for the return scroll. Per-block
    /// `scrollTo` is the accepted grain: SwiftUI cannot address a word.
    private var washBlockID: Int? {
        input.blocks.first { $0.washCursor.containsWash }?.id
    }

    private func scrubSlotID(for blockID: Int) -> ReaderSlotID? {
        if layout?.slot(for: .block(blockID)) != nil { return .block(blockID) }
        if layout?.slot(for: .note(blockID)) != nil { return .note(blockID) }
        return nil
    }

    private var washScrubSlotID: ReaderSlotID? {
        washBlockID.flatMap { scrubSlotID(for: $0) }
    }

    /// Open around a saved word deep in the article, but leave the first word
    /// at the top so a fresh open shows the header as before. A saved word at
    /// the first position of a later block still anchors to that block.
    private var initialAnchorSlotID: ReaderSlotID? {
        guard let blockID = washBlockID,
              let item = input.blocks.first(where: { $0.id == blockID }),
              let wordIndex = item.washCursor.currentWordIndex else { return nil }
        if wordIndex == 0, blockID == input.blocks.first?.id { return nil }
        return .block(blockID)
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                readerSurface
                player()
            }
            overlay()
        }
        .background(Theme.paper)
        .onAppear {
            guard !didMarkEntered else { return }
            didMarkEntered = true
            let since = telemetry.telemetryLog.tail(1).last?.t ?? 0
            telemetry.markReaderEntered(source: source.rawValue)
            let probe = ReaderFirstFrameProbe(telemetry: telemetry, since: since)
            firstFrameProbe = probe
            startFirstFrameProbeIfReady()
        }
        .onDisappear {
            // Closing before the first tick must not report a paint.
            firstFrameProbe?.stop()
        }
        .onChange(of: layout != nil) {
            if layout != nil {
                startFirstFrameProbeIfReady()
            }
        }
        .onChange(of: input.document.id) {
            resetForDocumentChange()
        }
        .onChange(of: returnToken) {
            handleReturnTokenChange()
        }
        .onChange(of: washBlockID) {
            handleWashBlockChange()
        }
        .onChange(of: autoScroll) {
            reconcileMounts()
            ensureWashBlockPreparedIfFollowing()
        }
        .onChange(of: isScrubbing) {
            handleScrubbingChange()
        }
        .onChange(of: playback.status) {
            reconcileMounts()
        }
        .onChange(of: accessibilityFocus) {
            handleAccessibilityFocusChange()
        }
    }

    // MARK: - Reader surface

    /// Both platforms draw the same document inside a platform scroll view
    /// that owns the real frames. SwiftUI's `ScrollView` only repositions its
    /// hosted layers, which leaves the embedded text views at unscrolled
    /// frames, so AppKit and UIKit hit-testing never finds them where they are
    /// drawn. Here AppKit and UIKit own the scroll, so frames, drawing, hit
    /// testing, and accessibility all agree.
    private var readerSurface: some View {
        ReaderScrollSurface(
            content: readerCanvasContent(),
            layout: layout,
            washSlotID: washBlockID.map(ReaderSlotID.block),
            scrollRequest: scrollRequest,
            viewportState: viewport,
            autoScroll: autoScroll,
            isScrubbing: isScrubbing,
            onViewportChange: { size, offset in
                handleViewportChange(size, offset: offset)
            },
            onWindowChange: { offset, direction in
                handleWindowChange(offset, direction: direction)
            },
            onHold: onHold,
            onWashVisibilityChange: onWashVisibilityChanged,
            onEscape: onDismissOverlay
        )
    }

    @ViewBuilder
    private func readerCanvasContent() -> some View {
        if let layout {
            readerCanvas(layout)
        } else {
            Color.clear.frame(height: 1)
        }
    }

    /// Fixed-height canvas: unmounted slots are lightweight placeholders that
    /// reserve their layout height and create no Block content or platform
    /// text control. Only mounted slots create real Block views.
    private func readerCanvas(_ layout: ReaderLayout) -> some View {
        let mounted = mounts.mountedIDs
        return ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: layout.viewportWidth, height: layout.contentHeight)
            ForEach(layout.slots, id: \.id) { slot in
                if mounted.contains(slot.id) {
                    if scrubPlaceholderIDs.contains(slot.id) {
                        Color.clear
                            .frame(width: layout.columnWidth, height: slot.height)
                            .offset(x: layout.columnOriginX, y: slot.minY)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    } else {
                        slotContent(for: slot)
                            .frame(width: layout.columnWidth, alignment: .leading)
                            // The ZStack proposes the whole canvas height to each
                            // child. Fix vertical size to the slot's own ideal
                            // height so flexible content cannot stretch.
                            .fixedSize(horizontal: false, vertical: true)
                            .background {
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: ReaderSlotHeightKey.self,
                                        value: [slot.id: ReaderSlotMeasurement(
                                            height: geo.size.height,
                                            width: layout.columnWidth
                                        )]
                                    )
                                }
                            }
                            .offset(x: layout.columnOriginX, y: slot.minY)
                            .accessibilityFocused($accessibilityFocus, equals: slot.id)
                    }
                } else {
                    Color.clear
                        .frame(width: layout.columnWidth, height: slot.height)
                        .offset(x: layout.columnOriginX, y: slot.minY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(width: layout.viewportWidth, height: layout.contentHeight, alignment: .topLeading)
        .onPreferenceChange(ReaderSlotHeightKey.self) { heights in
            DispatchQueue.main.async {
                handleMeasuredHeights(heights)
            }
        }
    }

    private var headerContent: some View {
        VStack(alignment: .leading, spacing: ReaderMetrics.paragraphGap) {
            Text(input.document.title)
                .font(Theme.title())
                .foregroundStyle(Theme.ink)
                .padding(.bottom, 8)
            Text(metaLine)
                .font(Theme.caption())
                .foregroundStyle(Theme.inkSecondary)
                .padding(.bottom, 12)
        }
    }

    private var notesHeadingContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Notes")
                .font(Theme.mono())
                .foregroundStyle(Theme.inkSecondary)
            Divider()
        }
        .padding(.top, 18)
    }

    private func noteRow(_ note: ReadLaterCore.Block) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            WashableText(
                text: note.text,
                slots: [],
                washCursor: BlockWashState(),
                playback: PlaybackState(),
                style: .note
            ) { _, word in
                onTapWord(note.id, nil, word)
            }
        }
    }

    private func blockInput(for id: Int) -> ReaderBlockInput? {
        input.blocks.first { $0.id == id }
    }

    private func noteBlock(for id: Int) -> ReadLaterCore.Block? {
        input.blockRoles.noteBlocks.first { $0.id == id }
    }

    @ViewBuilder
    private func slotContent(for slot: ReaderLayout.Slot) -> some View {
        switch slot.id {
        case .header:
            headerContent
        case .block(let id):
            if let item = blockInput(for: id) {
                BlockView(
                    block: item.block,
                    washCursor: item.washCursor,
                    playback: playback,
                    selectedWordIndex: selectedWordIndex,
                    slots: item.slots,
                    footnote: item.footnote,
                    autoScroll: autoScroll,
                    onTapWord: onTapWord,
                    onTapNote: onTapNote,
                    onOpenOriginal: openOriginalAction(for: item.block)
                )
            }
        case .notesHeading:
            notesHeadingContent
        case .note(let id):
            if let note = noteBlock(for: id) {
                noteRow(note)
            }
        }
    }

    // MARK: - Layout and scroll state

    private var layoutMetrics: ReaderLayout.Metrics {
        ReaderLayout.Metrics(
            maxLineWidth: Theme.maxLineWidth,
            horizontalGutter: Theme.screenGutter,
            verticalPadding: Theme.breathingRoom,
            bodySize: Theme.bodySize,
            bodyLineHeight: Theme.bodyLine,
            titleSize: Theme.titleSize,
            titleLineHeight: Theme.titleLine,
            captionSize: Theme.captionSize,
            captionLineHeight: Theme.captionSize * 1.4,
            codeSize: Theme.codeSize,
            blockSpacing: ReaderMetrics.paragraphGap,
            noteSpacing: 8,
            notesHeadingTopPadding: 18
        )
    }

    private func layoutItems() -> [ReaderLayoutItem] {
        var items: [ReaderLayoutItem] = []
        items.reserveCapacity(input.blocks.count + input.blockRoles.noteBlocks.count + 2)
        items.append(ReaderLayoutItem(
            id: .header,
            kind: .header,
            text: input.document.title + "\n" + metaLine
        ))
        for item in input.blocks {
            items.append(ReaderLayoutItem(
                id: .block(item.id),
                kind: .block(item.block.kind),
                text: item.block.text,
                isTrackingPixel: item.block.isTrackingPixel
            ))
        }
        if !input.blockRoles.noteBlocks.isEmpty {
            items.append(ReaderLayoutItem(
                id: .notesHeading,
                kind: .notesHeading,
                text: "Notes"
            ))
            for note in input.blockRoles.noteBlocks {
                items.append(ReaderLayoutItem(
                    id: .note(note.id),
                    kind: .note,
                    text: note.text
                ))
            }
        }
        return items
    }

    private func requestScroll(to offset: CGFloat, animated: Bool) {
        // Keep the out-of-band viewport offset in step with the requested
        // target so a measurement callback that lands before the platform
        // scroll view reports its new bounds still anchors to the target.
        viewport.offset = offset
        scrollToken = scrollToken + 1
        scrollRequest = ReaderScrollRequest(
            token: scrollToken,
            offset: offset,
            animated: animated
        )
    }

    private func handleViewportChange(_ size: CGSize, offset: CGFloat) {
        guard size.width > 0, size.height > 0 else { return }
        if layout == nil {
            let next = ReaderLayout(
                items: layoutItems(),
                metrics: layoutMetrics,
                viewportWidth: size.width,
                viewportHeight: size.height,
                offset: offset,
                anchor: initialAnchorSlotID
            )
            layout = next
            reconcileMounts(with: next)
            if abs(next.offset - offset) > 0.5 {
                requestScroll(to: next.offset, animated: false)
            }
            return
        }
        guard var next = layout else { return }
        let changed = next.setViewport(
            width: size.width,
            height: size.height,
            offset: offset
        )
        guard changed else { return }
        layout = next
        reconcileMounts(with: next)
        if abs(next.offset - offset) > 0.5 {
            requestScroll(to: next.offset, animated: false)
        }
    }

    private func handleWindowChange(_ offset: CGFloat, direction: ReaderScrollDirection) {
        guard var next = layout else { return }
        _ = next.setOffset(offset)
        guard next != layout else { return }
        if scrollDirection != direction {
            scrollDirection = direction
        }
        layout = next
        reconcileMounts(with: next)
    }

    private func handleMeasuredHeights(_ heights: [ReaderSlotID: ReaderSlotMeasurement]) {
        guard var next = layout, viewport.width > 0, viewport.height > 0 else { return }
        // The coordinator tracks the live offset locally between window
        // crossings; sync it before anchor correction so the correction is
        // relative to the real viewport top.
        _ = next.setOffset(viewport.offset)
        let mounted = mounts.mountedIDs
        let filtered = heights.filter { mounted.contains($0.key) }
        guard !filtered.isEmpty else { return }
        let change = next.recordMeasuredHeights(filtered)
        guard change.changed else { return }
        layout = next
        reconcileMounts(with: next)
        if abs(change.offsetCorrection) > 0.01 {
            requestScroll(to: next.offset, animated: false)
        }
    }

    private func handleWashBlockChange() {
        if isScrubbing {
            beginScrubbingIfNeeded()
            if let target = washScrubSlotID {
                submitScrubTarget(target)
            }
        } else {
            ensureWashBlockPreparedIfFollowing()
        }
    }

    private func handleScrubbingChange() {
        if isScrubbing {
            beginScrubbingIfNeeded()
        } else {
            finishScrubbing()
        }
    }

    private func beginScrubbingIfNeeded() {
        guard !scrubCoalescer.isActive else { return }
        var coalescer = scrubCoalescer
        coalescer.begin()
        scrubCoalescer = coalescer
        scrubDwellToken += 1
        scrubActiveTarget = nil
        scrubDwelledTarget = nil
        scrubPlaceholderIDs.removeAll()
        guard var next = layout else { return }
        next.beginScrubbing()
        layout = next
    }

    private func submitScrubTarget(_ target: ReaderSlotID) {
        if target == scrubActiveTarget, scrubCoalescer.latestTarget == nil { return }
        var coalescer = scrubCoalescer
        let shouldSchedule = coalescer.submit(target)
        scrubCoalescer = coalescer
        // A new destination invalidates pending mount chunks for the old one.
        mountTurn += 1
        guard shouldSchedule else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) {
            runScrubFrame()
        }
    }

    private func runScrubFrame() {
        guard isScrubbing else { return }
        var coalescer = scrubCoalescer
        let frame = coalescer.takeFrame()
        let current = frame.map { coalescer.isCurrent($0) } ?? false
        scrubCoalescer = coalescer
        guard let frame, current else { return }
        applyScrubFrame(frame)
    }

    private func applyScrubFrame(_ frame: ReaderScrubFrame) {
        guard isScrubbing else { return }
        beginScrubbingIfNeeded()
        guard var next = layout, next.previewScrub(to: frame.target) != nil else { return }
        guard let offset = next.commitScrub() else { return }
        layout = next
        scrubActiveTarget = frame.target
        scrubDwelledTarget = nil
        requestScroll(to: offset, animated: false)
        reconcileMounts(with: next, anchor: frame.target)
        scheduleScrubDwell(target: frame.target, generation: frame.generation)
    }

    private func scheduleScrubDwell(target: ReaderSlotID, generation: UInt64) {
        scrubDwellToken += 1
        let token = scrubDwellToken
        let frame = ReaderScrubFrame(target: target, generation: generation)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180)) {
            guard token == scrubDwellToken,
                  isScrubbing,
                  scrubCoalescer.isCurrent(frame) else { return }
            scrubDwelledTarget = target
            if !scrubPlaceholderIDs.isEmpty {
                scrubPlaceholderIDs.removeAll()
            }
        }
    }

    private func finishScrubbing() {
        var coalescer = scrubCoalescer
        let pendingTarget = coalescer.end()
        scrubCoalescer = coalescer
        scrubDwellToken += 1
        guard var next = layout, next.isScrubbing else {
            scrubPlaceholderIDs.removeAll()
            scrubDwelledTarget = nil
            scrubActiveTarget = nil
            return
        }
        let target = pendingTarget ?? washScrubSlotID ?? scrubActiveTarget
        var offset: CGFloat?
        if let target, next.previewScrub(to: target) != nil {
            offset = next.commitScrub()
        }
        next.endScrubbing()
        layout = next
        scrubPlaceholderIDs.removeAll()
        scrubDwelledTarget = nil
        scrubActiveTarget = nil
        if let offset {
            requestScroll(to: offset, animated: false)
        } else if abs(next.offset - viewport.offset) > 0.01 {
            requestScroll(to: next.offset, animated: false)
        }
        reconcileMounts(with: next, anchor: target)
    }

    private func handleReturnTokenChange() {
        guard returnToken > 0, let id = washBlockID, var next = layout else { return }
        let oldOffset = next.offset
        guard let target = next.scroll(to: .block(id)) else { return }
        let direction = Self.scrollDirection(from: oldOffset, to: target)
        if scrollDirection != direction {
            scrollDirection = direction
        }
        layout = next
        reconcileMounts(with: next)
        requestScroll(to: target, animated: true)
    }

    /// Mounts the slot accessibility focus targets, plus its immediate
    /// neighbours, before focus can move past the prepared window.
    private func handleAccessibilityFocusChange() {
        guard let id = accessibilityFocus, var next = layout else { return }
        let previousOffset = next.offset
        let targetOffset = next.accessibilityTarget(id)
        layout = next
        if let targetOffset {
            let direction = Self.scrollDirection(from: previousOffset, to: targetOffset)
            if scrollDirection != direction {
                scrollDirection = direction
            }
            requestScroll(to: targetOffset, animated: false)
        }
        reconcileMounts(with: next, anchor: id)
    }

    private func ensureWashBlockPreparedIfFollowing() {
        guard autoScroll, !isScrubbing, let id = washBlockID, var next = layout else { return }
        let slotID = ReaderSlotID.block(id)
        guard !next.isMounted(slotID) else { return }
        let oldOffset = next.offset
        guard let target = next.scroll(to: slotID) else { return }
        let direction = Self.scrollDirection(from: oldOffset, to: target)
        if scrollDirection != direction {
            scrollDirection = direction
        }
        layout = next
        reconcileMounts(with: next)
        requestScroll(to: target, animated: false)
    }

    private func resetForDocumentChange() {
        scrollRequest = nil
        layout = nil
        mountTurn += 1
        mounts = ReaderMountState()
        var coalescer = scrubCoalescer
        _ = coalescer.end()
        scrubCoalescer = coalescer
        scrubDwellToken += 1
        scrubPlaceholderIDs.removeAll()
        scrubDwelledTarget = nil
        scrubActiveTarget = nil
        accessibilityFocus = nil
        scrollDirection = .forward
        guard viewport.width > 0, viewport.height > 0 else { return }
        let next = ReaderLayout(
            items: layoutItems(),
            metrics: layoutMetrics,
            viewportWidth: viewport.width,
            viewportHeight: viewport.height,
            offset: 0,
            anchor: initialAnchorSlotID
        )
        layout = next
        reconcileMounts(with: next)
        requestScroll(to: next.offset, animated: false)
    }

    private static func scrollDirection(
        from oldOffset: CGFloat,
        to newOffset: CGFloat
    ) -> ReaderScrollDirection {
        if newOffset < oldOffset - 0.5 { return .backward }
        return .forward
    }

    /// Reconciles the real mounted set with the prepared window, mounts the
    /// first bounded chunk synchronously (including every visible slot), then
    /// lets later chunks prepare ahead of the visible edge on later main-
    /// actor turns.
    private func reconcileMounts(with target: ReaderLayout? = nil, anchor: ReaderSlotID? = nil) {
        mountTurn += 1
        let previousMounted = mounts.mountedIDs
        let effectiveAnchor = anchor ?? (isScrubbing ? scrubActiveTarget : nil)
        var next = mounts
        if let current = target ?? layout {
            _ = next.reconcile(
                layout: current,
                following: autoScroll && playback.isPlaying && !isScrubbing,
                direction: scrollDirection,
                anchor: effectiveAnchor
            )
            if next.hasPending {
                _ = next.mountNextChunk()
            }
        } else {
            next = ReaderMountState()
        }
        if next != mounts {
            mounts = next
        }
        updateScrubPlaceholders(previousMounted: previousMounted, mounted: next.mountedIDs)
        if next.hasPending {
            scheduleMountTurn(mountTurn)
        }
    }

    private func updateScrubPlaceholders(
        previousMounted: Set<ReaderSlotID>,
        mounted: Set<ReaderSlotID>
    ) {
        var placeholders = scrubPlaceholderIDs
        placeholders.formIntersection(mounted)
        if isScrubbing, scrubDwelledTarget != scrubActiveTarget {
            placeholders.formUnion(mounted.subtracting(previousMounted))
        }
        if placeholders != scrubPlaceholderIDs {
            scrubPlaceholderIDs = placeholders
        }
    }

    private func scheduleMountTurn(_ token: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1)) {
            guard token == mountTurn else { return }
            advanceMountChunk()
        }
    }

    private func advanceMountChunk() {
        var next = mounts
        guard next.hasPending else { return }
        let previousMounted = next.mountedIDs
        _ = next.mountNextChunk()
        mounts = next
        updateScrubPlaceholders(previousMounted: previousMounted, mounted: next.mountedIDs)
        if next.hasPending {
            scheduleMountTurn(mountTurn)
        }
    }

    private func startFirstFrameProbeIfReady() {
        guard !firstFrameProbeStarted, layout != nil, let probe = firstFrameProbe else { return }
        firstFrameProbeStarted = true
        probe.start()
    }
}
