import Foundation

public struct SpeechProbeSample: Equatable, Sendable {
    public var state: SpeechState
    public var isSpeaking: Bool
    public var isPaused: Bool
    public var queued: Int
    public var word: Int

    public init(
        state: SpeechState,
        isSpeaking: Bool,
        isPaused: Bool,
        queued: Int,
        word: Int
    ) {
        self.state = state
        self.isSpeaking = isSpeaking
        self.isPaused = isPaused
        self.queued = queued
        self.word = word
    }
}

public enum SpeechHoldReason: Sendable, Equatable {
    case pause
    case scrub
    case interruption
}

public enum SpeechProbeEvent: Sendable, Equatable {
    case utteranceStarted(utterance: Int)
    case boundary(utterance: Int, word: Int)
    case held(reason: SpeechHoldReason)
    case resumed
    case cancelled(tracked: Bool, state: SpeechState)
    case interrupted(type: UInt, state: SpeechState)
    case finished
    case stopped
}
