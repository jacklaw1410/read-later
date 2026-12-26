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

    private var entryPrefillLink: String {
        #if DEVELOPER
        if let fixture = DebugLaunch.options.entryFixture {
            return fixture.url.absoluteString
        }
        #endif
        return LibraryCopy.prefillLink(seenDemo: seenDemo)
    }

    private var entryFetcher: (any PageFetching)? {
        #if DEVELOPER
        if let fixture = DebugLaunch.options.entryFixture {
            return EntryFixturePageFetcher(fixture: fixture, telemetry: telemetry)
        }
        #endif
        return nil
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
                    prefillLink: entryPrefillLink,
                    fetcher: entryFetcher
                )
                .transition(.opacity)
            }
        }
#if os(macOS)
        .frame(minWidth: 380, minHeight: 560)
        .onAppear {
            #if DEVELOPER
            let options = LaunchOptions()
            if options.isActive {
                DispatchQueue.main.async {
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
        .sheet(isPresented: $bound.isSettingsPresented) {
            SettingsView(
                packs: registry,
                diagnostics: diagnostics,
                onClose: { model.isSettingsPresented = false }
            )
        }
        .sheet(isPresented: $bound.isLibraryPresented) {
            LibraryView(
                provider: LibraryAdapter(model: model),
                onClose: { model.isLibraryPresented = false }
            )
        }
        .animation((debugDisablesMotion || reduceMotion) ? nil : ThemeMotion.screen, value: model.session == nil)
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
                model.session?.pauseForBackground()
                model.flushPosition()

            @unknown default:
                break
            }
        }
        #if os(iOS) && DEVELOPER
        .task { @MainActor in
            guard let delay = DebugLaunch.options.autoPlayAfterMs else { return }
            do {
                try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
            } catch {
                return
            }
            telemetry.record(TelemetryName.entryTap)
            if model.session == nil {
                await model.openLatestSavedPlace()
            }
            if let session = model.session, !session.playbackState.isPlaying {
                session.togglePlay()
            }
        }
        #endif
        #if (os(macOS) || os(iOS)) && DEVELOPER
        .task {
            if SnapshotHarness.isEnabled {
                await SnapshotHarness.run(app: model, registry: registry, telemetry: telemetry)
            }
        }
        #endif
    }

    private var debugAppearance: Appearance? {
        #if (os(macOS) || os(iOS)) && DEVELOPER
        if SnapshotHarness.isEnabled { return SnapshotHarness.appearance }
        #endif
        #if DEVELOPER
        return DebugLaunch.options.appearance
        #else
        return nil
        #endif
    }

    private var debugLocale: Locale? {
        #if (os(macOS) || os(iOS)) && DEVELOPER
        if SnapshotHarness.isEnabled { return Locale(identifier: "en") }
        #endif
        #if DEVELOPER
        return DebugLaunch.options.locale.map(Locale.init(identifier:))
        #else
        return nil
        #endif
    }

    private var debugDisablesMotion: Bool {
        #if (os(macOS) || os(iOS)) && DEVELOPER
        if SnapshotHarness.isEnabled { return true }
        #endif
        #if DEVELOPER
        let options = DebugLaunch.options
        return options.isActive && !options.animations
        #else
        return false
        #endif
    }
}

struct ReaderScreen: View {
    let session: ReaderSession
    let registry: any CapabilityPacks
    let connectivity: Connectivity
    let telemetry: TelemetryHub
    let source: EntrySource
    let onExit: () -> Void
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
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        reader
                        rail
                    }
                    bottomBar
                }
            }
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
                    .equatable()
                    if shouldShowWashResumeControl(
                        washVisible: washVisible,
                        isPlaying: session.playbackState.isPlaying
                    ) {
                        WashResumeControl {
                            leaveHold()
                        }
                        .equatable()
                    }
                }
            },
            overlay: { EmptyView() }
        )
    }

    private var rail: some View {
        ReaderRail(session: session, arrowHandler: scrubArrowHandler)
    }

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
            .equatable()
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
        .equatable()
    }

    private var isFollowing: Bool {
        session.playbackState.autoScroll && !session.playbackState.isHeld
    }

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

struct ReaderChrome: View, Equatable {
    let title: String
    let isFollowing: Bool
    let isFinished: Bool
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
            .equatable()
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
                Button(isMarkedFinished ? "Undo mark finished" : "Mark finished") {
                    onToggleMarked()
                }
                .accessibilityIdentifier(AccessibilityID.readerMarkFinished)
                if isFinished {
                    Button("Replay") { onReplay() }
                }
            } label: {
                IconGlyph(systemName: "ellipsis")
                    .equatable()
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
