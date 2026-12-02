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
    private let player: () -> Player
    private let overlay: () -> Overlay

    @State private var holdDetector = HoldDetector()
    @State private var userDriving = false
    @State private var washMidY: CGFloat?
    @State private var viewportHeight: CGFloat = 0
    @State private var lastReportedVisible = true
    @State private var didMarkEntered = false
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
        let _ = ReaderBodyProbe.hit("reader")
        ZStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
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
                                    // The wash anchor is independent of follow
                                    // state: a held or paused reader still needs
                                    // to know the wash left the viewport. The
                                    // anchor observes only this block's cursor.
                                    BlockWashAnchor(cursor: item.washCursor)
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
                    .coordinateSpace(name: "readerScroll")
                    // The reader body is one scrolling text element for the UI
                    // journeys: a word tap is a coordinate tap inside this
                    // frame, so the tests need a stable box to aim at. An
                    // identifier only; the tree shape does not change.
                    .accessibilityIdentifier(AccessibilityID.readerWash)
                    .overlay {
                        GeometryReader { geo in
                            Color.clear.preference(key: ViewportHeightKey.self, value: geo.size.height)
                        }
                        // Measurement only. A plain `Color.clear` overlay is
                        // hit-testable in SwiftUI and covered the whole page,
                        // so no click reached the text view or a block control.
                        .allowsHitTesting(false)
                    }
                    .trackUserDriving($userDriving) {
                        holdDetector.endGesture()
                    }
                    .trackScrollOffset { offset in
                        if holdDetector.scrollEvent(
                            offset: offset,
                            isDriving: userDriving,
                            isFollowing: autoScroll && !isScrubbing
                        ) {
                            onHold()
                        }
                    }
                    .onPreferenceChange(WashAnchorKey.self) { midY in
                        washMidY = midY
                        reportVisibility()
                    }
                    .onPreferenceChange(ViewportHeightKey.self) { height in
                        viewportHeight = height
                        reportVisibility()
                    }
                    .onChange(of: returnToken) {
                        guard returnToken > 0, let id = washBlockID else { return }
                        withAnimation {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                    // No `ScrollViewReader` scroll on wash ticks here on
                    // purpose: `scrollTo` takes a view id, and a word is not a
                    // view. The block holding the wash word scrolls its own
                    // enclosing scroll view, so the page follows within a
                    // paragraph as well as between paragraphs.
                }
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

    /// Reports wash visibility once per change. The wash resume control reads this, not the
    /// wash ticks, so visibility costs one call per enter/leave.
    private func reportVisibility() {
        let visible: Bool
        if let midY = washMidY, viewportHeight > 0 {
            visible = midY >= 0 && midY <= viewportHeight
        } else {
            visible = true
        }
        guard visible != lastReportedVisible else { return }
        lastReportedVisible = visible
        onWashVisibilityChanged(visible)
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

/// Reports the anchor for the one block that holds the wash. Each block owns
/// one instance, and only the cursor for that block changes on a wash tick.
private struct BlockWashAnchor: View {
    let cursor: BlockWashState

    var body: some View {
        GeometryReader { geo in
            Color.clear.preference(
                key: WashAnchorKey.self,
                value: cursor.wordIndex == nil
                    ? nil
                    : geo.frame(in: .named("readerScroll")).midY
            )
        }
    }
}

/// Mid-Y of the block holding the wash word, in scroll space. Nil when no
/// block holds the wash, so a stale anchor cannot pin the wash resume control on.
private struct WashAnchorKey: PreferenceKey {
    static var defaultValue: CGFloat? { nil }
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

/// Scroll viewport height, for the wash visibility check.
private struct ViewportHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private extension View {
    /// Reports the scroll offset. `onScrollGeometryChange` is iOS 18 /
    /// macOS 15 and reads `contentOffset` directly. Below that Hold-by-scroll
    /// does not fire, so there is no fallback source.
    @ViewBuilder
    func trackScrollOffset(_ onChange: @escaping (CGFloat) -> Void) -> some View {
        if #available(macOS 15, iOS 18, *) {
            self.onScrollGeometryChange(
                for: CGFloat.self,
                of: { $0.contentOffset.y },
                action: { _, newValue in onChange(newValue) }
            )
        } else {
            self
        }
    }

    /// Tracks whether the scroll offset moves under the reader's finger.
    /// `onScrollPhaseChange` is iOS 18 / macOS 15. Below that the phase is
    /// unknown, so Hold-by-scroll does not fire; the follow dot still enters
    /// Hold.
    @ViewBuilder
    func trackUserDriving(_ driving: Binding<Bool>, onEnded: @escaping () -> Void) -> some View {
        if #available(macOS 15, iOS 18, *) {
            self.onScrollPhaseChange { _, phase in
                let active = phase == .interacting || phase == .decelerating
                if phase == .idle {
                    onEnded()
                }
                driving.wrappedValue = active
            }
        } else {
            self
        }
    }
}
