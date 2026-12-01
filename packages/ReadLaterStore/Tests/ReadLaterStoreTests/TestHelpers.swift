import Foundation
import GRDB
import ReadLaterCore
@testable import ReadLaterStore

/// A store on a fresh temp file, removed when the test finishes.
func makeTemporaryStore(device: String = "test-device", telemetry: TelemetryHub = TelemetryHub()) throws -> (Store, URL) {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ReadLaterStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let store = try Store(databaseURL: dir.appendingPathComponent("store.sqlite"), device: device, telemetry: telemetry)
    return (store, dir)
}

func removeTemporaryStore(at dir: URL) {
    try? FileManager.default.removeItem(at: dir)
}

func makeSamplePlan() -> BlockPlan {
    let text0 = "Attention is a practice, not a talent."
    let text1 = "The mind wanders, and that is normal."
    let block0 = Block(
        id: 0, kind: .prose, confidence: 0.98, reason: "p", text: text0,
        spoken: [Sentence(offset: 0, length: text0.count, text: text0)])
    let block1 = Block(
        id: 1, kind: .prose, confidence: 0.97, reason: "p", text: text1,
        spoken: [Sentence(offset: 0, length: text1.count, text: text1)])
    return BlockPlan(source: "test", sourceSHA256: "abc", blocks: [block0, block1])
}

func makeSampleDocument() -> Document {
    Document(url: URL(string: "https://example.com/article"), title: "Sample", plan: makeSamplePlan())
}

/// One version by its content hash, newest first. Test-only: the library now
/// lists entries, so production has no hash read. A test that holds a stored
/// row after a retire or a re-save still needs the exact version, not the
/// entry's newest one. Decodes like the entry projection so the row heals the
/// same way.
func storedVersion(_ store: Store, contentHash: String) throws -> ReadingPosition? {
    try store.dbQueue.read { db in
        let row = try Row.fetchOne(db, sql: """
            SELECT e.entry_key, e.kind, e.title, e.saved, e.marked_done, e.original_url,
                   v.content_hash, v.document_id, v.total_words, v.word_index, v.furthest,
                   v.extractor_version, v.anchor_hash, v.anchor_head, v.updated_at,
                   d.id AS document_present, d.url AS document_url
            FROM library_version v
            JOIN library_entry e ON e.entry_key = v.entry_key AND e.deleted_at IS NULL
            LEFT JOIN document d ON d.id = v.document_id
            WHERE v.deleted_at IS NULL AND v.content_hash = ?
            ORDER BY v.updated_at DESC, v.rowid DESC
            LIMIT 1
            """, arguments: [contentHash])
        guard let row else { return nil }
        let entryKey: String = row["entry_key"]
        let kind: String = row["kind"]
        let documentString: String = row["document_id"]
        guard let documentID = UUID(uuidString: documentString) else {
            throw StoreError.planDecodingFailed
        }
        // A live document supplies its URL; a released link falls back to
        // the entry key, and a paste stays URL-less. Same rule as the entry
        // projection.
        let live: String? = row["document_present"]
        let documentURL: String? = live != nil ? row["document_url"] : nil
        let urlString: String?
        if live != nil {
            urlString = documentURL.flatMap { $0.isEmpty ? nil : $0 }
        } else {
            urlString = kind == "link" && !entryKey.isEmpty ? entryKey : nil
        }
        let originalURL: String? = row["original_url"]
        let updatedAt: Double = row["updated_at"]
        return ReadingPosition(
            entryKey: entryKey,
            contentHash: row["content_hash"],
            documentID: documentID,
            title: row["title"],
            wordIndex: row["word_index"],
            saved: row["saved"],
            url: urlString.flatMap(URL.init(string:)),
            originalURL: (originalURL?.isEmpty == true ? nil : originalURL).flatMap(URL.init(string:)),
            totalWords: row["total_words"],
            furthest: row["furthest"],
            markedDone: row["marked_done"],
            extractorVersion: row["extractor_version"],
            anchorHash: row["anchor_hash"],
            anchorHead: row["anchor_head"],
            updatedAt: Date(timeIntervalSinceReferenceDate: updatedAt))
    }
}
