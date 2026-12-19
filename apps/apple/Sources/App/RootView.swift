import ReadLaterCore
import ReadLaterUI
import SwiftUI
#if os(macOS)
import AppKit
#endif

struct RootView: View {
    @State private var model: AppModel
    let registry: PackRegistry
    let connectivity: Connectivity
    let speedStore: SpeedStore
    let diagnostics: any DiagnosticsExporting
    let telemetry: TelemetryHub
    @AppStorage(Appearance.storageKey) private var appearance = Appearance.system.rawValue
    @AppStorage("rl-seen-demo") private var seenDemo = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        registry: PackRegistry,
        connectivity: Connectivity,
        speedStore: SpeedStore,
        diagnostics: any DiagnosticsExporting,
        telemetry: TelemetryHub
    ) {
        self.registry = registry
        self.connectivity = connectivity
        self.speedStore = speedStore
        self.diagnostics = diagnostics
        self.telemetry = telemetry
        _model = State(initialValue: AppModel(
            packs: registry, connectivity: connectivity, telemetry: telemetry, speedStore: speedStore))
    }

    var body: some View {
        @Bindable var bound = model
        Group {
            if let session = model.session {
                ReaderScreen(
                    session: session, registry: registry, connectivity: connectivity, telemetry: telemetry,
                    source: model.readerSource,
                    onExit: model.closeDocument, notice: model.readerNotice)
                    .id(model.openToken)
                    .transition(.opacity)
                    // Escape closes card/note from any focus inside the
                    // reader. Kept on the root branch: ReaderScreen.body no
                    // longer ticks per wash word, but the handler moves into
                    // the KeyPress environment each time that body does run.
                    // A/B device trace: moving it there added 225 writes over
                    // the 3 screen-body evaluations in 70 s. RootView runs
                    // once per document, so input stays clear of the reader
                    // body. Same focus scope as before.
                    .onKeyPress(.escape) {
                        session.lookup.dismissOverlay() ? .handled : .ignored
                    }
            } else {
                EntryView(
                    telemetry: telemetry,
                    onOpen: { document, source, page in
                        model.open(document, source: source, page: page)
                    },
                    onSettings: { model.isSettingsPresented = true },
                    onLibrary: { model.isLibraryPresented = true },
                    prefillLink: LibraryCopy.prefillLink(seenDemo: seenDemo)
                )
                .transition(.opacity)
            }
        }
#if os(macOS)
        // macOS window floor only. On iOS a fixed minHeight fights the
        // keyboard-shrunk viewport and keyboard avoidance translates the
        // whole view up under the status bar (#193 E1).
        .frame(minWidth: 380, minHeight: 560)
        .onAppear {
            #if DEBUG || DEVELOPER
            let options = LaunchOptions()
            if options.isActive {
                DispatchQueue.main.async {
                    // The e2e suite drives clicks at screen coordinates. A
                    // window on another display can sit in a full-screen
                    // Space, where XCUI cannot hit it at all, and a restored
                    // frame can hang past a screen edge, where no display
                    // owns the point. Keep the whole test window inside the
                    // built-in display so the host desktop elsewhere does
                    // not block the run.
                    let home = NSScreen.screens.first
                    for window in NSApplication.shared.windows where window.isVisible {
                        window.level = .floating
                        guard let home else { continue }
                        let area = home.visibleFrame
                        guard !area.contains(window.frame) else { continue }
                        var frame = window.frame
                        frame.origin.x = area.minX + 40
                        frame.origin.y = area.maxY - frame.height - 60
                        frame.origin.x = min(max(frame.origin.x, area.minX), max(area.maxX - frame.width, area.minX))
                        frame.origin.y = min(max(frame.origin.y, area.minY), max(area.maxY - frame.height, area.minY))
                        window.setFrame(frame, display: true)
                    }
                }
            }
            #endif
        }
#endif
        .background(Theme.paper)
        .preferredColorScheme((debugAppearance ?? Appearance(rawValue: appearance))?.colorScheme)
        .environment(\.locale, debugLocale ?? .autoupdatingCurrent)
        .transaction { transaction in
            if debugDisablesMotion { transaction.disablesAnimations = true }
        }
        #if DEBUG || DEVELOPER
        // TEMPORARY CALIBRATION (#184 stage B, remove before final head):
        // continuous animation so frames genuinely update every refresh
        // while the hitch trigger freezes the main thread.
        .overlay {
            if DebugLaunch.options.calibrationAnimationEnabled {
                CalibrationAnimationOverlay()
            }
        }
        #endif
        .sheet(isPresented: $bound.isSettingsPresented) {
            SettingsView(packs: registry, diagnostics: diagnostics)
        }
        .sheet(isPresented: $bound.isLibraryPresented) {
            LibraryView(
                provider: LibraryAdapter(model: model),
                onClose: { model.isLibraryPresented = false }
            )
        }
        .animation((debugDisablesMotion || reduceMotion) ? nil : ThemeMotion.screen, value: model.session == nil)
        // One demo open sets the first-run flag, whichever path opened it:
        // entry or the library.
        .onChange(of: model.session?.document.url) { _, url in
            if LibraryCopy.isDemo(url: url) { seenDemo = true }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                model.session?.pauseForBackground()
                telemetry.record(TelemetryName.appHide)
                model.flushPosition()
            case .active:
                telemetry.record(TelemetryName.appReturn)
                model.session?.reconcileOnReturn()
            case .inactive:
                // Lock and overlays pass through here before background; a
                // kill in between sends no callback, so pause and record now.
                model.session?.pauseForBackground()
                model.flushPosition()

            @unknown default:
                break
            }
        }
        #if os(iOS) && (DEBUG || DEVELOPER)
        .task { @MainActor in
            guard let delay = DebugLaunch.options.autoPlayAfterMs else { return }
            do {
                try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
            } catch {
                return
            }
            // Same path as the entry tap and the play button. The tap starts
            // the telemetry run, so speech.first_word lands in the trace.
            telemetry.record(TelemetryName.entryTap)
            if model.session == nil {
                await model.openLatestSavedPlace()
            }
            if let session = model.session, !session.playbackState.isPlaying {
                session.togglePlay()
            }
        }
        #endif
        #if os(macOS)
        #if DEBUG || DEVELOPER
        .task {
            if SnapshotHarness.isEnabled {
                await SnapshotHarness.run(app: model, registry: registry, telemetry: telemetry)
            }
        }
        #endif
        #endif
    }

    /// Debug overrides. Nil in every Production Release build, so the modifiers below
    /// fall back to the stored choice and the system environment.
    private var debugAppearance: Appearance? {
        #if DEBUG || DEVELOPER
        return DebugLaunch.options.appearance
        #else
        return nil
        #endif
    }

    private var debugLocale: Locale? {
        #if DEBUG || DEVELOPER
        return DebugLaunch.options.locale.map(Locale.init(identifier:))
        #else
        return nil
        #endif
    }

    private var debugDisablesMotion: Bool {
        #if DEBUG || DEVELOPER
        let options = DebugLaunch.options
        return options.isActive && !options.animations
        #else
        return false
        #endif
    }
}

/// The reader: chrome, blocks, transport, and the one overlay layer.
struct ReaderScreen: View {
    let session: ReaderSession
    let registry: any CapabilityPacks
    let connectivity: Connectivity
    let telemetry: TelemetryHub
    let source: EntrySource
    let onExit: () -> Void
    /// Set when the open reset the place (rewrite gate) or lost the
    /// library row. Shown under the chrome; cleared on close.
    var notice: String? = nil

    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var washVisible = true
    @State private var returnToken = 0
    @State private var clockMode = 0
    @State private var lastProgrammaticFollow = Date.distantPast

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                chrome
                if let notice {
                    Text(notice)
                        .font(Theme.caption())
                        .foregroundStyle(Theme.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Theme.screenGutter)
                        .padding(.vertical, 6)
                        .accessibilityIdentifier(AccessibilityID.readerNotice)
                }
                // The rail stops above the full-width bottom bar, which holds the
                // clock and the transport.
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        reader
                        rail
                    }
                    bottomBar
                }
            }
            // Screen-level layer above chrome + reader + rail + bottomBar, so
            // the scrim dims everything and the card stays on top. Previously
            // this lived inside ReaderView's reader-column ZStack, whose frame
            // is only the left column: ignoresSafeArea could not escape that
            // column, leaving chrome/rail/transport white.
            overlay
        }
    }

    private var reader: some View {
        ReaderView(
            input: session.readerInput,
            playback: session.playbackState,
            selectedWordIndex: session.lookup.selectedWordIndex,
            autoScroll: session.playbackState.autoScroll && !session.playbackState.isScrubbing,
            isScrubbing: session.playbackState.isScrubbing,
            returnToken: returnToken,
            telemetry: telemetry,
            source: source,
            onTapWord: { blockID, slot, word in
                session.lookup.tap(blockID: blockID, slot: slot, word: word)
            },
            onTapNote: { session.openNote($0) },
            onOpenExternal: { openURL($0) },
            onHold: {
                // Programmatic scroll guard (spec: 500 ms). A reveal
                // kicked by Return/Follow just moved the page; the
                // settling scroll events must not re-hold.
                guard Date().timeIntervalSince(lastProgrammaticFollow) >= 0.5 else { return }
                session.userScrolled()
            },
            onWashVisibilityChanged: { washVisible = $0 },
            onDismissOverlay: { session.lookup.dismissOverlay() },
            player: {
                VStack(spacing: 0) {
                    HoldResumeControl(
                        isHeld: session.playbackState.isHeld,
                        isPlaying: session.playbackState.isPlaying,
                        onResume: { leaveHold() }
                    )
                    if shouldShowWashResumeControl(
                        washVisible: washVisible,
                        isPlaying: session.playbackState.isPlaying
                    ) {
                        WashResumeControl {
                            leaveHold()
                        }
                    }
                }
            },
            overlay: { EmptyView() }
        )
    }

    private var rail: some View {
        ReaderRail(session: session, arrowHandler: scrubArrowHandler)
    }

    /// Reads `session.progress` in its own body. A wash tick rebuilds this
    /// rail and nothing in `ReaderScreen`.
    private struct ReaderRail: View {
        let session: ReaderSession
        let arrowHandler: (KeyPress) -> KeyPress.Result

        var body: some View {
            RailView(
                progress: session.progress,
                onSpeed: { session.setSpeed($0) },
                onScrub: { session.scrub(toFraction: $0) },
                onPreviewScrub: { session.previewScrub(toFraction: $0) },
                onScrubbingChanged: { scrubbing in
                    if scrubbing { session.beginScrubbing() } else { session.finishScrubbing() }
                },
                arrowHandler: arrowHandler
            )
        }
    }

    /// Arrow-key handler for the rail scrubber. Captures only the session, so
    /// its content is identical on every wash tick; passing it straight
    /// through keeps the KeyPress environment stable (M7 third cut). Reads
    /// the live wash position at press time, same word as the old handler.
    private var scrubArrowHandler: (KeyPress) -> KeyPress.Result {
        { [session] press in
            switch press.key {
            case .upArrow:
                session.seekWords(-1)
                return .handled
            case .downArrow:
                session.seekWords(1)
                return .handled
            default:
                return .ignored
            }
        }
    }

    /// Bottom bar: clock at the left edge, transport at the right. Tapping the
    /// clock cycles 0 time+count, 1 count, 2 percent. The trailing edge matches
    /// the rail's gutter. The top and bottom gaps keep the play button off the
    /// hairline and the window border.
    private var bottomBar: some View {
        HStack(spacing: 0) {
            clockButton
            Spacer(minLength: 0)
            BottomTransport(
                isPlaying: session.playbackState.isPlaying,
                isFinished: session.playbackState.isFinished,
                onPlayPause: { session.togglePlay() },
                onStepUtterance: { session.stepUtterance($0) }
            )
        }
        .padding(.leading, Theme.screenGutter)
        .frame(height: Theme.minTarget)
        .padding(.trailing, RailView.trailingGutter)
        .padding(.top, Theme.stackGap)
        .padding(.bottom, Theme.stackGap)
        .background(Theme.surface)
        .overlay(alignment: .top) {
            Theme.line.frame(height: 1)
        }
    }

    private var clockButton: some View {
        ReaderClock(session: session, mode: $clockMode)
    }

    /// Reads `session.progress` in its own body, like `ReaderRail`.
    private struct ReaderClock: View {
        let session: ReaderSession
        @Binding var mode: Int

        var body: some View {
            Button {
                mode = (mode + 1) % 3
            } label: {
                Text(session.progress.clockText(mode: mode))
                    .font(Theme.mono())
                    .foregroundStyle(Theme.inkSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clock \(modeLabel), tap to change format")
            .accessibilityValue(session.progress.clockText(mode: mode))
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier(AccessibilityID.clock)
        }

        private var modeLabel: String {
            switch mode {
            case 1: return "count"
            case 2: return "percent"
            default: return "time and count"
            }
        }
    }

    private var chrome: some View {
        ReaderChrome(
            title: session.document.title,
            isFollowing: isFollowing,
            isFinished: session.playbackState.isFinished,
            isMarkedFinished: session.isMarkedFinished,
            onExit: onExit,
            onRestart: {
                session.scrub(toFraction: 0)
                leaveHold(forceScroll: true)
            },
            onToggleFollow: {
                if isFollowing {
                    session.holdFollowing()
                } else {
                    leaveHold()
                }
            },
            onReplay: { session.togglePlay() },
            onToggleMarked: { session.setMarkedFinished(!session.isMarkedFinished) }
        )
    }

    /// One value for the follow dot's icon, label and action.
    private var isFollowing: Bool {
        session.playbackState.autoScroll && !session.playbackState.isHeld
    }

    /// Leaves Hold: the page follows the wash again, and scrolls it into view
    /// when it is off-screen. One path for the follow dot, the Hold resume
    /// control and the wash resume control, so the invariant holds for every
    /// exit.
    private func leaveHold(forceScroll: Bool = false) {
        lastProgrammaticFollow = Date()
        session.endHold()
        if forceScroll || !washVisible {
            returnToken += 1
        }
    }

    @ViewBuilder
    private var overlay: some View {
        if let card = session.lookup.state.card {
            CardSheet(onDismiss: { session.lookup.closeCard() }) {
                Group {
                    switch card {
                    case let .hit(result, wordIndex, wasPlaying):
                        LookupCard(
                            telemetry: telemetry,
                            result: result,
                            wasPlayingBeforeLookup: wasPlaying,
                            wordIndex: wordIndex,
                            isCurrentWashWord: wordIndex != nil && wordIndex == session.washState.wordIndex,
                            onPronounce: { session.pronounce(result.word) },
                            linkURL: session.lookup.linkURL,
                            onOpenLink: {
                                if let url = session.openLinkURL() { openURL(url) }
                            },
                            onClose: { session.lookup.closeCard() }
                        )
                    case let .miss(word, kind, wordIndex, wasPlaying):
                        MissCardView(
                            telemetry: telemetry,
                            word: word,
                            kind: kind,
                            packInstalled: registry.isInstalled,
                            isOnline: connectivity.status != .offline,
                            offerDeclined: registry.offerDeclined,
                            isInstalling: registry.isInstalling,
                            wasPlayingBeforeLookup: wasPlaying,
                            wordIndex: wordIndex,
                            onPronounce: { session.pronounce(word) },
                            linkURL: session.lookup.linkURL,
                            onOpenLink: {
                                if let url = session.openLinkURL() { openURL(url) }
                            },
                            onInstall: { Task { await session.lookup.installPack() } },
                            onNotNow: { session.lookup.declineOffer() },
                            onClose: { session.lookup.closeCard() },
                            onSearchWeb: {
                                let query = word.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? word
                                if let url = URL(string: "https://duckduckgo.com/?q=\(query)") {
                                    openURL(url)
                                }
                                session.lookup.closeCard()
                            }
                        )
                    }
                }
                // A new card is a new identity, so its `didLogShown` starts false.
                // Without this, a card that swaps in the same slot keeps the
                // previous card's state and never logs `card.shown`.
                .id(card.id)
            }
            .animation(reduceMotion ? nil : ThemeMotion.sheet, value: session.lookup.state.card == nil)
            .zIndex(2)
        }

        if let note = session.lookup.state.note, session.document.noteBlocks.indices.contains(note.index) {
            let block = session.document.noteBlocks[note.index]
            ZStack {
                Theme.scrim
                    .ignoresSafeArea()
                    .onTapGesture { session.lookup.closeNote() }
                VStack {
                    Spacer(minLength: 0)
                    FootnoteOverlay(
                        marker: "¹",
                        text: block.text,
                        pauseLine: cardPauseLine(wasPlayingBeforeLookup: note.wasPlaying, wordIndex: nil),
                        onTapWord: { word in session.lookup.tap(slot: nil, word: word) },
                        onClose: { session.lookup.closeNote() }
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 58)
                }
            }
            .zIndex(3)
        }
    }
}

/// Reader top bar. Takes plain values, never the session, so a wash tick
/// cannot invalidate it. The dot reads follow state, the menu reads finished
/// state, and neither reads per-word state. The dot now follows follow state
/// alone; an off-screen wash is the wash resume control's job.
///
/// Data-only (closures ignored): these plain values often stay equal while
/// the screen re-evaluates for playback or lookup.
struct ReaderChrome: View, Equatable {
    let title: String
    let isFollowing: Bool
    let isFinished: Bool
    /// The human signal only: true while `markedDone` is set. Keeping it apart
    /// from `isFinished` is what lets undo appear exactly when there is a mark
    /// to undo.
    let isMarkedFinished: Bool
    let onExit: () -> Void
    let onRestart: () -> Void
    let onToggleFollow: () -> Void
    let onReplay: () -> Void
    let onToggleMarked: () -> Void

    nonisolated static func == (lhs: ReaderChrome, rhs: ReaderChrome) -> Bool {
        lhs.title == rhs.title
            && lhs.isFollowing == rhs.isFollowing
            && lhs.isFinished == rhs.isFinished
            && lhs.isMarkedFinished == rhs.isMarkedFinished
    }

    var body: some View {
        HStack(spacing: 8) {
            IconButton(systemName: "chevron.left", label: "Back to library") {
                onExit()
            }
            .accessibilityIdentifier(AccessibilityID.readerBack)

            Spacer(minLength: 8)

            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Theme.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityLabel(title)
                .accessibilityIdentifier(AccessibilityID.readerTitle)

            Spacer(minLength: 8)

            // Persistent follow dot (C1 revised). Filled only while
            // following; hollow while held.
            Button(action: onToggleFollow) {
                Image(systemName: isFollowing ? "circle.fill" : "circle")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(isFollowing ? Theme.brand : Theme.holdInk)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFollowing ? "Following wash, tap to hold" : "Held, tap to resume follow")
            .accessibilityIdentifier(AccessibilityID.followDot)

            Menu {
                Button("Restart from the first word") {
                    onRestart()
                }
                // The label names the action, never the state: the derived
                // end-of-article finish and the human mark must not share a
                // word. Undo appears only while a mark exists, so the checkmark
                // that stays from `reachedEnd` never gets a control that
                // cannot clear it.
                Button(isMarkedFinished ? "Undo mark finished" : "Mark finished") {
                    onToggleMarked()
                }
                .accessibilityIdentifier(AccessibilityID.readerMarkFinished)
                if isFinished {
                    Button("Replay") { onReplay() }
                }
            } label: {
                IconGlyph(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel("Reader options")
            .accessibilityIdentifier(AccessibilityID.readerOptions)
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(Theme.surface)
        .overlay(Divider(), alignment: .bottom)
    }
}

#if DEBUG || DEVELOPER
/// TEMPORARY CALIBRATION (#184 stage B, remove before final head):
/// a shape that moves on every refresh tick, so the display link is
/// genuinely active while the hitch trigger freezes the main thread.
private struct CalibrationAnimationOverlay: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: 2)
            Circle()
                .fill(Color.red.opacity(0.35))
                .frame(width: 24, height: 24)
                .offset(x: CGFloat(phase * 100 - 100), y: -200)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
    }
}
#endif
