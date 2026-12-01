import Foundation
import GRDB
import Testing
import ReadLaterCore
@testable import ReadLaterStore

/// The Entry/Version tables: one migration creates both and backfills every
/// started article; v10 drops the flat row after the switch. Reads and writes
/// use the entry tables only (research `spec/library-identity.md` §§3, 6;
/// `SCOPE.md` §5 2026-11-30).
@Suite("Entry and version tables")
struct LibraryTablesTests {
    @Test("Migration backfills every stored row shape")
    func migrationBackfillsRows() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadLaterStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { removeTemporaryStore(at: dir) }
        let databaseURL = dir.appendingPathComponent("store.sqlite")

        let plan = makeSamplePlan()
        let total = SpokenWordNumbering(plan: plan).totalWords
        let planJSON = try #require(String(data: try JSONEncoder().encode(plan), encoding: .utf8))
        let documentID = UUID()

        let queue = try DatabaseQueue(path: databaseURL.path)
        try makeMigrator().migrate(queue, upTo: "v7_library_identity")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO document(id, url, title, added_at, plan_json) VALUES (?, ?, ?, ?, ?)
                """, arguments: [
                    documentID.uuidString, "https://example.com/a", "Live", 100.0, planJSON,
                ])
            // Two link rows under one canonical URL: one entry, two versions.
            try Self.insertPosition(
                db, hash: "hash-old", documentID: documentID.uuidString,
                title: "Old", word: 2, saved: false, markedDone: false,
                url: "https://example.com/a", originalURL: nil, total: total,
                extractor: 1, furthest: 4, updatedAt: 200.0)
            try Self.insertPosition(
                db, hash: "hash-new", documentID: documentID.uuidString,
                title: "New", word: 6, saved: true, markedDone: false,
                url: "https://example.com/a", originalURL: nil, total: total,
                extractor: 1, furthest: 6, updatedAt: 300.0)
            // Released row: no document, no URL, only the pasted link.
            try Self.insertPosition(
                db, hash: "hash-released", documentID: UUID().uuidString,
                title: "Released", word: 1, saved: false, markedDone: false,
                url: nil, originalURL: "HTTPS://EXAMPLE.COM/b?utm_source=x#frag",
                total: total, extractor: 1, furthest: 1, updatedAt: 250.0)
            // Pasted text: no URL at all, human done set.
            try Self.insertPosition(
                db, hash: "hash-paste", documentID: UUID().uuidString,
                title: "Pasted", word: 3, saved: false, markedDone: true,
                url: nil, originalURL: nil, total: total,
                extractor: 1, furthest: 3, updatedAt: 400.0)
        }

        let store = try Store(databaseURL: databaseURL, device: "test-device", telemetry: TelemetryHub())
        let entries = try Self.entries(store)
        #expect(entries.map(\.entryKey) == [
            "https://example.com/a", "https://example.com/b", "paste:hash-paste",
        ])
        #expect(entries.map(\.kind) == ["link", "link", "paste"])

        // One link entry merges both rows: newest title, max saved, min
        // created, max updated.
        let linked = try #require(entries.first)
        #expect(linked.title == "New")
        #expect(linked.saved == true)
        #expect(linked.markedDone == false)
        #expect(linked.createdAt == 100.0)
        #expect(linked.updatedAt == 300.0)

        let versions = try Self.versions(store)
        #expect(versions.count == 4)
        let linkVersions = versions.filter { $0.entryKey == "https://example.com/a" }
        #expect(linkVersions.map(\.contentHash).sorted() == ["hash-new", "hash-old"])
        // The flat furthest copies; the version total is the stored one.
        #expect(linkVersions.first { $0.contentHash == "hash-old" }?.furthest == 4)
        #expect(linkVersions.first { $0.contentHash == "hash-new" }?.wordIndex == 6)
        #expect(linkVersions.allSatisfy { $0.totalWords == total })

        // Released row keeps link identity; pasted row keys on the hash.
        let released = try #require(entries.first { $0.entryKey == "https://example.com/b" })
        #expect(released.kind == "link")
        // v9 moves the pasted link onto the entry as provenance.
        #expect(released.originalURL == "HTTPS://EXAMPLE.COM/b?utm_source=x#frag")
        let pasted = try #require(entries.first { $0.entryKey == "paste:hash-paste" })
        #expect(pasted.markedDone == true)
        #expect(pasted.createdAt == 400.0)

        // Re-running the app is idempotent: no second migration pass, no
        // duplicates.
        let reopened = try Store(databaseURL: databaseURL, device: "test-device", telemetry: TelemetryHub())
        #expect(try Self.entries(reopened).count == 3)
        #expect(try Self.versions(reopened).count == 4)
    }

    @Test("v10 leaves a populated v9 store on the fresh-install schema")
    func upgradeMatchesFreshSchema() throws {
        let upDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadLaterStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: upDir, withIntermediateDirectories: true)
        defer { removeTemporaryStore(at: upDir) }
        let upURL = upDir.appendingPathComponent("store.sqlite")

        // A populated previous-schema store: one flat row and the identity
        // rows v8 would have written beside it.
        let queue = try DatabaseQueue(path: upURL.path)
        try makeMigrator().migrate(queue, upTo: "v9_entry_original_url")
        try queue.write { db in
            try Self.insertPosition(
                db, hash: "upgrade-hash", documentID: UUID().uuidString,
                title: "Upgrade", word: 4, saved: true, markedDone: false,
                url: "https://example.com/upgrade", originalURL: nil, total: 50,
                extractor: 1, furthest: 4, updatedAt: 1000.0)
            try LibraryIdentity.upsertEntry(
                db, entryKey: "https://example.com/upgrade", kind: "link",
                title: "Upgrade", saved: true, markedDone: false, originalURL: nil,
                createdAt: 1000, updatedAt: 1000)
            try LibraryIdentity.upsertVersion(
                db, entryKey: "https://example.com/upgrade", contentHash: "upgrade-hash",
                extractorVersion: 1, documentID: UUID().uuidString,
                totalWords: 50, wordIndex: 4, furthest: 4,
                anchorHash: "", anchorHead: "", fetchedAt: 1000, updatedAt: 1000)
        }

        let upgraded = try Store(
            databaseURL: upURL, device: "test-device", telemetry: TelemetryHub())

        // The place survives the drop; no query reads the flat row.
        let row = try #require(try storedVersion(upgraded, contentHash: "upgrade-hash"))
        #expect(row.entryKey == "https://example.com/upgrade")
        #expect(row.wordIndex == 4)
        #expect(row.saved == true)

        // A fresh install runs the same chain and lands on the same schema.
        let freshDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadLaterStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: freshDir, withIntermediateDirectories: true)
        defer { removeTemporaryStore(at: freshDir) }
        let freshURL = freshDir.appendingPathComponent("store.sqlite")
        _ = try Store(databaseURL: freshURL, device: "test-device", telemetry: TelemetryHub())

        let upgradedSchema = try Self.schema(upURL)
        let freshSchema = try Self.schema(freshURL)
        #expect(upgradedSchema == freshSchema)
        #expect(!upgradedSchema.contains { $0.contains("reading_position") })
    }

    @Test("Saving a document writes one entry and version")
    func saveDocumentWritesIdentity() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var document = makeSampleDocument()
        document.originalURL = URL(string: "https://short.link/x?utm_source=feed")
        try store.save(document: document)

        let key = CanonicalURL.canonicalize("https://example.com/article")
        let entry = try #require(try Self.entry(store, key: key))
        #expect(entry.kind == "link")
        #expect(entry.title == document.title)
        #expect(entry.createdAt == document.addedAt.timeIntervalSinceReferenceDate)

        let version = try #require(try Self.version(
            store, entryKey: key, contentHash: Store.resumeKey(for: document)))
        #expect(version.documentID == document.id.uuidString)
        #expect(version.totalWords == SpokenWordNumbering(plan: document.plan).totalWords)
        #expect(version.wordIndex == 0)
        #expect(version.extractorVersion == document.plan.extractorVersion)
    }

    @Test("Position writes land on the version and the entry")
    func positionWritesEntryAndVersion() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        let hash = Store.resumeKey(for: document)
        let key = LibraryIdentity.entryKey(for: document)
        try store.recordPosition(of: document, wordIndex: 5)
        try store.recordPosition(of: document, wordIndex: 2)

        let version = try #require(try Self.version(
            store, entryKey: key, contentHash: hash))
        #expect(version.wordIndex == 2)
        #expect(version.furthest == 5)
        #expect(version.totalWords == SpokenWordNumbering(plan: document.plan).totalWords)

        // The human flag reaches the entry and can be cleared again.
        try store.setSaved(entryKey: key, saved: true)
        #expect(try Self.entry(store, key: key)?.saved == true)
        try store.setSaved(entryKey: key, saved: false)
        #expect(try Self.entry(store, key: key)?.saved == false)
    }

    @Test("A raw page write ensures the identity rows exist")
    func rawPageWritesIdentity() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        let page = RawPage(html: "<p>x</p>", status: 200,
                           finalURL: URL(string: "https://example.com/a")!)
        // No save and no tick: the reader persists the page first.
        try store.saveRawPage(page, for: document)

        let key = LibraryIdentity.entryKey(for: document)
        #expect(try Self.entry(store, key: key) != nil)
        let version = try #require(try Self.version(
            store, entryKey: key, contentHash: Store.resumeKey(for: document)))
        #expect(version.totalWords == SpokenWordNumbering(plan: document.plan).totalWords)
    }

    @Test("Link and paste stay separate even for identical bytes")
    func linkAndPasteKeysStayDisjoint() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let link = makeSampleDocument()
        try store.save(document: link)
        try store.recordPosition(of: link, wordIndex: 4)

        var paste = makeSampleDocument()
        paste.id = UUID()
        paste.url = nil
        paste.originalURL = nil
        // Same plan hash as the link: only the key namespace separates them.
        #expect(Store.resumeKey(for: paste) == Store.resumeKey(for: link))
        try store.save(document: paste)

        let linkKey = CanonicalURL.canonicalize("https://example.com/article")
        let pasteKey = "paste:" + Store.resumeKey(for: paste)
        #expect(try Self.entry(store, key: linkKey)?.kind == "link")
        #expect(try Self.entry(store, key: pasteKey)?.kind == "paste")
        #expect(try Self.versions(store).count == 2)
    }

    // MARK: - Row helpers

    struct EntryRow {
        var entryKey: String
        var kind: String
        var title: String
        var saved: Bool
        var markedDone: Bool
        var originalURL: String?
        var createdAt: Double
        var updatedAt: Double
    }

    struct VersionRow {
        var entryKey: String
        var contentHash: String
        var extractorVersion: Int
        var documentID: String
        var totalWords: Int
        var wordIndex: Int
        var furthest: Int
        var anchorHash: String
        var anchorHead: String
    }

    static func entries(_ store: Store) throws -> [EntryRow] {
        try store.dbQueue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT entry_key, kind, title, saved, marked_done, original_url, created_at, updated_at
                FROM library_entry ORDER BY entry_key
                """).map { row in
                    EntryRow(
                        entryKey: row["entry_key"], kind: row["kind"], title: row["title"],
                        saved: row["saved"], markedDone: row["marked_done"],
                        originalURL: row["original_url"],
                        createdAt: row["created_at"], updatedAt: row["updated_at"])
                }
        }
    }

    static func entry(_ store: Store, key: String) throws -> EntryRow? {
        try entries(store).first { $0.entryKey == key }
    }

    static func versions(_ store: Store) throws -> [VersionRow] {
        try store.dbQueue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT entry_key, content_hash, extractor_version, document_id, total_words,
                       word_index, furthest, anchor_hash, anchor_head
                FROM library_version ORDER BY entry_key, content_hash
                """).map { row in
                    VersionRow(
                        entryKey: row["entry_key"], contentHash: row["content_hash"],
                        extractorVersion: row["extractor_version"], documentID: row["document_id"],
                        totalWords: row["total_words"], wordIndex: row["word_index"],
                        furthest: row["furthest"], anchorHash: row["anchor_hash"],
                        anchorHead: row["anchor_head"])
                }
        }
    }

    static func version(_ store: Store, entryKey: String, contentHash: String) throws -> VersionRow? {
        try versions(store).first { $0.entryKey == entryKey && $0.contentHash == contentHash }
    }

    /// Every table, index and trigger with its exact CREATE SQL. A fresh
    /// install and an upgrade must produce the same text.
    static func schema(_ databaseURL: URL) throws -> [String] {
        let queue = try DatabaseQueue(path: databaseURL.path)
        return try queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT type, name, sql FROM sqlite_master
                WHERE name NOT LIKE 'sqlite_%'
                ORDER BY type, name
                """).map { row in
                    let type: String = row["type"]
                    let name: String = row["name"]
                    let sql: String? = row["sql"]
                    return "\(type)|\(name)|\(sql ?? "")"
                }
        }
    }

    static func insertPosition(
        _ db: Database, hash: String, documentID: String, title: String,
        word: Int, saved: Bool, markedDone: Bool, url: String?, originalURL: String?,
        total: Int, extractor: Int, furthest: Int, updatedAt: Double
    ) throws {
        try db.execute(sql: """
            INSERT INTO reading_position(
                content_hash, document_id, title, word_index, finished, saved, url, original_url,
                total_words, extractor_version, furthest, marked_done, anchor_hash, anchor_head,
                updated_at)
            VALUES (?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?, ?, '', '', ?)
            """, arguments: [
                hash, documentID, title, word, saved, url, originalURL,
                total, extractor, furthest, markedDone, updatedAt,
            ])
    }
}
