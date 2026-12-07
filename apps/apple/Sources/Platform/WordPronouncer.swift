import AVFoundation

/// Speaks one word when the reader taps the pronounce control on a card.
///
/// A second synthesizer, not the reader's `AVSpeechController`. The reader's
/// sentence queue, word callbacks and pause snapshot stay untouched, so a
/// pronounce tap cannot change playback state. The engine is the system voice
/// because no pronunciation audio ships in the dictionary pack yet.
@MainActor
final class WordPronouncer {
    private let synthesizer = AVSpeechSynthesizer()
    private var voice: AVSpeechSynthesisVoice?
    private var voiceLookup: Task<Void, Never>?

    /// Resolves the system voice away from the main actor. The voice lookup
    /// can block while the speech service starts; doing it on the main actor
    /// froze article open and app termination on the iOS 27.2 simulator.
    func prepare() {
        guard voiceLookup == nil else { return }
        voiceLookup = Task { [weak self] in
            let resolved = await Task.detached(priority: .utility) {
                ResolvedVoice(value: AVSpeechSynthesisVoice(language: "en-US"))
            }.value
            self?.voice = resolved.value
        }
    }

    func speak(_ word: String) {
        prepare()
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: word)
        utterance.voice = voice
        synthesizer.speak(utterance)
    }
}

/// Carries the non-Sendable voice across the detached lookup.
private struct ResolvedVoice: @unchecked Sendable {
    let value: AVSpeechSynthesisVoice?
}
