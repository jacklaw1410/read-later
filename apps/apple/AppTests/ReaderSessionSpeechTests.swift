import ReadLaterCore
import ReadLaterUI
import XCTest
@testable import ReadLater

/// The session-to-voice seam for the pull-quote policy. The D17 gate needs
/// the queued utterances, not only the index helpers: a wash that includes
/// the quote while the voice omits it freezes the wash after the quote.
@MainActor
final class ReaderSessionSpeechTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "app.readlater.speechtests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    private var quoteText: String { "To read slowly is to refuse the attention economy." }

    /// D17 seed: the quote text occurs once in body prose and once as the
    /// pull-quote block. Block ids name both positions.
    private func document() -> Document {
        let blocks: [Block] = [
            Block(id: 1, kind: .prose, confidence: 0.95, reason: "test", text: quoteText),
            Block(id: 2, kind: .pullQuote, confidence: 0.9, reason: "test", text: quoteText),
            Block(id: 3, kind: .prose, confidence: 0.95, reason: "test", text: "After the quote stands another sentence."),
        ]
        let plan = SpokenPlanBuilder.build(blocks: blocks, source: "test", sourceSHA256: "00")
        return Document(url: nil, title: "Test", plan: plan)
    }

    private func makeSession(policy: PullQuotePolicy) -> (ReaderSession, RecordingSpeech) {
        let speech = RecordingSpeech()
        let session = ReaderSession(
            seed: ReaderSeed(document: document(), savedWordIndex: nil, pullQuotePolicy: policy),
            speech: speech,
            lookupProvider: SpeechFakeLookup(),
            packs: PackRegistry(defaults: defaults),
            connectivity: Connectivity(status: .online),
            telemetry: TelemetryHub(),
            speedStore: SpeedStore(defaults: defaults)
        )
        return (session, speech)
    }

    func testReadTwiceQueuesTheQuoteAtBothPositionsInDocumentOrder() {
        let (session, speech) = makeSession(policy: .readTwice)

        session.togglePlay()

        XCTAssertEqual(speech.queuedBlockIDs, [1, 2, 3], "the quote must reach the voice, in document order")
        XCTAssertEqual(
            speech.queuedTexts.filter { $0 == quoteText }.count,
            2,
            "the quote text must sound exactly twice: body position and quote position"
        )
        XCTAssertEqual(
            speech.queuedWordCount,
            session.spoken.totalWords,
            "the queue and the wash index must count the same words"
        )
        // The wash visits both positions: block 1 and block 2 carry slots.
        let visited = Set(session.spoken.words.map(\.blockID))
        XCTAssertTrue(visited.contains(1), "wash skips the body position")
        XCTAssertTrue(visited.contains(2), "wash skips the pull-quote position")
    }

    func testNeverSpokenKeepsTheQuoteOutOfTheQueue() {
        let (session, speech) = makeSession(policy: .neverSpoken)

        session.togglePlay()

        XCTAssertEqual(speech.queuedBlockIDs, [1, 3])
        XCTAssertEqual(
            speech.queuedTexts.filter { $0 == quoteText }.count,
            1,
            "the veto path keeps only the body occurrence"
        )
        XCTAssertEqual(speech.queuedWordCount, session.spoken.totalWords)
        XCTAssertFalse(Set(session.spoken.words.map(\.blockID)).contains(2))
    }
}

/// Records what the session hands the voice. No clock, no audio.
@MainActor
private final class RecordingSpeech: SpeechController {
    var onWord: ((SpokenWordRange) -> Void)?
    var onStateChange: ((SpeechState) -> Void)?
    private(set) var state: SpeechState = .idle {
        didSet {
            guard state != oldValue else { return }
            onStateChange?(state)
        }
    }

    var rate: Float = 1
    private(set) var queuedBlockIDs: [Int] = []
    private(set) var queuedTexts: [String] = []
    private(set) var queuedWordCount = 0

    func warmUp() {}

    func speak(sentences: [(blockID: Int, sentence: Sentence)], prefetch: Int) {
        queuedBlockIDs = sentences.map(\.blockID)
        queuedTexts = sentences.map(\.sentence.text)
        queuedWordCount = sentences.reduce(0) { total, entry in
            total + SpokenWordNumbering.wordRanges(in: entry.sentence.text, base: 0).count
        }
        state = .speaking
    }

    func pause() { state = .paused }
    func holdAtWord() { state = .paused }
    func resume() { state = .speaking }
    func stop() { state = .idle }
    var canRestart: Bool { false }
    func restart(fromWord index: Int) -> Bool { false }
    func restart(fromUtterance index: Int) -> Bool { false }
    var hasLiveUtterances: Bool { false }
}

private final class SpeechFakeLookup: LookupProvider {
    func lookup(_ word: String) async -> LookupOutcome {
        .miss(.notInDictionary)
    }
}
