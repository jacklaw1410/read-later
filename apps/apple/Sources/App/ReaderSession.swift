import Foundation
import Observation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

@MainActor
@Observable
final class ReaderSession {
    let document: ReadLaterCore.Document
    let spoken: SpokenWordNumbering
    let blockRoles: BlockRoles
    let washState = WashState()
    let playbackState = PlaybackState()
    let lookup: LookupController

    @ObservationIgnored private(set) lazy var readerInput = ReaderInput(
        document: document,
        blockRoles: blockRoles,
        spoken: spoken
    ) { blockID in
        washState.cursor(for: blockID)
    }

    let entryKey: String
    private(set) var isMarkedFinished: Bool
    @ObservationIgnored var onMarkFinished: ((Bool) -> Bool)?

    private let speech: SpeechController
    private let pronouncer = WordPronouncer()
    private let speedStore: SpeedStore
    private let telemetry: TelemetryHub

    @ObservationIgnored private var latch = ResumeLatch()
    @ObservationIgnored private var resumeAfterScrub = false
    @ObservationIgnored var onProgress: ((Int, String) -> Void)?
    @ObservationIgnored private var progressThrottle = PositionWriteThrottle()

    init(
        seed: ReaderSeed,
        speech: SpeechController,
        lookupProvider: any LookupProvider,
        packs: any CapabilityPacks,
        connectivity: Connectivity,
        telemetry: TelemetryHub,
        speedStore: SpeedStore
    ) {
        self.document = seed.document
        self.spoken = seed.spoken
        self.blockRoles = seed.blockRoles
        self.entryKey = seed.entryKey
        self.isMarkedFinished = seed.markedDone
        self.speech = speech
        self.telemetry = telemetry
        self.speedStore = speedStore
        self.lookup = LookupController(
            speech: speech,
            playback: playbackState,
            lookupProvider: lookupProvider,
            packs: packs,
            connectivity: connectivity,
            telemetry: telemetry
        )
        self.playbackState.speed = speedStore.speed
        pronouncer.prepare()

        speech.rate = playbackState.speed
        if let adapter = speech as? AVSpeechController {
            let prefixes = Dictionary(
                uniqueKeysWithValues: SpokenWordNumbering.flatten(document.plan.blocks).compactMap { block in
                    SpokenPlanBuilder.ordinalPrefix(for: block).map { (block.id, $0) }
                }
            )
            adapter.ordinalPrefixForBlock = { prefixes[$0] }
        }
        self.lookup.linkURLProvider = { [weak self] blockID, utf16Index in
            guard let self else { return nil }
            return self.document.readingOrder.first { $0.id == blockID }?
                .linkURL(atUTF16Index: utf16Index, baseURL: self.document.url)
        }
        speech.onWord = { [weak self] range in self?.advance(to: range) }
        speech.onStateChange = { [weak self] state in self?.speechStateChanged(state) }
        let spoken = self.spoken
        washState.register(blockIDs: blockRoles.readableBlocks.map(\.id)) { index in
            spoken.word(at: index)?.blockID
        }
        if let startWord = seed.startWord { begin(at: startWord) }
    }

    func warmUp() {
        speech.warmUp()
    }

    func setMarkedFinished(_ marked: Bool) {
        guard marked != isMarkedFinished else { return }
        guard onMarkFinished?(marked) == true else { return }
        isMarkedFinished = marked
    }

    func begin(at wordIndex: Int) {
        guard spoken.totalWords > 0 else { return }
        let clamped = min(max(wordIndex, 0), spoken.totalWords - 1)
        washState.move(to: clamped)
        if clamped > 0 { latch.stash(clamped) } else { latch.clear() }
        playbackState.isFinished = false
    }

    private func record(_ index: Int, force: Bool = false, source: String) {
        if force {
            progressThrottle.recordNow()
            onProgress?(index, source)
        } else if progressThrottle.shouldWrite() {
            onProgress?(index, source)
        }
    }

    var progress: PlayerProgress {
        PlayerProgress(
            wordIndex: washState.wordIndex ?? 0,
            totalWords: spoken.totalWords,
            speed: playbackState.speed,
            isFinished: playbackState.isFinished
        )
    }

    func togglePlay() {
        guard !lookup.isOpen else { return }
        telemetry.beginInteraction(speech.state == .speaking ? "pause" : "play")
        telemetry.record(speech.state == .speaking ? TelemetryName.tapPause : TelemetryName.tapPlay,
                                   fields: ["word": String(washState.wordIndex ?? -1)])
        #if DEBUG || DEVELOPER
        DebugFrameMonitor.shared.noteTap()
        #endif
        if speech.state == .speaking {
            speech.pause()
            checkpoint(source: "pause")
            telemetry.record(TelemetryName.playbackPause)
            return
        }
        telemetry.record(TelemetryName.playbackPlay)
        if let target = latch.peek() {
            startSpeaking(at: target)
            return
        }
        switch speech.state {
        case .paused:
            speech.resume()
        case .speaking:
            speech.pause()
            telemetry.record(TelemetryName.playbackPause)
        case .warming, .idle, .finished:
            startSpeaking(at: 0)
        }
    }

    @discardableResult
    private func startSpeaking(at wordIndex: Int) -> Bool {
        playbackState.isFinished = false
        washState.move(to: min(max(wordIndex, 0), max(spoken.totalWords - 1, 0)))
        playbackState.isPlaying = true
        if wordIndex > 0, speech.canRestart {
            guard speech.restart(fromWord: wordIndex) else { return false }
            latch.clear()
            return true
        }
        if wordIndex > 0 {
            speech.speak(sentences: effectiveSpokenSentences(document: document))
            guard speech.restart(fromWord: wordIndex) else { return false }
            latch.clear()
            return true
        }
        speech.speak(sentences: effectiveSpokenSentences(document: document))
        latch.clear()
        return true
    }

    func setSpeed(_ value: Float) {
        telemetry.beginInteraction("speed")
        #if DEBUG || DEVELOPER
        DebugFrameMonitor.shared.noteSpeedChange()
        #endif
        let from = playbackState.speed
        playbackState.speed = value
        speedStore.save(value)
        telemetry.record(TelemetryName.speedChange, fields: ["from": String(from), "to": String(value)])
        speech.rate = value
        #if DEBUG || DEVELOPER
        DebugFrameMonitor.shared.noteSpeedApplied()
        #endif
        telemetry.endInteraction("speed")
    }

    func scrub(toFraction fraction: Double) {
        guard spoken.totalWords > 0 else { return }
        telemetry.beginInteraction("scrub")
        let index = wordIndex(for: fraction)
        playbackState.isFinished = false
        let resume = resumeAfterScrub
        resumeAfterScrub = false
        if resume {
            if !startSpeaking(at: index) { latch.stash(index) }
        } else if speech.state == .speaking {
            speech.restart(fromWord: index)
        } else {
            latch.stash(index)
        }
        telemetry.record(TelemetryName.scrubCommit, fields: [
            "fraction": String(format: "%.4f", fraction),
            "word": String(index),
        ])
        washState.move(to: index)
        playbackState.isPlaying = speech.state == .speaking

        checkpoint(source: "scrub")
        telemetry.endInteraction("scrub")
    }

    func previewScrub(toFraction fraction: Double) {
        guard spoken.totalWords > 0 else { return }
        let index = wordIndex(for: fraction)
        washState.move(to: index)
        playbackState.isPlaying = false
    }

    private func wordIndex(for fraction: Double) -> Int {
        let raw = Int((fraction * Double(spoken.totalWords)).rounded())
        return min(max(raw, 0), spoken.totalWords - 1)

    }

    func beginScrubbing() {
        guard !playbackState.isScrubbing else { return }
        playbackState.isScrubbing = true
        #if DEBUG || DEVELOPER
        DebugFrameMonitor.shared.noteScrubBegan()
        #endif
        resumeAfterScrub = speech.state == .speaking
        telemetry.record(TelemetryName.scrubBegin, fields: [
            "state": String(describing: speech.state),
        ])
        if resumeAfterScrub { speech.holdAtWord() }
    }

    func finishScrubbing() {
        playbackState.isScrubbing = false
        #if DEBUG || DEVELOPER
        DebugFrameMonitor.shared.noteScrubEnded()
        #endif
        resumeAfterScrub = false
    }

    func seekWords(_ delta: Int) {
        guard spoken.totalWords > 0 else { return }
        let target = min(spoken.totalWords, max(0, (washState.wordIndex ?? 0) + delta))
        scrub(toFraction: Double(target) / Double(spoken.totalWords))
    }

    func pauseForBackground() {
        guard speech.state == .speaking else { return }
        speech.pause()
        checkpoint(source: "background")
    }

    func reconcileOnReturn() {
        if TransportTruth.needsReconcile(state: speech.state, hasLiveUtterances: speech.hasLiveUtterances) {
            speech.pause()
        }
    }

    private func checkpoint(source: String) {
        if let word = washState.wordIndex {
            record(word, force: true, source: source)
        }
    }

    func stepUtterance(_ delta: Int) {
        let count = min(spoken.utteranceCount, spoken.firstWordOfUtterance.count)
        guard count > 0 else { return }
        let current = spoken.utteranceIndex(forWord: washState.wordIndex ?? 0)
        let atFirstWord = (washState.wordIndex ?? 0) == spoken.firstWordOfUtterance[current]
        guard let target = UnitNavigation.clampedUtterance(
            current: current,
            atFirstWord: atFirstWord,
            delta: delta,
            count: count
        ) else {
            return
        }
        seekToUtterance(target)
    }

    func stepBlock(_ delta: Int) {
        let ids = document.readingOrder.filter { spoken.byBlock[$0.id] != nil }.map(\.id)
        let currentID = washState.wordIndex.flatMap { spoken.word(at: $0)?.blockID }
        guard let target = UnitNavigation.clampedBlock(currentID: currentID, delta: delta, orderedIDs: ids),
              let first = spoken.byBlock[target]?.first
        else { return }
        seekToWord(first.index)
    }

    private func seekToUtterance(_ utterance: Int) {
        guard utterance < spoken.firstWordOfUtterance.count else { return }
        playbackState.isFinished = false
        let word = spoken.firstWordOfUtterance[utterance]
        if speech.state == .speaking {
            speech.restart(fromUtterance: utterance)
            washState.move(to: word)
            playbackState.isPlaying = true
        } else {
            latch.stash(word)
            washState.move(to: word)
            playbackState.isPlaying = false
        }
        checkpoint(source: "step")
    }

    private func seekToWord(_ word: Int) {
        playbackState.isFinished = false
        if speech.state == .speaking {
            speech.restart(fromWord: word)
            washState.move(to: word)
            playbackState.isPlaying = true
        } else {
            latch.stash(word)
            washState.move(to: word)
            playbackState.isPlaying = false
        }
        checkpoint(source: "seek")
    }

    func pronounce(_ word: String) {
        pronouncer.speak(word)
    }

    func openLinkURL() -> URL? {
        lookup.openLinkURL()
    }

    func openNote(_ index: Int) {
        guard document.noteBlocks.indices.contains(index) else { return }
        lookup.openNote(index)
    }

    func stop() {
        speech.stop()
        washState.move(to: nil)
        playbackState.isPlaying = false
        playbackState.isFinished = false
        endHold(outcome: .close)
        playbackState.isScrubbing = false
        lookup.cancel()
        latch.clear()
    }

    func userScrolled() {
        guard playbackState.autoScroll else { return }
        playbackState.autoScroll = false
        playbackState.isHeld = true
        telemetry.record(TelemetryName.holdStart, fields: ["reason": "scroll"])
    }

    func holdFollowing() {
        guard !playbackState.isHeld else { return }
        playbackState.autoScroll = false
        playbackState.isHeld = true
        telemetry.record(TelemetryName.holdStart, fields: ["reason": "follow"])
    }

    enum HoldEndOutcome: String {
        case resume
        case close
    }

    func endHold(outcome: HoldEndOutcome = .resume) {
        guard playbackState.isHeld else { return }
        playbackState.autoScroll = true
        playbackState.isHeld = false
        telemetry.record(TelemetryName.holdEnd, fields: ["outcome": outcome.rawValue])
    }

    #if DEBUG || DEVELOPER
    var washWordIndex: Int { washState.wordIndex ?? 0 }

    func detachVoiceWashCallbacks() {
        speech.onWord = nil
    }

    func simulateWash(toWord index: Int) {
        guard let slot = spoken.word(at: index) else { return }
        washState.move(to: slot.index)
        playbackState.isPlaying = true
    }
    #endif

    private func advance(to range: SpokenWordRange) {
        guard !playbackState.isScrubbing, !lookup.isOpen else { return }
        guard let index = spoken.wordIndex(utteranceIndex: range.utteranceIndex, blockRange: range.range) else {
            return
        }
        washState.move(to: index)
        playbackState.isPlaying = playbackState.isPlaying
        record(index, source: "tick")
    }

    private func speechStateChanged(_ state: SpeechState) {
        telemetry.record("speech.\(state)")
        #if DEBUG || DEVELOPER
        DebugFrameMonitor.shared.noteStateChange()
        #endif
        switch state {
        case .speaking:
            telemetry.endInteraction("play")
            telemetry.endInteraction("lookup.resume")
            playbackState.isPlaying = true
            playbackState.isFinished = false
        case .paused, .warming:
            if case .paused = state {
                telemetry.endInteraction("pause")
            }
            playbackState.isPlaying = false
            if case .paused = state {
                record(washState.wordIndex ?? 0, force: true, source: "pause")
            }
        case .idle:
            playbackState.isPlaying = false
        case .finished:
            playbackState.isPlaying = false
            playbackState.isFinished = true
            playbackState.isPlaying = false
            record(max(spoken.totalWords - 1, 0), force: true, source: "finish")
            telemetry.record(TelemetryName.playbackFinished)
        }
        playbackState.isPlaying = playbackState.isPlaying
    }
}

enum PaperCard: Identifiable {
    case hit(LookupResult, wordIndex: Int?, wasPlaying: Bool)
    case miss(word: String, kind: MissKind, wordIndex: Int?, wasPlaying: Bool)

    var id: String {
        switch self {
        case let .hit(result, _, _): return "hit-\(result.word)"
        case let .miss(word, kind, _, _): return "miss-\(kind)-\(word)"
        }
    }

    var wasPlaying: Bool {
        switch self {
        case let .hit(_, _, wasPlaying): return wasPlaying
        case let .miss(_, _, _, wasPlaying): return wasPlaying
        }
    }

    var wordIndex: Int? {
        switch self {
        case let .hit(_, index, _): return index
        case let .miss(_, _, index, _): return index
        }
    }
}

struct NoteToShow: Identifiable {
    var index: Int
    var wasPlaying: Bool
    var id: Int { index }
}
