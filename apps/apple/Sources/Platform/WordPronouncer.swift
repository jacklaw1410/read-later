import AVFoundation

@MainActor
protocol WordSynthesizing: AnyObject {
    @discardableResult
    func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool
    func speak(_ utterance: AVSpeechUtterance)
}

extension AVSpeechSynthesizer: WordSynthesizing {}

@MainActor
final class WordPronouncer {
    private let makeSynthesizer: () -> any WordSynthesizing
    private let lookupVoice: @Sendable () -> AVSpeechSynthesisVoice?
    private lazy var synthesizer: any WordSynthesizing = makeSynthesizer()
    private var voice: AVSpeechSynthesisVoice?
    private var voiceLookup: Task<Void, Never>?

    init(
        makeSynthesizer: @escaping () -> any WordSynthesizing = { AVSpeechSynthesizer() },
        lookupVoice: @escaping @Sendable () -> AVSpeechSynthesisVoice? = {
            AVSpeechSynthesisVoice(language: "en-US")
        }
    ) {
        self.makeSynthesizer = makeSynthesizer
        self.lookupVoice = lookupVoice
    }

    func speak(_ word: String) {
        if voice != nil {
            speakNow(word)
            return
        }
        let lookup = prepare()
        Task { @MainActor [weak self] in
            await lookup.value
            self?.speakNow(word)
        }
    }

    private func prepare() -> Task<Void, Never> {
        if let voiceLookup { return voiceLookup }
        let lookupVoice = self.lookupVoice
        let lookup = Task { [weak self] in
            let resolved = await Task.detached(priority: .utility) {
                ResolvedVoice(value: lookupVoice())
            }.value
            self?.voice = resolved.value
        }
        voiceLookup = lookup
        return lookup
    }

    private func speakNow(_ word: String) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: word)
        utterance.voice = voice
        synthesizer.speak(utterance)
    }
}

private struct ResolvedVoice: @unchecked Sendable {
    let value: AVSpeechSynthesisVoice?
}
