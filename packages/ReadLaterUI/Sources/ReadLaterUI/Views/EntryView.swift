import ReadLaterCore
import SwiftUI
#if os(iOS)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

public struct EntryView: View {
    private let telemetry: TelemetryHub
    private let onOpen: (ReadLaterCore.Document, EntrySource, FetchedPage?) -> Void
    private let onSettings: (() -> Void)?
    private let onLibrary: (() -> Void)?
    private let clipboardEmpty: Bool
    private let fetcher: (any PageFetching)?

    @State private var inputText: String
    @State private var state: EntryState = .idle
    @State private var loadTask: Task<Void, Never>?
    @State private var loadStartedAt: Date?
    @State private var loadGeneration = 0
    @State private var loadAttempt: String?
    @State private var pasteHover = false
    @State private var inputFromClipboard = false
    #if !os(macOS)
    @State private var pasteBlocked = false
    @State private var pasting = false
    #endif
    @FocusState private var fieldFocused: Bool

    public init(
        telemetry: TelemetryHub,
        onOpen: @escaping (ReadLaterCore.Document, EntrySource, FetchedPage?) -> Void,
        onSettings: (() -> Void)? = nil,
        onLibrary: (() -> Void)? = nil,
        prefillLink: String = EntryCopy.sampleLink,
        fetcher: (any PageFetching)? = nil,
        clipboardEmpty: Bool = false
    ) {
        self.telemetry = telemetry
        self.onOpen = onOpen
        self.onSettings = onSettings
        self.onLibrary = onLibrary
        self.clipboardEmpty = clipboardEmpty
        self.fetcher = fetcher
        self._inputText = State(initialValue: prefillLink)
    }

    private var kind: EntryKind { EntryDetector.classify(inputText) }
    private var trimmedInput: String {
        inputText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var body: some View {
        VStack(spacing: 0) {
            chrome
            scrollableForm
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.paper)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { dismissKeyboard() }
                    .accessibilityIdentifier(AccessibilityID.entryFieldDone)
            }
        }
        .onAppear {
            dismissKeyboard()
            telemetry.markEntryReady()
        }
    }

    @ViewBuilder
    private var scrollableForm: some View {
#if os(iOS)
        GeometryReader { geometry in
            ScrollView {
                entryForm
                    .frame(
                        maxWidth: .infinity,
                        minHeight: geometry.size.height,
                        alignment: .topLeading
                    )
            }
        }
#else
        entryForm
#endif
    }

    private var entryForm: some View {
        VStack(alignment: .leading, spacing: 0) {
                        Text(EntryCopy.heading)
                        .font(Theme.title())
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 12)
                    Text(EntryCopy.description)
                        .font(Theme.caption())
                        .foregroundStyle(Theme.inkSecondary)
                        .padding(.top, 4)
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $inputText)
                            .scrollContentBackground(.hidden)
                            .font(.system(size: 15))
                            .frame(minHeight: 88, maxHeight: 132)
                            .padding(6)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.cardRadius)
                                    .stroke(Theme.line, lineWidth: 1)
                            )
                            .accessibilityLabel(EntryCopy.fieldLabel)
                            .accessibilityIdentifier(AccessibilityID.entryLinkField)
                            .disabled(isLoading)
                            .focused($fieldFocused)
                        if trimmedInput.isEmpty {
                            Text(EntryCopy.fieldPlaceholder)
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.inkSecondary)
                                .padding(.horizontal, 12)
                                #if os(macOS)
                                .padding(.vertical, 6)
                                #else
                                .padding(.vertical, 14)
                                #endif
                                .allowsHitTesting(false)
                        }
                    }
                    .padding(.top, 12)
                    strip
                        .padding(.top, 12)
                    Button(isLoading ? EntryCopy.opening : EntryCopy.open) {
                        open()
                    }
                    .buttonStyle(PrimaryActionButtonStyle())
                    .padding(.top, 12)
                    .disabled(isLoading)
                    .accessibilityLabel(isLoading ? EntryCopy.opening : EntryCopy.open)
                    .accessibilityIdentifier(AccessibilityID.entryOpen)
                    if state.showsLoadline {
                        loadline
                    }
                    if case .refused(let message) = state {
                        Text(message)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.holdInk)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.buttonRadius)
                                    .fill(Theme.holdSurface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.buttonRadius)
                                    .stroke(Theme.holdBorder, lineWidth: 1)
                            )
                            .padding(.top, 8)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(message)
                            .accessibilityAddTraits(.updatesFrequently)
                            .accessibilityIdentifier(AccessibilityID.entryError)
                    }
                    Spacer(minLength: 0)
                        .onTapGesture { dismissKeyboard() }
                    }
                    .padding(.horizontal, Theme.screenGutter)
    }

    private var isLoading: Bool {
        if case .loading = state { return true }
        return false
    }

    @ViewBuilder
    private var chrome: some View {
        HStack(spacing: Theme.controlGap) {
            if let onLibrary {
                chromeButton(
                    title: LibraryCopy.title, systemImage: "book",
                    id: AccessibilityID.entryLibrary, action: onLibrary)
            }
            Spacer(minLength: 0)
            if let onSettings {
                chromeButton(
                    title: EntryCopy.settings, systemImage: "gearshape",
                    id: AccessibilityID.entrySettings, action: onSettings)
            }
        }
        .padding(.horizontal, Theme.stackGap)
        .background(Theme.surface)
        .overlay(Divider(), alignment: .bottom)
    }

    private func chromeButton(
        title: String, systemImage: String, id: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.controlGap) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .medium))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Theme.ink)
            .frame(minHeight: Theme.minTarget)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private var strip: some View {
        let words = EntryDetector.words(in: trimmedInput)
        let showPaste = trimmedInput.isEmpty && !clipboardEmpty
        let edge: Color = {
            switch kind {
            case .link: return Theme.brand
            case .text: return Theme.ink
            case .empty: return Theme.line
            }
        }()
        HStack(spacing: 0) {
            edge
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind == .empty && clipboardEmpty
                    ? "Nothing on the clipboard"
                    : EntryCopy.stripTitle(for: kind, wordCount: words.count))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(kind == .empty && clipboardEmpty
                    ? "Copy a link or some text first — then paste it here."
                    : EntryCopy.stripSubtitle(for: kind, value: trimmedInput))
                    .font(Theme.caption())
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                // macOS is one visible control: the label IS the button
                // (styled line, whole 44 pt row, `.plain`, no chrome). A
                // transparent overlay twin never fires on AppKit — an
                // empty label has no hit area — so the label is the
                // button. macOS reads the board directly (no prompt
                // there): string flavor first, then RTF data, then a bare
                // URL object (Copy Link / Universal Clipboard can hold
                // public.url with no plain text; a String-only read
                // silently ignores that tap).
                //
                // iOS: a plain Button owns the tap and reads the board
                // directly, which may show the native paste prompt in the
                // Ask state. PasteButton is not used: its provider reads
                // may skip that prompt.
                if showPaste {
                    #if os(macOS)
                    Button {
                        if let text = EntryPaste.appKitBoardText() {
                            inputText = text
                            inputFromClipboard = true
                        }
                    } label: {
                        Text(EntryCopy.pasteFromClipboard)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                            .underline(pasteHover)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                            .accessibilityIdentifier(AccessibilityID.entryPasteLabel)
                    }
                    .buttonStyle(.plain)
                    .onHover { pasteHover = $0 }
                    .disabled(isLoading)
                    .accessibilityIdentifier(AccessibilityID.entryPaste)
                    #else
                    Button {
                        pasting = true
                        EntryPaste.pasteFromBoard(
                            telemetry: telemetry,
                            deliver: { text in
                                MainActor.assumeIsolated {
                                    pasting = false
                                    pasteBlocked = false
                                    inputText = text
                                    inputFromClipboard = true
                                }
                            },
                            fail: {
                                MainActor.assumeIsolated {
                                    pasting = false
                                    pasteBlocked = true
                                }
                            }
                        )
                    } label: {
                        Text(EntryCopy.pasteFromClipboard)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                            .underline(pasteHover)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                            .accessibilityIdentifier(AccessibilityID.entryPasteLabel)
                    }
                    .buttonStyle(.plain)
                    .onHover { pasteHover = $0 }
                    .disabled(pasting || isLoading)
                    .accessibilityLabel(EntryCopy.pasteFromClipboard)
                    .accessibilityIdentifier(AccessibilityID.entryPaste)
                    #endif
                }
                #if !os(macOS)
                if showPaste && pasteBlocked {
                    Text(EntryCopy.pasteBlockedNote)
                        .font(Theme.caption())
                        .foregroundStyle(Theme.holdInk)
                        .padding(.top, 6)
                }
                #endif
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius)
                .stroke(
                    Theme.line,
                    style: kind == .empty
                        ? StrokeStyle(lineWidth: 1, dash: [5, 4])
                        : StrokeStyle(lineWidth: 1)
                )
        )
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(stripAccessibilityLabel(wordCount: words.count))
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier(AccessibilityID.entryStrip)
    }

    private func stripAccessibilityLabel(wordCount: Int) -> String {
        if kind == .empty && clipboardEmpty {
            return "Nothing on the clipboard. Copy a link or some text first."
        }
        return EntryCopy.stripTitle(for: kind, wordCount: wordCount)
            + ". "
            + EntryCopy.stripSubtitle(for: kind, value: trimmedInput)
    }

    @ViewBuilder
    private var loadline: some View {
        if case .loading(let stage) = state, let loadStartedAt {
            EntryLoadline(
                stage: stage,
                startedAt: loadStartedAt,
                onCancel: cancelLoad
            )
        }
    }

    @MainActor
    private func setLoading(_ stage: EntryStage) {
        state = .loading(stage: stage)
    }

    /// Cancels the in-flight task, keeps the input, and returns focus to the
    /// editable field. A detached extraction may finish later; its generation
    /// guard discards the result.
    @MainActor
    private func cancelLoad() {
        guard isLoading else { return }
        if let attempt = loadAttempt {
            telemetry.abortReaderOpen(attempt: attempt, reason: "cancelled")
        }
        loadAttempt = nil
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        loadStartedAt = nil
        state = .idle
        fieldFocused = true
    }

    @MainActor
    private func dismissKeyboard() {
        fieldFocused = false
        #if os(iOS)
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    private func open() {
        if trimmedInput.isEmpty {
            state = .refused(
                clipboardEmpty ? EntryCopy.emptyRefusalNoClipboard : EntryCopy.emptyRefusal
            )
            return
        }
        guard !isLoading else { return }
        dismissKeyboard()
        let request: EntryRequest
        if kind == .text {
            request = EntryRequest(
                mode: .text, linkText: "", rawText: trimmedInput, source: .rawText
            )
        } else {
            request = EntryRequest(
                mode: .link,
                linkText: EntryDetector.linkTarget(for: trimmedInput),
                rawText: "",
                source: inputFromClipboard ? .clipboard : .link
            )
        }
        let startedAt = Date()
        let attempt = UUID().uuidString
        telemetry.record(TelemetryName.entryTap)
        inputFromClipboard = false
        loadGeneration &+= 1
        let generation = loadGeneration
        loadAttempt = attempt
        loadStartedAt = startedAt
        telemetry.beginReaderOpen(attempt: attempt, source: request.source.rawValue)
        let task = Task { @MainActor in
            await load(request, generation: generation, startedAt: startedAt, attempt: attempt)
            if loadGeneration == generation {
                loadTask = nil
                loadAttempt = nil
                if !isLoading {
                    loadStartedAt = nil
                }
            }
        }
        loadTask = task
    }

    @MainActor
    private func load(
        _ request: EntryRequest,
        generation: Int,
        startedAt: Date,
        attempt: String
    ) async {
        guard isCurrentLoad(generation) else { return }
        switch request.mode {
        case .text:
            setLoading(.stripping)
            let pasted = await ArticleIngress.pasted(request.raw, telemetry: telemetry)
            guard isCurrentLoad(generation) else { return }
            switch pasted {
            case .success(let document):
                await openWhenReady(
                    document,
                    source: request.source,
                    page: nil,
                    generation: generation,
                    startedAt: startedAt,
                    attempt: attempt
                )
            case .failure(let error):
                telemetry.abortReaderOpen(attempt: attempt, reason: "failed")
                state = .refused(error.message)
            }
            return
        case .link:
            break
        }
        if request.link == EntryCopy.sampleLink {
            setLoading(.fetching)
            reveal(.stripping)
            reveal(.ready)
            telemetry.record(TelemetryName.fetchSkipped, fields: ["reason": "sample-link"])
            telemetry.record(TelemetryName.planReady, fields: [
                "source": EntrySource.sample.rawValue,
                "words": String(ArticleLibrary.demo.plan.spokenWords),
            ])
            await openWhenReady(
                ArticleLibrary.demo,
                source: .sample,
                page: nil,
                generation: generation,
                startedAt: startedAt,
                attempt: attempt
            )
            return
        }

        setLoading(.fetching)
        let fetched = await ArticleIngress.fetch(
            request.link, telemetry: telemetry, fetcher: fetcher
        )
        guard isCurrentLoad(generation) else { return }
        guard case .success(let page) = fetched else {
            if case .failure(let error) = fetched {
                telemetry.abortReaderOpen(attempt: attempt, reason: "failed")
                state = .refused(error.message)
            }
            return
        }
        setLoading(.stripping)
        let read = await Ingest.document(
            from: page,
            original: URL(string: request.link),
            telemetry: telemetry
        )
        guard isCurrentLoad(generation) else { return }
        switch read {
        case .success(let document):
            await openWhenReady(
                document,
                source: request.source,
                page: page,
                generation: generation,
                startedAt: startedAt,
                attempt: attempt
            )
        case .failure(let error):
            telemetry.abortReaderOpen(attempt: attempt, reason: "failed")
            state = .refused(error.message)
        }
    }

    @MainActor
    private func openWhenReady(
        _ document: ReadLaterCore.Document,
        source: EntrySource,
        page: FetchedPage?,
        generation: Int,
        startedAt: Date,
        attempt: String
    ) async {
        guard isCurrentLoad(generation) else { return }
        reveal(.ready)
        let hold = EntryLoadlineTiming.readyHoldDelay(
            elapsed: Date().timeIntervalSince(startedAt)
        )
        if hold > 0 {
            telemetry.record(TelemetryName.readerOpenHoldStart, fields: ["attempt": attempt])
            try? await Task.sleep(for: .seconds(hold))
            guard isCurrentLoad(generation) else { return }
            telemetry.record(TelemetryName.readerOpenHoldEnd, fields: ["attempt": attempt])
        }
        telemetry.record(TelemetryName.readerOpen, fields: [
            "source": source.rawValue,
            "attempt": attempt,
        ])
        onOpen(document, source, page)
    }

    @MainActor
    private func isCurrentLoad(_ generation: Int) -> Bool {
        !Task.isCancelled && loadGeneration == generation
    }

    @MainActor
    private func reveal(_ stage: EntryStage) {
        setLoading(stage)
    }
}
