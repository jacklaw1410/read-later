import Foundation
import Observation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

/// Playback and transport for one open document: the wash, the hold, the speech
/// controller, and the saved place. Lookups and notes live in `LookupController`,
/// which owns the pause and restore contract. The views read this and send intents
/// back. None of them start or stop audio on their own. Mutable state that no view
/// reads is `@ObservationIgnored`, so its writes do not invalidate the reader.
@MainActor
@Observable
final class ReaderSession {
    let document: ReadLaterCore.Document
    let spoken: SpokenWordNumbering
    /// Block roles and counts the reader draws each render. Built once per open by `ReaderSeed`.
    let blockRoles: BlockRoles
    let washState = WashState()
    let playbackState = PlaybackState()
    let lookup: LookupController

    /// The pure Reader input, built once after the cursors are registered.
    /// It carries no document-wide wash model: each block input owns its
    /// cursor, so one wash tick changes only the two affected block inputs.
    @ObservationIgnored private(set) lazy var readerInput = ReaderInput(
        document: document,
        blockRoles: blockRoles,
        spoken: spoken
    ) { blockID in
        washState.cursor(for: blockID)
    }

    /// The entry this open belongs to, from the seed. Empty when no library
    /// row could be read; a mark then fails instead of guessing a second key.
    let entryKey: String
    /// The human finished flag, read from the row at open and updated after
    /// each successful mark or undo. The chrome menu and the library
    /// checkmark both read this one value.
    private(set) var isMarkedFinished: Bool
    /// Writes the mark and returns true when it landed. Set by `AppModel`,
    /// which owns the store path, the library refresh and the failure line.
    @ObservationIgnored var onMarkFinished: ((Bool) -> Bool)?

    private let speech: SpeechController
    private let pronouncer = WordPronouncer()
    private let speedStore: SpeedStore
    private let telemetry: TelemetryHub

    /// Where the next `play` starts. Set by a scrub while paused. A latch,
    /// not a plain optional: the stash clears only after a start succeeds,
    /// so a failed first press retries the same word (F19 1.3).
    @ObservationIgnored private var latch = ResumeLatch()
    /// Set when a drag pauses a playing voice. The release plays again from
    /// the released word.
    @ObservationIgnored private var resumeAfterScrub = false
    /// Receives the current word index when the place should be recorded.
    /// Throttled during reading; immediate on pause, scrub and finish.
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
        // Ordered items speak their number ("3. text"); the adapter maps
        // the reported ranges back past the prefix so the wash stays on
        // the word. Both halves live outside Core.
        if let adapter = speech as? AVSpeechController {
            let prefixes = Dictionary(
                uniqueKeysWithValues: SpokenWordNumbering.flatten(document.plan.blocks).compactMap { block in
                    SpokenPlanBuilder.ordinalPrefix(for: block).map { (block.id, $0) }
                }
            )
            adapter.ordinalPrefixForBlock = { prefixes[$0] }
        }
        // Lookup-first: a tap inside a link run still opens the card first.
        // The card's chip carries the run's URL; nil shows no chip.
        self.lookup.linkURLProvider = { [weak self] blockID, utf16Index in
            guard let self else { return nil }
            return self.document.readingOrder.first { $0.id == blockID }?
                .linkURL(atUTF16Index: utf16Index, baseURL: self.document.url)
        }
        speech.onWord = { [weak self] range in self?.advance(to: range) }
        speech.onStateChange = { [weak self] state in self?.speechStateChanged(state) }
        // Register before the first tick so the first wash already routes to
        // one block cursor. The map decides which block loses and gains it.
        let spoken = self.spoken
        washState.register(blockIDs: blockRoles.readableBlocks.map(\.id)) { index in
            spoken.word(at: index)?.blockID
        }
        if let startWord = seed.startWord { begin(at: startWord) }
    }

    func warmUp() {
        speech.warmUp()
    }

    // MARK: - Mark finished

    /// Marks the article finished, or undoes that mark. The store write owns
    /// the value: the label flips only when the write succeeds, so the menu
    /// and the library checkmark cannot disagree. A no-op on the same value.
    func setMarkedFinished(_ marked: Bool) {
        guard marked != isMarkedFinished else { return }
        guard onMarkFinished?(marked) == true else { return }
        isMarkedFinished = marked
    }

    // MARK: - Resume

    /// Starts the next play at a saved word. The wash shows the place at
    /// once; the voice starts there on the next press.
    func begin(at wordIndex: Int) {
        guard spoken.totalWords > 0 else { return }
        let clamped = min(max(wordIndex, 0), spoken.totalWords - 1)
        washState.move(to: clamped)
        if clamped > 0 { latch.stash(clamped) } else { latch.clear() }
        playbackState.isFinished = false
    }

    /// Records the place: at most once per throttle interval during reading,
    /// always for the out-of-band writes (pause, scrub, background flush).
    private func record(_ index: Int, force: Bool = false, source: String) {
        if force {
            progressThrottle.recordNow()
            onProgress?(index, source)
        } else if progressThrottle.shouldWrite() {
            onProgress?(index, source)
        }
    }

    // MARK: - Transport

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
        // Interaction interval: handler entry to the observed speech state
        // change in `speechStateChanged` (`.speaking` ends play, `.paused`
        // ends pause).
        telemetry.beginInteraction(speech.state == .speaking ? "pause" : "play")
        // Logged at handler entry, before any state change, for M1 and M2.
        // The word is the wash at tap time, for M9.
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
        // A paused scrub arms the latch. It wins over resume-from-pause:
        // resuming would replay the old position and strand the scrub.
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
            // Warming is a background pre-warm, not playback. The reader's
            // first press must start the article even if the voice is still
            // getting ready; treating warming as playing made the button do
            // nothing on a cold launch.
            startSpeaking(at: 0)
        }
    }

    /// Starts audio at a word. Returns true when audio will move. The latch
    /// clears only on success, so a failed press keeps the word for the next
    /// one instead of losing the place.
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
            // No queue to seek in: never played, or a stop destroyed it.
            // Rebuild from the sentences, then seek. The restart bumps the
            // epoch, so the speak's deferred fill is stale and only the seek
            // fill runs.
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
        // The synthesizer cannot change tempo mid-utterance, so the controller
        // restarts the current utterance and keeps the word.
        speech.rate = value
        #if DEBUG || DEVELOPER
        DebugFrameMonitor.shared.noteSpeedApplied()
        #endif
        // The new rate is in effect; the interval covered the handler only.
        telemetry.endInteraction("speed")
    }

    func scrub(toFraction fraction: Double) {
        guard spoken.totalWords > 0 else { return }
        // Interaction interval: release handler entry to the committed
        // state below (voice restarted or word latched, wash moved).
        telemetry.beginInteraction("scrub")
        let index = wordIndex(for: fraction)
        playbackState.isFinished = false
        let resume = resumeAfterScrub
        resumeAfterScrub = false
        if resume {
            // The drag paused the voice. Release plays again from the word.
            if !startSpeaking(at: index) { latch.stash(index) }
        } else if speech.state == .speaking {
            // Restart before the wash and the mark below, so the engine start
            // does not wait behind main-thread work (M4).
            speech.restart(fromWord: index)
        } else {
            // Paused scrub stashes the word and leaves the queue alive.
            // stop() used to destroy the queue restart() needs, and the old
            // code cleared the position before the failed start (F19 1.3).
            latch.stash(index)
        }
        // Logged after the restart, for M4 (release to sound).
        telemetry.record(TelemetryName.scrubCommit, fields: [
            "fraction": String(format: "%.4f", fraction),
            "word": String(index),
        ])
        washState.move(to: index)
        playbackState.isPlaying = speech.state == .speaking
        emitBodyCounters(segment: "scrubCommit", word: index)

        checkpoint(source: "scrub")
        telemetry.endInteraction("scrub")
    }

    /// Wash preview for an in-flight scrub drag. Moves the highlight only:
    /// no audio seek, no latch, no checkpoint. The seek commits on release
    /// through `scrub(toFraction:)`, so one drag costs one restart (F19 1.7).
    /// Voice boundaries stay frozen while previewing because `advance(to:)`
    /// drops ticks while `playbackState.isScrubbing` holds.
    func previewScrub(toFraction fraction: Double) {
        guard spoken.totalWords > 0 else { return }
        let index = wordIndex(for: fraction)
        washState.move(to: index)
        playbackState.isPlaying = false
        emitBodyCounters(segment: "scrubPreview", word: index)
    }

    /// #184: one `body.counters` snapshot per wash event, emitted one
    /// main-loop turn later so the bodies this move invalidated have run.
    /// Inert unless the app enabled the counters at launch; the registry
    /// snapshot is empty and this returns before scheduling when off.
    private func emitBodyCounters(segment: String, word: Int?) {
        guard BodyCounterRegistry.shared.enabled else { return }
        let hub = telemetry
        DispatchQueue.main.async {
            hub.record(
                TelemetryName.bodyCounters,
                fields: BodyCounterRegistry.shared.snapshotFields(segment: segment, word: word))
        }
    }

    private func wordIndex(for fraction: Double) -> Int {
        let raw = Int((fraction * Double(spoken.totalWords)).rounded())
        return min(max(raw, 0), spoken.totalWords - 1)

    }

    /// A drag began. A playing voice pauses and stays paused until the release.
    /// A paused voice stays paused, and the release only stashes the word.
    func beginScrubbing() {
        guard !playbackState.isScrubbing else { return }
        playbackState.isScrubbing = true
        #if DEBUG || DEVELOPER
        DebugFrameMonitor.shared.noteScrubBegan()
        #endif
        resumeAfterScrub = speech.state == .speaking
        emitBodyCounters(segment: "scrubBegin", word: washState.wordIndex)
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

    /// Keyboard and VoiceOver step, in words. Reads the live wash position at
    /// press time, so a key handler holding this never captures per-tick view
    /// state (M7: the KeyPress environment stays stable across wash ticks).
    /// Same path as a scrub commit to the same word: one synthesizer restart.
    func seekWords(_ delta: Int) {
        guard spoken.totalWords > 0 else { return }
        let target = min(spoken.totalWords, max(0, (washState.wordIndex ?? 0) + delta))
        scrub(toFraction: Double(target) / Double(spoken.totalWords))
    }


    // MARK: - Background (F19 1.4, decided: clean pause)

    /// Deliberate pause on leaving `.active`. Lands before the system
    /// suspends the process, so the reader returns to a paused article at
    /// the same word with a truthful button. Never auto-resumes.
    func pauseForBackground() {
        guard speech.state == .speaking else { return }
        speech.pause()
        checkpoint(source: "background")
    }

    /// Reconcile on return to `.active`. Suspension can kill synthesis with
    /// the controller still reading `.speaking`; that lie becomes a clean
    /// pause here instead of a dead button.
    func reconcileOnReturn() {
        if TransportTruth.needsReconcile(state: speech.state, hasLiveUtterances: speech.hasLiveUtterances) {
            speech.pause()
        }
    }

    /// Hands the current word to the persistence slice, if one is attached.
    /// Delegates to the throttled record path, forced: checkpoints fire on
    /// pause, scrub commit and background, never per word.
    private func checkpoint(source: String) {
        if let word = washState.wordIndex {
            record(word, force: true, source: source)
        }
    }

    // MARK: - Unit navigation

    /// Steps the wash one utterance. Playing restarts the queue at the
    /// utterance; paused moves the wash and arms the latch, like a scrub that
    /// lands on an utterance start. Tap-a-word stays lookup-only.
    func stepUtterance(_ delta: Int) {
        let count = min(spoken.utteranceCount, spoken.firstWordOfUtterance.count)
        guard count > 0 else { return }
        let current = spoken.utteranceIndex(forWord: washState.wordIndex ?? 0)
        guard let target = UnitNavigation.clampedUtterance(current: current, delta: delta, count: count) else {
            return
        }
        seekToUtterance(target)
    }

    /// Steps the wash one spoken block. Same play/paused split as utterances.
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

    // MARK: - Lookup

    /// Speaks the card's word. Leaves playback and the card as they are.
    func pronounce(_ word: String) {
        pronouncer.speak(word)
    }

    /// The link chip's open: closes the card with the lookup-close restore
    /// and returns the run's URL for the caller to open.
    func openLinkURL() -> URL? {
        lookup.openLinkURL()
    }

    // MARK: - Notes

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

    // MARK: - Hold

    /// Called when the reader scrolls the page themselves. Auto-scroll stops
    /// following so the page does not fight the finger. Hold applies whether
    /// playback runs or is paused; playback itself is unchanged.
    func userScrolled() {
        guard playbackState.autoScroll else { return }
        playbackState.autoScroll = false
        playbackState.isHeld = true
        telemetry.record(TelemetryName.holdStart, fields: ["reason": "scroll"])
    }

    /// Turning following off enters Hold, whether playback runs or is paused.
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
    /// Moves the wash and the progress without the audio engine.
    ///
    /// The snapshot harness runs in a launch where `AVSpeechSynthesizer`
    /// starts an utterance and then delivers no word boundaries at all, so
    /// every screenshot of playback would show word zero. This drives the same
    /// wash the voice would drive, and nothing else. Production Release builds do not
    /// contain it.
    var washWordIndex: Int { washState.wordIndex ?? 0 }

    func simulateWash(toWord index: Int) {
        guard let slot = spoken.word(at: index) else { return }
        washState.move(to: slot.index)
        playbackState.isPlaying = true
    }
    #endif

    // MARK: - Speech callbacks

    private func advance(to range: SpokenWordRange) {
        guard !playbackState.isScrubbing, !lookup.isOpen else { return }
        guard let index = spoken.wordIndex(utteranceIndex: range.utteranceIndex, blockRange: range.range) else {
            return
        }
        washState.move(to: index)
        playbackState.isPlaying = playbackState.isPlaying
        emitBodyCounters(segment: "voiceTick", word: index)
        record(index, source: "tick")
    }

    private func speechStateChanged(_ state: SpeechState) {
        // Every delegate change is logged, including late callbacks (F20.4).
        telemetry.record("speech.\(state)")
        #if DEBUG || DEVELOPER
        DebugFrameMonitor.shared.noteStateChange()
        #endif
        switch state {
        case .speaking:
            // Observed state change ends the play and lookup-resume
            // intervals that began at their handlers.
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

// MARK: - Card payloads

/// One rendered lookup card. The word index and the pre-tap playback state travel with
/// it, because the card prints both and the close path needs the second.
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

