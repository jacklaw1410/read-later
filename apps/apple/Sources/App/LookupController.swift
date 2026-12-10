import Foundation
import Observation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

/// One lookup session: the tapped word or note, its card, the voice that was
/// live when the session opened, and the lookup in flight. Views send intents
/// here. This owner is the only place that pauses and resumes speech for a
/// lookup.
@MainActor
@Observable
final class LookupController {
    let state = LookupState<PaperCard, NoteToShow>()
    private(set) var selectedWordIndex: Int?

    private let speech: SpeechController
    private let playback: PlaybackState
    private let lookupProvider: any LookupProvider
    private let packs: any CapabilityPacks
    private let connectivity: Connectivity
    private let telemetry: TelemetryHub

    /// Whether the voice was live when the session opened. Nil while no session
    /// is open. Written once per session, so every later tap reuses it.
    @ObservationIgnored private var wasPlayingAtOpen: Bool?
    /// The lookup in flight. A new tap or a close cancels it, so its result is dropped.
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Resolves the link run under a tapped word. Nil for a plain-word tap.
    @ObservationIgnored var linkURLProvider: ((_ blockID: Int, _ utf16Index: Int) -> URL?)?
    /// The link run's URL for the card on screen. Nil shows no chip.
    private(set) var linkURL: URL?

    init(
        speech: SpeechController,
        playback: PlaybackState,
        lookupProvider: any LookupProvider,
        packs: any CapabilityPacks,
        connectivity: Connectivity,
        telemetry: TelemetryHub
    ) {
        self.speech = speech
        self.playback = playback
        self.lookupProvider = lookupProvider
        self.packs = packs
        self.connectivity = connectivity
        self.telemetry = telemetry
    }

    var isOpen: Bool { wasPlayingAtOpen != nil }

    func tap(blockID: Int? = nil, slot: WordSlot?, word: String) {
        guard state.note == nil else { return }
        // A Hit card blocks taps until Close. A Miss card (or a pending lookup)
        // takes the tap and replaces the card in place.
        if case .some(.hit) = state.card { return }
        let token = TokenShape.trimmed(word)
        guard !token.isEmpty else { return }

        let wasPlaying = openSession()
        selectedWordIndex = slot?.index
        playback.isPlaying = false
        // Lookup-first: a tap inside a link run still opens the card first.
        // The chip inside the card carries the run's URL; nil shows no chip.
        self.linkURL = blockID.flatMap { id in
            slot.flatMap { linkURLProvider?(id, $0.range.location) }
        }
        telemetry.record(TelemetryName.lookupStart, fields: ["word": token])
        // Present interval: lookup start through card paint. It ends in
        // TelemetryHub when a card records `card.shown`.
        telemetry.beginInteraction("lookup.present")
        // DELAY-PROOF (throwaway, never land): 1s inside the lookup.present interval.
        Thread.sleep(forTimeInterval: 1.0)

        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.lookupProvider.lookup(token)
            guard !Task.isCancelled else { return }
            switch outcome {
            case let .hit(result):
                // The interval name is the outcome, known only once the
                // provider returns, so lookup.hit wraps the resolution
                // handling: telemetry plus the card state assignment.
                // The tap-to-paint resolve duration is lookup.present.
                self.telemetry.beginInteraction("lookup.hit")
                // The source and the line count are the proof that a lookup card
                // carries text: an empty gloss from the wrong source is the
                // defect this field catches.
                self.telemetry.record(
                    TelemetryName.lookupHit,
                    fields: [
                        "source": result.source.rawValue,
                        "lines": String(result.gloss.split(separator: "\n").count),
                    ]
                )
                self.state.card = .hit(result, wordIndex: slot?.index, wasPlaying: wasPlaying)
                self.telemetry.endInteraction("lookup.hit")
            case let .miss(kind):
                self.telemetry.beginInteraction("lookup.miss")
                let refined = self.refine(kind)
                self.telemetry.record(
                    TelemetryName.lookupMiss,
                    fields: ["kind": String(describing: refined)]
                )
                self.state.card = .miss(
                    word: token,
                    kind: refined,
                    wordIndex: slot?.index,
                    wasPlaying: wasPlaying
                )
                self.telemetry.endInteraction("lookup.miss")
            }
        }
    }

    func closeCard() {
        guard state.card != nil else { return }
        // card.close covers the teardown below. lookup.resume begins here
        // too and ends at the observed `.speaking` in ReaderSession, but
        // only when the voice was live at open, because a paused lookup
        // has no resumed speech to observe.
        telemetry.beginInteraction("card.close")
        if wasPlayingAtOpen == true {
            telemetry.beginInteraction("lookup.resume")
        }
        // Close-request mark for M14: with lookup card.shown (paint) and
        // speech.speaking (resume) this splits close-to-resume into test
        // delivery (tap to here) and teardown-plus-resume (here to speaking).
        telemetry.record(TelemetryName.cardClose)
        state.card = nil
        selectedWordIndex = nil
        linkURL = nil
        closeSession()
        telemetry.endInteraction("card.close")
    }

    func declineOffer() {
        packs.declineOffer()
        closeCard()
    }

    /// The link chip's open: closes the card with the same restore as a
    /// lookup close (`wasPlaying`, hold, scroll position stand) and returns
    /// the URL for the caller to open. Nil when no card carries a link.
    func openLinkURL() -> URL? {
        guard let url = linkURL else { return nil }
        closeCard()
        return url
    }

    func openNote(_ index: Int) {
        guard state.card == nil, state.note == nil else { return }
        let wasPlaying = openSession()
        playback.isPlaying = false
        state.note = NoteToShow(index: index, wasPlaying: wasPlaying)
    }

    func closeNote() {
        guard state.note != nil else { return }
        state.note = nil
        closeSession()
    }

    /// Closes the open overlay, card first. Returns false when none is open, so
    /// a key handler can return `.ignored` without reading `state` itself.
    @discardableResult
    func dismissOverlay() -> Bool {
        if state.card != nil {
            closeCard()
            return true
        }
        if state.note != nil {
            closeNote()
            return true
        }
        return false
    }

    /// Ends any open session without restoring playback. The caller stops the voice.
    func cancel() {
        // A pending lookup that never presented ends its present interval
        // here rather than leaving it dangling; a presented card already
        // ended it at `card.shown`, so this is a no-op then.
        telemetry.endInteraction("lookup.present")
        task?.cancel()
        task = nil
        state.card = nil
        state.note = nil
        selectedWordIndex = nil
        linkURL = nil
        wasPlayingAtOpen = nil
    }

    /// Runs the install, then resolves an open miss card in place when the pack lands.
    func installPack() async {
        await packs.install()
        guard packs.isInstalled else {
            connectivity.refresh()
            return
        }

        // The lookup card becomes the answer in place. The reader does not tap again.
        if case let .miss(word, _, wordIndex, wasPlaying) = state.card {
            if case let .hit(result) = await lookupProvider.lookup(word) {
                state.card = .hit(result, wordIndex: wordIndex, wasPlaying: wasPlaying)
            }
        }
    }

    /// A shape refusal is decided before the dictionary is asked, and an
    /// offline miss says so instead of pretending the word is unknown.
    private func refine(_ kind: MissKind) -> MissKind {
        if kind == .notAWord { return .notAWord }
        if connectivity.status == .offline && !packs.isInstalled { return .noNetwork }
        return kind
    }

    /// Pauses the voice on the first call of a session and returns whether it was live.
    /// Later calls return the snapshot without touching speech.
    private func openSession() -> Bool {
        if let wasPlaying = wasPlayingAtOpen { return wasPlaying }
        let wasPlaying = speech.state == .speaking
        wasPlayingAtOpen = wasPlaying
        if wasPlaying { speech.pause() }
        return wasPlaying
    }

    /// Ends the session and resumes the voice only if it was live when the session opened.
    private func closeSession() {
        let wasPlaying = wasPlayingAtOpen ?? false
        wasPlayingAtOpen = nil
        task?.cancel()
        task = nil
        if wasPlaying { speech.resume() }
        playback.isPlaying = wasPlaying && speech.state == .speaking
    }
}
