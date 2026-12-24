import AVFoundation

@MainActor
final class WordPronouncer {
    private let synthesizer = AVSpeechSynthesizer()
    private var voice: AVSpeechSynthesisVoice?
    private var voiceLookup: Task<Void, Never>?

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

private struct ResolvedVoice: @unchecked Sendable {
    let value: AVSpeechSynthesisVoice?
}
