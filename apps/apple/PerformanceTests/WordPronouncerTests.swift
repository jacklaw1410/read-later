import AVFoundation
import XCTest

@MainActor
final class WordPronouncerTests: XCTestCase {
    func testSpeechStartsOnlyOnPronounce() async {
        let counters = Counters()
        let synthesizer = RecordingSynthesizer()
        let pronouncer = WordPronouncer(
            makeSynthesizer: {
                counters.increment("synthesizer")
                return synthesizer
            },
            lookupVoice: {
                counters.increment("voice")
                return nil
            }
        )

        XCTAssertEqual(counters.value("synthesizer"), 0)
        XCTAssertEqual(counters.value("voice"), 0)

        pronouncer.speak("read")
        await waitUntil { synthesizer.spoken.count == 1 }
        XCTAssertEqual(counters.value("synthesizer"), 1)
        XCTAssertEqual(synthesizer.spoken.map(\.speechString), ["read"])
        XCTAssertEqual(synthesizer.stopped, 1)
        XCTAssertEqual(counters.value("voice"), 1)

        pronouncer.speak("later")
        await waitUntil { synthesizer.spoken.count == 2 }
        XCTAssertEqual(counters.value("synthesizer"), 1)
        XCTAssertEqual(counters.value("voice"), 1)
        XCTAssertEqual(synthesizer.spoken.map(\.speechString), ["read", "later"])
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0 ..< 100 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class Counters: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func increment(_ key: String) {
        lock.withLock { counts[key, default: 0] += 1 }
    }

    func value(_ key: String) -> Int {
        lock.withLock { counts[key, default: 0] }
    }
}

@MainActor
private final class RecordingSynthesizer: WordSynthesizing {
    private(set) var spoken: [AVSpeechUtterance] = []
    private(set) var stopped = 0

    @discardableResult
    func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool {
        stopped += 1
        return false
    }

    func speak(_ utterance: AVSpeechUtterance) {
        spoken.append(utterance)
    }
}
