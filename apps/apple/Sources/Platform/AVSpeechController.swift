import AVFoundation
import Foundation
import ReadLaterCore
import ReadLaterUI

/// Sentence-queue speech. Word boundaries come from
/// `speechSynthesizer(_:willSpeakRangeOfSpeechString:utterance:)`, which
/// delivers an NSRange into the utterance string; `SpeechQueue` maps it back
/// to a block-text range, so the reported range addresses the block.
@MainActor
public final class AVSpeechController: NSObject, SpeechController {
    private var bridge: SpeechDelegateBridge?
    public var onWord: ((SpokenWordRange) -> Void)?
    public var onStateChange: ((SpeechState) -> Void)?
    public var onProbe: ((SpeechProbeEvent) -> Void)?

    /// A change while speaking restarts from the current word, because the
    /// synthesizer cannot change rate mid-utterance.
    public var rate: Float = 1.0 {
        didSet {
            guard rate != oldValue, state == .speaking else { return }
            rateSettler.push(rate)
            rateTask?.cancel()
            rateTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard let self, !Task.isCancelled, self.state == .speaking else { return }
                guard self.rateSettler.takePending() != nil else { return }
                self.restart(fromWord: self.currentWordIndex)
            }
        }
    }

    public private(set) var state: SpeechState = .idle {
        didSet {
            if state != oldValue { onStateChange?(state) }
        }
    }

    /// Ordered-list voice prefixes by block id (`"3. "`). Set by the
    /// session; nil means no prefix anywhere. The synthesizer speaks the
    /// prefix, and the word callback maps ranges back past it, so the wash
    /// stays on the word (`OrdinalWash` owns the pure offset math and its
    /// tests; this is the wiring).
    public var ordinalPrefixForBlock: ((Int) -> String?)?
    private var utterancePrefixes: [String] = []

    private struct InFlight {
        var epoch: Int
        var utteranceIndex: Int
    }

    private struct HeadTruncation {
        var position: Int
        var text: String
        var shift: Int
    }

    private let synthesizer = AVSpeechSynthesizer()
    private var queue: SpeechQueue?
    private var inFlight: [ObjectIdentifier: InFlight] = [:]
    private var retained: [ObjectIdentifier: AVSpeechUtterance] = [:]
    private var nextToEnqueue = 0
    private var prefetchWindow = SpeechQueue.prefetch
    private var headTruncation: HeadTruncation?
    private var currentWordIndex = 0
    private var heldWord: Int?
    private var rateTask: Task<Void, Never>?
    private var rateSettler = RateSettler()
    private var epoch = 0
    private var warmedUp = false
    private var epochAtFill = 0
    private var warmupIDs = Set<ObjectIdentifier>()
    private var ttfwVoiceStarted = false
    private var ttfwWordDelivered = false
    private var pausedByInterruption = false
    private let telemetry: TelemetryHub
    private var voice: AVSpeechSynthesisVoice?
    private nonisolated(unsafe) var interruptionToken: NSObjectProtocol?

    public init(telemetry: TelemetryHub) {
        self.telemetry = telemetry
        voice = Self.defaultVoice()
        super.init()
        let bridge = SpeechDelegateBridge()
        bridge.owner = self
        self.bridge = bridge
        synthesizer.delegate = bridge
        #if os(iOS)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try? AVAudioSession.sharedInstance().setActive(true)
            interruptionToken = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: nil,
                queue: nil
            ) { [weak self] note in
                Task { @MainActor [weak self] in self?.handleInterruption(note) }
            }
        #endif
    }

    deinit {
        if let token = interruptionToken {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private static func defaultVoice() -> AVSpeechSynthesisVoice? {
        AVSpeechSynthesisVoice(language: "en-US")
            ?? AVSpeechSynthesisVoice.speechVoices().first(where: { $0.language.hasPrefix("en") })
    }

    public func warmUp() {
        guard !warmedUp else { return }
        warmedUp = true
        state = .warming
        let utterance = AVSpeechUtterance(string: " ")
        utterance.rate = utteranceRate
        utterance.voice = voice
        warmupIDs.insert(ObjectIdentifier(utterance))
        retained[ObjectIdentifier(utterance)] = utterance
        synthesizer.speak(utterance)
    }

    public func speak(sentences: [(blockID: Int, sentence: Sentence)], prefetch: Int) {
        epoch += 1
        epochAtFill = epoch
        ttfwVoiceStarted = false
        ttfwWordDelivered = false
        synthesizer.stopSpeaking(at: .immediate)
        inFlight.removeAll()
        retained.removeAll()
        headTruncation = nil
        currentWordIndex = 0
        heldWord = nil
        prefetchWindow = max(1, prefetch)
        queue = SpeechQueue(sentences: sentences)
        nextToEnqueue = 0
        utterancePrefixes = Self.prefixes(for: sentences, provider: ordinalPrefixForBlock)
        guard !(queue?.utterances.isEmpty ?? true) else {
            state = .finished
            return
        }
        state = .speaking
        if telemetry.hasActiveRun {
            telemetry.record(TelemetryName.speakEnqueued, fields: [
                "sentences": String(sentences.count),
            ])
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.epoch == self.epochAtFill, self.state == .speaking else { return }
            self.fillWindow()
        }
    }

    public func pause() {
        hold(reason: .pause)
    }

    public func holdAtWord() {
        hold(reason: .scrub)
    }

    private func hold(reason: SpeechHoldReason) {
        guard state == .speaking else { return }
        epoch += 1
        synthesizer.stopSpeaking(at: .immediate)
        inFlight.removeAll()
        retained.removeAll()
        heldWord = currentWordIndex
        state = .paused
        onProbe?(.held(reason: reason))
    }

    public func resume() {
        guard state == .paused else { return }
        if let word = heldWord {
            heldWord = nil
            restart(fromWord: word)
            return
        }
        if inFlight.isEmpty {
            fillWindow()
            guard !inFlight.isEmpty else {
                state = .finished
                return
            }
            state = .speaking
            return
        }
        synthesizer.continueSpeaking()
        state = .speaking
        onProbe?(.resumed)
    }

    public func stop() {
        epoch += 1
        synthesizer.stopSpeaking(at: .immediate)
        inFlight.removeAll()
        retained.removeAll()
        queue = nil
        headTruncation = nil
        nextToEnqueue = 0
        currentWordIndex = 0
        heldWord = nil
        state = .idle
        onProbe?(.stopped)
    }

    @discardableResult
    public func restart(fromWord index: Int) -> Bool {
        guard let current = queue, !current.utterances.isEmpty else { return false }
        let clamped = min(max(index, 0), current.totalWords - 1)
        guard let start = current.startPosition(forWord: clamped),
              let position = current.utterances.firstIndex(of: start.utterance)
        else { return false }
        epoch += 1
        heldWord = nil
        synthesizer.stopSpeaking(at: .immediate)
        inFlight.removeAll()
        retained.removeAll()
        let remainder = (start.utterance.text as NSString).substring(from: start.characterOffset)
        headTruncation = remainder.isEmpty ? nil : HeadTruncation(
            position: position,
            text: remainder,
            shift: start.characterOffset
        )
        nextToEnqueue = position
        currentWordIndex = clamped
        state = .speaking
        epochAtFill = epoch
        DispatchQueue.main.async { [weak self] in
            guard let self, self.epoch == self.epochAtFill, self.state == .speaking else { return }
            self.fillWindow()
        }
        return true
    }

    @discardableResult
    public func restart(fromUtterance index: Int) -> Bool {
        guard let current = queue, !current.utterances.isEmpty else { return false }
        let clamped = min(max(index, 0), current.utterances.count - 1)
        return restart(fromWord: current.utterances[clamped].firstWordIndex)
    }

    public var canRestart: Bool {
        queue.map { !$0.utterances.isEmpty } ?? false
    }

    public var hasLiveUtterances: Bool {
        !inFlight.isEmpty
    }

    public var health: SpeechProbeSample {
        SpeechProbeSample(
            state: state,
            isSpeaking: synthesizer.isSpeaking,
            isPaused: synthesizer.isPaused,
            queued: inFlight.count,
            word: currentWordIndex
        )
    }

    private var utteranceRate: Float {
        let scaled = AVSpeechUtteranceDefaultSpeechRate * rate
        return min(max(scaled, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    }

    private func fillWindow() {
        guard let current = queue else { return }
        while nextToEnqueue < current.utterances.count,
              current.shouldEnqueueNext(afterFinished: nextToEnqueue - 1, enqueuedAhead: inFlight.count)
        {
            enqueueNext()
        }
    }

    private func enqueueNext() {
        guard let current = queue, nextToEnqueue < current.utterances.count else { return }
        let utterance = current.utterances[nextToEnqueue]
        let text: String
        if let head = headTruncation, head.position == nextToEnqueue {
            let prefix = head.shift == 0 ? prefix(at: nextToEnqueue) : ""
            text = prefix + head.text
        } else {
            text = prefix(at: nextToEnqueue) + utterance.text
        }
        let spoken = AVSpeechUtterance(string: text)
        spoken.rate = utteranceRate
        spoken.voice = voice
        spoken.preUtteranceDelay = 0.0
        let id = ObjectIdentifier(spoken)
        inFlight[id] = InFlight(epoch: epoch, utteranceIndex: nextToEnqueue)
        retained[id] = spoken
        telemetry.record(TelemetryName.speechEnqueue, fields: [
            "utterance": String(nextToEnqueue),
            "inFlight": String(inFlight.count),
        ])
        nextToEnqueue += 1
        synthesizer.speak(spoken)
    }

    private func prefix(at position: Int) -> String {
        guard position >= 0, position < utterancePrefixes.count else { return "" }
        return utterancePrefixes[position]
    }

    private static func prefixes(
        for sentences: [(blockID: Int, sentence: Sentence)],
        provider: ((Int) -> String?)?
    ) -> [String] {
        guard let provider else { return Array(repeating: "", count: sentences.count) }
        var seen = Set<Int>()
        return sentences.map { entry in
            guard !seen.contains(entry.blockID) else { return "" }
            seen.insert(entry.blockID)
            return provider(entry.blockID) ?? ""
        }
    }

    private func handleInterruption(_ note: Notification) {
        #if os(iOS)
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw)
            else { return }
            onProbe?(.interrupted(type: raw, state: state))
            switch type {
            case .began:
                if state == .speaking {
                    pausedByInterruption = true
                    hold(reason: .interruption)
                }
            case .ended:
                let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                    .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
                defer { pausedByInterruption = false }
                guard pausedByInterruption, options.contains(.shouldResume), state == .paused else { return }
                resume()
            @unknown default:
                break
            }
        #endif
    }
}

extension AVSpeechController {
    fileprivate func handleDidStart(utteranceID: ObjectIdentifier) {
        guard let entry = inFlight[utteranceID], !warmupIDs.contains(utteranceID) else { return }
        state = .speaking
        onProbe?(.utteranceStarted(utterance: entry.utteranceIndex))
        telemetry.record(TelemetryName.utteranceStart, fields: [
            "utterance": String(entry.utteranceIndex),
        ])
        if !ttfwVoiceStarted {
            ttfwVoiceStarted = true
            if telemetry.hasActiveRun {
                telemetry.record(TelemetryName.speechDidStart)
            }
        }
    }

    fileprivate func handleWord(range: NSRange, utteranceID: ObjectIdentifier) {
        guard let current = queue,
              let entry = inFlight[utteranceID], entry.epoch == epoch,
              entry.utteranceIndex < current.utterances.count
        else { return }
        let utterance = current.utterances[entry.utteranceIndex]
        let headShift: Int? = {
            guard let head = headTruncation, head.position == entry.utteranceIndex else { return nil }
            return head.shift
        }()
        let prefixLength = (headShift == nil || headShift == 0) ? (prefix(at: entry.utteranceIndex) as NSString).length : 0
        let adjusted: NSRange
        if prefixLength > 0 {
            guard let shifted = OrdinalWash.sentenceRange(forReportedRange: range, prefixLength: prefixLength) else {
                guard let word = current.spokenWordRange(
                    reportedRange: NSRange(location: 0, length: 1),
                    in: utterance
                ), let global = current.wordIndex(reportedRange: NSRange(location: 0, length: 1), in: utterance) else { return }
                currentWordIndex = global
                noteFirstWordDelivered()
                onWord?(word)
                return
            }
            adjusted = shifted
        } else if let shift = headShift, shift > 0 {
            adjusted = NSRange(location: range.location + shift, length: range.length)
        } else {
            adjusted = range
        }
        guard let word = current.spokenWordRange(reportedRange: adjusted, in: utterance),
              let global = current.wordIndex(reportedRange: adjusted, in: utterance)
        else { return }
        currentWordIndex = global
        onProbe?(.boundary(utterance: entry.utteranceIndex, word: global))
        if !ttfwWordDelivered {
            ttfwWordDelivered = true
            if telemetry.hasActiveRun {
                telemetry.record(TelemetryName.firstWord)
            }
        }
        onWord?(word)
    }

    private func noteFirstWordDelivered() {
        guard !ttfwWordDelivered else { return }
        ttfwWordDelivered = true
        if telemetry.hasActiveRun {
            telemetry.record(TelemetryName.firstWord)
        }
    }

    fileprivate func handleDidFinish(utteranceID: ObjectIdentifier) {
        if warmupIDs.remove(utteranceID) != nil {
            retained.removeValue(forKey: utteranceID)
            if state == .warming { state = .idle }
            return
        }
        guard let entry = inFlight.removeValue(forKey: utteranceID), entry.epoch == epoch else { return }
        retained.removeValue(forKey: utteranceID)
        telemetry.record(TelemetryName.speechDidFinish, fields: [
            "utterance": String(entry.utteranceIndex),
            "inFlight": String(inFlight.count),
            "nextToEnqueue": String(nextToEnqueue),
            "state": String(describing: state),
        ])
        guard let current = queue else { return }
        if current.shouldEnqueueNext(afterFinished: entry.utteranceIndex, enqueuedAhead: inFlight.count),
           nextToEnqueue < current.utterances.count
        {
            enqueueNext()
            return
        }
        if inFlight.isEmpty, nextToEnqueue >= current.utterances.count {
            state = .finished
            onProbe?(.finished)
        }
    }

    fileprivate func handleDidPause(utteranceID: ObjectIdentifier) {
        let tracked = inFlight[utteranceID] != nil
        telemetry.record(TelemetryName.speechDidPause, fields: [
            "tracked": String(tracked),
            "state": String(describing: state),
        ])
        guard tracked else { return }
        if state == .speaking { state = .paused }
    }

    fileprivate func handleDidResume(utteranceID: ObjectIdentifier) {
        let tracked = inFlight[utteranceID] != nil
        telemetry.record(TelemetryName.speechDidResume, fields: [
            "tracked": String(tracked),
            "state": String(describing: state),
        ])
        guard tracked else { return }
        if state == .paused { state = .speaking }
    }

    fileprivate func handleDidCancel(utteranceID: ObjectIdentifier) {
        onProbe?(.cancelled(tracked: inFlight[utteranceID] != nil, state: state))
        if warmupIDs.remove(utteranceID) != nil {
            retained.removeValue(forKey: utteranceID)
            if state == .warming { state = .idle }
            return
        }
        guard let entry = inFlight[utteranceID], entry.epoch == epoch else { return }
        inFlight.removeValue(forKey: utteranceID)
        retained.removeValue(forKey: utteranceID)
        if inFlight.isEmpty, state == .speaking {
            state = .paused
        }
    }
}

private final class SpeechDelegateBridge: NSObject, AVSpeechSynthesizerDelegate {
    weak var owner: AVSpeechController?

    func speechSynthesizer(_: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak owner] in owner?.handleDidStart(utteranceID: id) }
    }

    func speechSynthesizer(
        _: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString range: NSRange,
        utterance: AVSpeechUtterance
    ) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak owner] in owner?.handleWord(range: range, utteranceID: id) }
    }

    func speechSynthesizer(_: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak owner] in owner?.handleDidFinish(utteranceID: id) }
    }

    func speechSynthesizer(_: AVSpeechSynthesizer, didPause utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak owner] in owner?.handleDidPause(utteranceID: id) }
    }

    func speechSynthesizer(_: AVSpeechSynthesizer, didResume utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak owner] in owner?.handleDidResume(utteranceID: id) }
    }

    func speechSynthesizer(_: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak owner] in owner?.handleDidCancel(utteranceID: id) }
    }
}
