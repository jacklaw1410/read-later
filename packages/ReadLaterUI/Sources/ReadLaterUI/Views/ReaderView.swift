import Foundation
import ReadLaterCore
import SwiftUI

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

    @State private var holdDetector = HoldDetector()
    @State private var userDriving = false
    @State private var didMarkEntered = false
    /// Block frames in the hosted document's coordinate space, measured inside
    /// `ReaderDocument`. Both scroll surfaces scroll the document, so these
    /// stay valid.
    @State private var blockFrames: [Int: CGRect] = [:]
    @State private var scrollRequest: ReaderScrollRequest?
    /// One per open: records `reader.first_frame` on the first presented frame.
    @State private var firstFrameProbe: ReaderFirstFrameProbe?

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
        input.blocks.first { $0.washCursor.wordIndex != nil }?.id
    }

    public var body: some View {
        BodyCounterRegistry.shared.tick("readerView")
        return ZStack {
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
            probe.start()
        }
        .onDisappear {
            // Closing before the first tick must not report a paint.
            firstFrameProbe?.stop()
        }
    }

    // MARK: - Reader surface

    /// The reader body. Both platforms draw the same document and hand it to
    /// the same platform-owned scroll surface.
    private func readerDocument() -> some View {
        BodyCounterRegistry.shared.tick("readerDocument")
        return VStack(alignment: .leading, spacing: 14) {
            Text(input.document.title)
                .font(Theme.title())
                .foregroundStyle(Theme.ink)
                .padding(.bottom, 8)
            Text(metaLine)
                .font(Theme.caption())
                .foregroundStyle(Theme.inkSecondary)
                .padding(.bottom, 12)
            ForEach(input.blocks) { item in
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
                .id(item.id)
                .background {
                    // The scroll surface aims the return-to-wash scroll at the
                    // block's centre and decides whether the wash is on screen,
                    // so it needs every block's frame on both platforms.
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: ReaderBlockFrameKey.self,
                            value: [item.id: geo.frame(in: .named(ReaderDocumentSpace.name))]
                        )
                    }
                }
            }
            if !input.blockRoles.noteBlocks.isEmpty {
                notesSection
            }
        }
        .padding(.horizontal, Theme.screenGutter)
        .padding(.vertical, Theme.breathingRoom)
        .frame(maxWidth: Theme.maxLineWidth)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    /// Both platforms draw the same document inside a platform scroll view
    /// that owns the real frames. SwiftUI's `ScrollView` only repositions its
    /// hosted layers, which leaves the embedded text views at unscrolled
    /// frames, so AppKit and UIKit hit-testing never finds them where they are
    /// drawn. Here AppKit and UIKit own the scroll, so frames, drawing, hit
    /// testing, and accessibility all agree.
    private var readerSurface: some View {
        ReaderScrollSurface(
            content: ReaderDocument(
                content: readerDocument(),
                blockFrames: $blockFrames
            ),
            blockFrames: blockFrames,
            washBlockID: washBlockID,
            scrollRequest: scrollRequest,
            onOffsetChange: { offset in
                // #184: following-scroll movement is its own segment, so
                // body counts it drives stay apart from drag/voice ticks.
                // Inert unless the app enabled the counters at launch.
                BodyCounterRegistry.shared.tick("scrollOffset")
                if BodyCounterRegistry.shared.scrollEmitDue(
                    now: ProcessInfo.processInfo.systemUptime
                ) {
                    let word = input.blocks.first { $0.washCursor.wordIndex != nil }?.washCursor.wordIndex
                    let hub = telemetry
                    DispatchQueue.main.async {
                        hub.record(
                            TelemetryName.bodyCounters,
                            fields: BodyCounterRegistry.shared.snapshotFields(segment: "scroll", word: word))
                    }
                }
                if holdDetector.scrollEvent(
                    offset: offset,
                    isDriving: userDriving,
                    isFollowing: autoScroll && !isScrubbing
                ) {
                    onHold()
                }
            },
            onUserDrivingChange: { driving in
                userDriving = driving
                if !driving { holdDetector.endGesture() }
            },
            onWashVisibilityChange: onWashVisibilityChanged,
            onEscape: onDismissOverlay
        )
        .onChange(of: returnToken) {
            guard returnToken > 0, let id = washBlockID else { return }
            scrollRequest = ReaderScrollRequest(token: returnToken, blockID: id)
        }
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Notes")
                .font(Theme.mono())
                .foregroundStyle(Theme.inkSecondary)
            Divider()
            ForEach(input.blockRoles.noteBlocks) { note in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    WashableText(text: note.text, slots: [], washCursor: BlockWashState(), playback: PlaybackState(), style: .note) { _, word in
                        onTapWord(note.id, nil, word)
                    }
                }
                .id(note.id)
            }
        }
        .padding(.top, 18)
    }
}

