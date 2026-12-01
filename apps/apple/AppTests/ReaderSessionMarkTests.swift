import ReadLaterCore
import ReadLaterUI
import XCTest
@testable import ReadLater

/// The reader's human finished state: one value for the menu label, the
/// undo and the library checkmark. The store write owns the flip, so a
/// failed write must leave the label alone (research
/// `spec/library-identity.md` §5).
@MainActor
final class ReaderSessionMarkTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "app.readlater.marktests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func test_markFlipsTheStateAfterTheWriteLands() {
        let session = makeSession()
        var writes: [Bool] = []
        session.onMarkFinished = { marked in
            writes.append(marked)
            return true
        }
        XCTAssertFalse(session.isMarkedFinished)

        session.setMarkedFinished(true)

        XCTAssertTrue(session.isMarkedFinished)
        XCTAssertEqual(writes, [true])
    }

    func test_undoFlipsTheStateBack() {
        let session = makeSession()
        session.onMarkFinished = { _ in true }
        session.setMarkedFinished(true)

        session.setMarkedFinished(false)

        XCTAssertFalse(session.isMarkedFinished)
    }

    func test_failedWriteLeavesTheLabelAlone() {
        let session = makeSession()
        session.onMarkFinished = { _ in false }

        session.setMarkedFinished(true)

        XCTAssertFalse(session.isMarkedFinished, "a failed write must not flip the label")
    }

    func test_sameValueDoesNotWrite() {
        let session = makeSession()
        var calls = 0
        session.onMarkFinished = { _ in
            calls += 1
            return true
        }

        session.setMarkedFinished(false)

        XCTAssertEqual(calls, 0, "setting the value it already has is a no-op")
    }

    func test_openWithAMarkStartsFinished() {
        let session = makeSession(markedDone: true)
        XCTAssertTrue(session.isMarkedFinished, "a reopened marked article shows Undo at once")
    }

    private func makeSession(markedDone: Bool = false) -> ReaderSession {
        ReaderSession(
            seed: ReaderSeed(
                document: ArticleLibrary.demo, savedWordIndex: nil,
                entryKey: "https://example.com/article", markedDone: markedDone),
            speech: ScriptedSpeechController(millisecondsPerWord: 60_000),
            lookupProvider: MarkFakeLookup(),
            packs: PackRegistry(defaults: defaults),
            connectivity: Connectivity(status: .online),
            telemetry: TelemetryHub(),
            speedStore: SpeedStore(defaults: defaults)
        )
    }
}

private final class MarkFakeLookup: LookupProvider {
    func lookup(_ word: String) async -> LookupOutcome {
        .miss(.notInDictionary)
    }
}
