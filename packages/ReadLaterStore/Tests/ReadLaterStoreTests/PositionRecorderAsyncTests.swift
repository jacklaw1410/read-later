import Foundation
import Testing
import ReadLaterCore
@testable import ReadLaterStore

@Suite("Awaitable writer queue")
struct PositionRecorderAsyncTests {
    @Test("Awaitable save writes the row off main")
    func saveDocumentWritesRow() async throws {
        let hub = TelemetryHub()
        let (store, dir) = try makeTemporaryStore(telemetry: hub)
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        let recorder = PositionRecorder(store: store)
        #expect(await recorder.saveDocument(document))
        #expect(try store.document(id: document.id) == document)

        let events = hub.telemetryLog.tail(20).filter { $0.event == TelemetryName.storeWrite }
        let save = events.first { $0.fields["write"] == "save.document" }
        #expect(save?.fields["main"] == "0")
    }

    @Test("Awaitable save reports a failed write")
    func saveDocumentReportsFailure() async throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }
        try dropDocumentTable(store)

        let recorder = PositionRecorder(store: store)
        #expect(await recorder.saveDocument(makeSampleDocument()) == false)
    }

    @Test("Awaitable retire seeds the new place and drops the old")
    func retireOnRefetchSeedsNewRow() async throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var old = makeSampleDocument()
        old.plan.sourceSHA256 = "old"
        try store.save(document: old)
        try store.recordPosition(of: old, wordIndex: 2)
        let oldRow = try #require(try storedVersion(store, contentHash: Store.resumeKey(for: old)))

        var fresh = makeSampleDocument()
        fresh.plan.sourceSHA256 = "new"
        try store.save(document: fresh)

        let recorder = PositionRecorder(store: store)
        #expect(await recorder.retireOnRefetch(
            oldRow: oldRow, newDocument: fresh, startWord: 1))
        #expect(try storedVersion(store, contentHash: Store.resumeKey(for: old)) == nil)
        #expect(try storedVersion(store, contentHash: Store.resumeKey(for: fresh)) != nil)
    }

    private func dropDocumentTable(_ store: Store) throws {
        try store.dbQueue.write { db in
            try db.execute(sql: "DROP TABLE document")
        }
    }
}
