import Foundation
import Observation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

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

    @ObservationIgnored private var wasPlayingAtOpen: Bool?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored var linkURLProvider: ((_ blockID: Int, _ utf16Index: Int) -> URL?)?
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
        if case .some(.hit) = state.card { return }
        let token = TokenShape.trimmed(word)
        guard !token.isEmpty else { return }

        let wasPlaying = openSession()
        selectedWordIndex = slot?.index
        playback.isPlaying = false
        self.linkURL = blockID.flatMap { id in
            slot.flatMap { linkURLProvider?(id, $0.range.location) }
        }
        telemetry.record(TelemetryName.lookupStart, fields: ["word": token])
        telemetry.beginInteraction("lookup.present")

        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.lookupProvider.lookup(token)
            guard !Task.isCancelled else { return }
            switch outcome {
            case let .hit(result):
                self.telemetry.beginInteraction("lookup.hit")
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
        telemetry.beginInteraction("card.close")
        if wasPlayingAtOpen == true {
            telemetry.beginInteraction("lookup.resume")
        }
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

    func cancel() {
        telemetry.endInteraction("lookup.present")
        task?.cancel()
        task = nil
        state.card = nil
        state.note = nil
        selectedWordIndex = nil
        linkURL = nil
        wasPlayingAtOpen = nil
    }

    func installPack() async {
        await packs.install()
        guard packs.isInstalled else {
            connectivity.refresh()
            return
        }

        if case let .miss(word, _, wordIndex, wasPlaying) = state.card {
            if case let .hit(result) = await lookupProvider.lookup(word) {
                state.card = .hit(result, wordIndex: wordIndex, wasPlaying: wasPlaying)
            }
        }
    }

    private func refine(_ kind: MissKind) -> MissKind {
        if kind == .notAWord { return .notAWord }
        if connectivity.status == .offline && !packs.isInstalled { return .noNetwork }
        return kind
    }

    private func openSession() -> Bool {
        if let wasPlaying = wasPlayingAtOpen { return wasPlaying }
        let wasPlaying = speech.state == .speaking
        wasPlayingAtOpen = wasPlaying
        if wasPlaying { speech.pause() }
        return wasPlaying
    }

    private func closeSession() {
        let wasPlaying = wasPlayingAtOpen ?? false
        wasPlayingAtOpen = nil
        task?.cancel()
        task = nil
        if wasPlaying { speech.resume() }
        playback.isPlaying = wasPlaying && speech.state == .speaking
    }
}
