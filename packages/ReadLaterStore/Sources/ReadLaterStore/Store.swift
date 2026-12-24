import Foundation
import GRDB
import ReadLaterCore

public enum StoreError: Error, Sendable, Equatable {
    case planEncodingFailed
    case planDecodingFailed
    case rawPageCorrupted
    case payloadEncodingFailed
}

public struct PhraseOccurrence: Sendable, Hashable {
    public var id: Int64
    public var phraseID: UUID
    public var documentID: UUID
    public var blockID: Int
    public var charOffset: Int
    public var createdAt: Date

    public init(id: Int64, phraseID: UUID, documentID: UUID, blockID: Int, charOffset: Int, createdAt: Date) {
        self.id = id
        self.phraseID = phraseID
        self.documentID = documentID
        self.blockID = blockID
        self.charOffset = charOffset
        self.createdAt = createdAt
    }
}

public struct RawPage: Sendable, Equatable {
    public var html: String
    public var status: Int
    public var finalURL: URL
    public var fetchedAt: Date

    public init(html: String, status: Int, finalURL: URL, fetchedAt: Date = .now) {
        self.html = html
        self.status = status
        self.finalURL = finalURL
        self.fetchedAt = fetchedAt
    }
}

public struct ReadingPosition: Sendable, Hashable, Equatable {
    public var entryKey: String
    public var contentHash: String
    public var documentID: UUID
    public var title: String
    public var wordIndex: Int
    public private(set) var finished: Bool
    public var saved: Bool
    public var url: URL?
    public var originalURL: URL?
    public var totalWords: Int
    public var furthest: Int
    public var markedDone: Bool
    public var extractorVersion: Int
    public var anchorHash: String
    public var anchorHead: String
    public var updatedAt: Date

    public init(
        entryKey: String, contentHash: String, documentID: UUID, title: String,
        wordIndex: Int, saved: Bool = false,
        url: URL? = nil, originalURL: URL? = nil, totalWords: Int = 0, furthest: Int? = nil,
        markedDone: Bool = false, extractorVersion: Int = 0,
        anchorHash: String = "", anchorHead: String = "", updatedAt: Date
    ) {
        let healedTotal = max(0, totalWords)
        let clampedWord = min(max(wordIndex, 0), max(healedTotal - 1, 0))
        self.entryKey = entryKey
        self.contentHash = contentHash
        self.documentID = documentID
        self.title = title
        self.wordIndex = clampedWord
        self.finished = healedTotal > 0 && clampedWord >= healedTotal - 1
        self.saved = saved
        self.url = url
        self.originalURL = originalURL
        self.totalWords = healedTotal
        self.furthest = min(max(furthest ?? clampedWord, 0), max(healedTotal - 1, 0))
        self.markedDone = markedDone
        self.extractorVersion = extractorVersion
        self.anchorHash = anchorHash
        self.anchorHead = anchorHead
        self.updatedAt = updatedAt
    }

    public var reachedEnd: Bool {
        Self.isReachedEnd(furthest: furthest, totalWords: totalWords)
    }

    public static func isReachedEnd(furthest: Int, totalWords: Int) -> Bool {
        totalWords > 0 && furthest >= totalWords - 1
    }
}

public final class Store: Sendable {
    let dbQueue: DatabaseQueue
    public let syncOplog: SyncOplog
    let telemetry: TelemetryHub

    public init(databaseURL: URL, device: String, telemetry: TelemetryHub) throws {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.journalMode = .wal
        let dbQueue = try DatabaseQueue(path: databaseURL.path, configuration: configuration)
        let migrator = makeMigrator()
        let migrateStart = CFAbsoluteTimeGetCurrent()
        try migrator.migrate(dbQueue)
        let migrateMs = (CFAbsoluteTimeGetCurrent() - migrateStart) * 1000
        telemetry.record(TelemetryName.storeWrite, fields: [
            "write": "store.migrate",
            "ms": String(format: "%.2f", migrateMs),
            "copyMs": String(format: "%.2f", migrateMs),
            "encodeMs": "0.00",
            "main": Thread.isMainThread ? "1" : "0",
        ])
        self.dbQueue = dbQueue
        self.telemetry = telemetry
        self.syncOplog = SyncOplog(dbQueue: dbQueue, device: device, telemetry: telemetry)
    }

    @discardableResult
    func timedWrite<T>(_ op: String, fields: [String: String] = [:], _ work: (Database) throws -> T) throws -> T {
        let copyStart = CFAbsoluteTimeGetCurrent()
        let value = try dbQueue.write(work)
        let copyMs = (CFAbsoluteTimeGetCurrent() - copyStart) * 1000
        let encodeStart = CFAbsoluteTimeGetCurrent()
        var logged = fields
        logged["write"] = op
        logged["ms"] = String(format: "%.2f", copyMs)
        logged["copyMs"] = String(format: "%.2f", copyMs)
        if logged["encodeMs"] == nil {
            logged["encodeMs"] = String(format: "%.2f", (CFAbsoluteTimeGetCurrent() - encodeStart) * 1000)
        }
        logged["main"] = Thread.isMainThread ? "1" : "0"
        telemetry.record(TelemetryName.storeWrite, fields: logged)
        return value
    }

    public func save(document: Document) throws {
        let planData = try JSONEncoder().encode(document.plan)
        guard let planJSON = String(data: planData, encoding: .utf8) else {
            throw StoreError.planEncodingFailed
        }
        let payload: String
        do {
            payload = try documentPayload(document, planJSON: planJSON)
        } catch {
            throw StoreError.payloadEncodingFailed
        }
        try timedWrite("save.document") { db in
            try db.execute(sql: """
                INSERT INTO document(id, url, original_url, title, added_at, plan_json, source_sha256)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    url = excluded.url,
                    original_url = COALESCE(excluded.original_url, document.original_url),
                    title = excluded.title,
                    added_at = excluded.added_at,
                    plan_json = excluded.plan_json,
                    source_sha256 = excluded.source_sha256
                """, arguments: [
                    document.id.uuidString,
                    document.url?.absoluteString,
                    document.originalURL?.absoluteString,
                    document.title,
                    document.addedAt.timeIntervalSinceReferenceDate,
                    planJSON,
                    document.plan.sourceSHA256,
                ])
            try SyncOplog.insert(in: db, device: syncOplog.device, op: "document.save", payload: payload)
            try LibraryIdentity.upsertDocument(db, document: document)
        }
    }

    public func document(id: UUID) throws -> Document? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT id, url, original_url, title, added_at, plan_json FROM document WHERE id = ?
                """, arguments: [id.uuidString]) else { return nil }
            return try Self.decodeDocument(row: row)
        }
    }

    public func allDocuments() throws -> [Document] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, url, original_url, title, added_at, plan_json FROM document ORDER BY added_at ASC
                """)
            return try rows.map(Self.decodeDocument(row:))
        }
    }

    public func deleteDocument(id: UUID) throws {
        let payload = encodedJSON(["id": id.uuidString]) ?? "{}"
        try timedWrite("document.delete") { db in
            let hash: String? = try Row.fetchOne(db, sql: """
                SELECT source_sha256 FROM document WHERE id = ?
                """, arguments: [id.uuidString]).flatMap { row -> String? in
                    let sha: String? = row["source_sha256"]
                    guard let sha, !sha.isEmpty else { return "doc:\(id.uuidString)" }
                    return sha
                }
            let orphanHashes: [String] = try Row.fetchAll(db, sql: """
                SELECT content_hash FROM raw_page WHERE document_id = ?
                """, arguments: [id.uuidString]).map { row in row["content_hash"] }
            try db.execute(sql: "DELETE FROM document WHERE id = ?", arguments: [id.uuidString])
            guard db.changesCount > 0 else {
                for orphan in orphanHashes {
                    try db.execute(sql: """
                        DELETE FROM raw_page WHERE content_hash = ?
                        AND NOT EXISTS (SELECT 1 FROM document WHERE source_sha256 = ?)
                        """, arguments: [orphan, orphan])
                }
                return
            }
            if let hash {
                try db.execute(sql: """
                    DELETE FROM raw_page WHERE content_hash = ?
                    AND NOT EXISTS (SELECT 1 FROM document WHERE source_sha256 = ?)
                    """, arguments: [hash, hash])
            }
            for orphan in orphanHashes {
                try db.execute(sql: """
                    DELETE FROM raw_page WHERE content_hash = ?
                    AND NOT EXISTS (SELECT 1 FROM document WHERE source_sha256 = ?)
                    """, arguments: [orphan, orphan])
            }
            try SyncOplog.insert(in: db, device: syncOplog.device, op: "document.delete", payload: payload)
        }
    }

    public func saveRawPage(_ page: RawPage, for document: Document) throws {
        let compressed = try zlibCompressed(Data(page.html.utf8))
        try timedWrite("raw_page.save", fields: [
            "contentHash": Self.resumeKey(for: document),
            "bytes": String(compressed.count),
        ]) { db in
            try db.execute(sql: """
                INSERT INTO raw_page(content_hash, document_id, html_zlib, status, final_url, fetched_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(content_hash) DO UPDATE SET
                    document_id = excluded.document_id,
                    html_zlib = excluded.html_zlib,
                    status = excluded.status,
                    final_url = excluded.final_url,
                    fetched_at = excluded.fetched_at
                """, arguments: [
                    Self.resumeKey(for: document),
                    document.id.uuidString,
                    compressed,
                    page.status,
                    page.finalURL.absoluteString,
                    page.fetchedAt.timeIntervalSinceReferenceDate,
                ])
            try LibraryIdentity.upsertDocument(db, document: document, fetchedAt: page.fetchedAt)
        }
    }

    public func rawPage(contentHash: String) throws -> RawPage? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT html_zlib, status, final_url, fetched_at FROM raw_page WHERE content_hash = ?
                """, arguments: [contentHash]) else { return nil }
            let compressed: Data = row["html_zlib"]
            guard let data = try? zlibDecompressed(compressed),
                  let html = String(data: data, encoding: .utf8),
                  let finalURL = URL(string: row["final_url"]) else {
                throw StoreError.rawPageCorrupted
            }
            let status: Int = row["status"]
            let fetchedAt: Double = row["fetched_at"]
            return RawPage(
                html: html, status: status, finalURL: finalURL,
                fetchedAt: Date(timeIntervalSinceReferenceDate: fetchedAt))
        }
    }

    public static func resumeKey(for document: Document) -> String {
        document.plan.sourceSHA256.isEmpty ? "doc:\(document.id.uuidString)" : document.plan.sourceSHA256
    }

    public static func entryKey(for document: Document) -> String {
        LibraryIdentity.entryKey(for: document)
    }

    public func recordPosition(of document: Document, wordIndex: Int, at date: Date = .now, source: String = "record") throws {
        let encodeStart = CFAbsoluteTimeGetCurrent()
        let index = SpokenWordNumbering(plan: document.plan)
        let total = index.totalWords
        let clamped = min(max(wordIndex, 0), max(total - 1, 0))
        let hash = Self.resumeKey(for: document)
        let anchor = AnchorResolver.anchor(wordIndex: clamped, index: index, plan: document.plan)
        let encodeMs = (CFAbsoluteTimeGetCurrent() - encodeStart) * 1000
        try timedWrite("record.position", fields: [
            "contentHash": hash,
            "source": source,
            "word": String(clamped),
            "encodeMs": String(format: "%.2f", encodeMs),
        ]) { db in
            try LibraryIdentity.recordPosition(
                db, document: document, contentHash: hash, totalWords: total,
                wordIndex: clamped, extractorVersion: document.plan.extractorVersion,
                anchor: anchor, at: date)
        }
    }

    public func resolve(row: ReadingPosition, newPlan: BlockPlan) -> (start: Int, rewrote: Bool) {
        let detailed = AnchorResolver.resolveDetailed(old: row, newPlan: newPlan)
        let total = detailed.total
        guard total > 0 else { return (0, false) }
        if !newPlan.sourceSHA256.isEmpty, newPlan.sourceSHA256 == row.contentHash,
           total == row.totalWords {
            let clampedWord = min(max(row.wordIndex, 0), total - 1)
            if newPlan.extractorVersion == row.extractorVersion || row.anchorHash.isEmpty {
                return (clampedWord, false)
            }
            if detailed.exactHits == 1 {
                if let span = detailed.hitSpan, span.contains(clampedWord) {
                    return (clampedWord, false)
                }
                return (detailed.start, false)
            }
        }
        return (detailed.start, detailed.rewrote)
    }

    public func position(documentID: UUID) throws -> ReadingPosition? {
        try dbQueue.read { db in
            try LibraryIdentity.position(db, documentID: documentID)
        }
    }

    public func siblingRows(url: String, excluding contentHash: String) throws -> [ReadingPosition] {
        try dbQueue.read { db in
            try LibraryIdentity.siblings(db, url: url, excluding: contentHash)
        }
    }

    public func clearOriginalURL(contentHash: String) throws {
        try timedWrite("position.original_url.clear", fields: ["contentHash": contentHash]) { db in
            try LibraryIdentity.updateOriginalURL(db, contentHash: contentHash)
        }
    }

    public func clearDocumentOriginalURL(documentID: UUID) throws {
        try timedWrite("document.original_url.clear", fields: ["documentID": documentID.uuidString]) { db in
            try db.execute(
                sql: "UPDATE document SET original_url = NULL WHERE id = ?",
                arguments: [documentID.uuidString])
        }
    }

    public func clearRescuedLink(contentHash: String, documentID: UUID) throws {
        try timedWrite("rescued_link.clear", fields: [
            "contentHash": contentHash, "documentID": documentID.uuidString,
        ]) { db in
            try LibraryIdentity.updateOriginalURL(db, contentHash: contentHash)
            try db.execute(
                sql: "UPDATE document SET original_url = NULL WHERE id = ?",
                arguments: [documentID.uuidString])
        }
    }

    public func supersedeOnRefetch(oldRow: ReadingPosition, newDocument: Document, startWord: Int, at date: Date = .now) throws {
        let newHash = Self.resumeKey(for: newDocument)
        guard newHash != oldRow.contentHash else { return }
        let index = SpokenWordNumbering(plan: newDocument.plan)
        let total = index.totalWords
        let clamped = min(max(startWord, 0), max(total - 1, 0))
        let anchor = AnchorResolver.anchor(wordIndex: clamped, index: index, plan: newDocument.plan)
        let deletePayload = encodedJSON(["id": oldRow.documentID.uuidString]) ?? "{}"
        let newKey = LibraryIdentity.entryKey(for: newDocument)
        let newKind = LibraryIdentity.kind(for: newDocument)
        let createdAt = newDocument.addedAt.timeIntervalSinceReferenceDate
        let originalURL = newDocument.originalURL?.absoluteString ?? oldRow.originalURL?.absoluteString
        try timedWrite("position.supersede") { db in
            try LibraryIdentity.deleteVersion(
                db, entryKey: oldRow.entryKey, contentHash: oldRow.contentHash,
                extractorVersion: oldRow.extractorVersion)
            let orphanHashes: [String] = try Row.fetchAll(db, sql: """
                SELECT content_hash FROM raw_page WHERE document_id = ?
                """, arguments: [oldRow.documentID.uuidString]).map { row in row["content_hash"] }
            if oldRow.documentID != newDocument.id {
                try db.execute(
                    sql: "DELETE FROM document WHERE id = ?",
                    arguments: [oldRow.documentID.uuidString])
                if db.changesCount > 0 {
                    try SyncOplog.insert(in: db, device: syncOplog.device, op: "document.delete", payload: deletePayload)
                }
            }
            try db.execute(sql: """
                DELETE FROM raw_page WHERE content_hash = ?
                AND NOT EXISTS (SELECT 1 FROM document WHERE source_sha256 = ?)
                -- Guard compares the position key to the document hash:
                -- for normal rows both are the source SHA-256. Empty-hash
                -- rows key by `doc:<uuid>`, which no source_sha256 ever
                -- equals, so the guard is vacuously true — correct, since
                -- a `doc:<uuid>` key is unique and has no sibling.
                """, arguments: [oldRow.contentHash, oldRow.contentHash])
            for orphan in orphanHashes {
                try db.execute(sql: """
                    DELETE FROM raw_page WHERE content_hash = ?
                    AND NOT EXISTS (SELECT 1 FROM document WHERE source_sha256 = ?)
                    """, arguments: [orphan, orphan])
            }
            try LibraryIdentity.seedVersion(
                db, entryKey: newKey, kind: newKind, title: newDocument.title,
                contentHash: newHash,
                extractorVersion: newDocument.plan.extractorVersion,
                documentID: newDocument.id.uuidString,
                totalWords: total, wordIndex: clamped, furthest: clamped,
                anchorHash: anchor.hash, anchorHead: anchor.head,
                saved: oldRow.saved, markedDone: oldRow.markedDone,
                originalURL: originalURL, createdAt: createdAt, at: date)
        }
    }

    public func latestUnfinishedPosition() throws -> ReadingPosition? {
        try dbQueue.read { db in
            try LibraryIdentity.latestUnfinished(db)
        }
    }

    public func recentPositions(limit: Int = 50) throws -> [ReadingPosition] {
        try dbQueue.read { db in
            try LibraryIdentity.recent(db, limit: limit)
        }
    }

    public func savedPositions() throws -> [ReadingPosition] {
        try dbQueue.read { db in
            try LibraryIdentity.saved(db)
        }
    }

    public func setSaved(entryKey: String, saved: Bool) throws {
        try timedWrite("position.saved") { db in
            try LibraryIdentity.updateSaved(db, entryKey: entryKey, saved: saved)
        }
    }

    public func setMarkedDone(entryKey: String, markedDone: Bool, at date: Date = .now) throws {
        try timedWrite("position.marked") { db in
            try LibraryIdentity.updateMarkedDone(
                db, entryKey: entryKey, markedDone: markedDone, at: date)
        }
    }

    public func releaseCopy(entryKey: String) throws {
        let documentIDs = try dbQueue.read { db in
            try LibraryIdentity.documentIDs(db, entryKey: entryKey)
        }
        for value in documentIDs {
            guard let id = UUID(uuidString: value) else { continue }
            try deleteDocument(id: id)
        }
    }

    public func forget(entryKey: String) throws {
        let documentIDs = try dbQueue.read { db in
            try LibraryIdentity.documentIDs(db, entryKey: entryKey)
        }
        for value in documentIDs {
            guard let id = UUID(uuidString: value) else { continue }
            try deleteDocument(id: id)
        }
        try timedWrite("position.forget") { db in
            try LibraryIdentity.tombstoneEntry(db, entryKey: entryKey, at: .now)
        }
    }

    public func save(phrase: Phrase) throws {
        guard let payload = encodedJSON(phrase) else {
            throw StoreError.payloadEncodingFailed
        }
        try timedWrite("phrase.save") { db in
            try db.execute(sql: """
                INSERT INTO phrase(id, word, gloss, source, created_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    word = excluded.word,
                    gloss = excluded.gloss,
                    source = excluded.source,
                    created_at = excluded.created_at
                """, arguments: [
                    phrase.id.uuidString,
                    phrase.word,
                    phrase.gloss,
                    phrase.source,
                    phrase.createdAt.timeIntervalSinceReferenceDate,
                ])
            try SyncOplog.insert(in: db, device: syncOplog.device, op: "phrase.save", payload: payload)
        }
    }

    public func phrases() throws -> [Phrase] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, word, gloss, source, created_at FROM phrase ORDER BY created_at ASC
                """)
            return try rows.map(Self.decodePhrase(row:))
        }
    }

    @discardableResult
    public func recordOccurrence(
        phraseID: UUID,
        documentID: UUID,
        blockID: Int,
        charOffset: Int,
        at date: Date = .now
    ) throws -> Int64 {
        let payload = encodedJSON([
            "phrase_id": phraseID.uuidString,
            "document_id": documentID.uuidString,
            "block_id": String(blockID),
            "char_offset": String(charOffset),
        ]) ?? "{}"
        return try timedWrite("occurrence.record") { db in
            try db.execute(sql: """
                INSERT INTO phrase_occurrence(phrase_id, document_id, block_id, char_offset, created_at)
                VALUES (?, ?, ?, ?, ?)
                """, arguments: [
                    phraseID.uuidString,
                    documentID.uuidString,
                    blockID,
                    charOffset,
                    date.timeIntervalSinceReferenceDate,
                ])
            let rowID = db.lastInsertedRowID
            try SyncOplog.insert(in: db, device: syncOplog.device, op: "occurrence.record", payload: payload)
            return rowID
        }
    }

    public func occurrences(forPhrase id: UUID) throws -> [PhraseOccurrence] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, phrase_id, document_id, block_id, char_offset, created_at
                FROM phrase_occurrence WHERE phrase_id = ? ORDER BY id ASC
                """, arguments: [id.uuidString])
            return try rows.map(Self.decodeOccurrence(row:))
        }
    }

    static func decodeDocument(row: Row) throws -> Document {
        let idString: String = row["id"]
        let urlString: String? = row["url"]
        let originalURLString: String? = row["original_url"]
        let title: String = row["title"]
        let addedAt: Double = row["added_at"]
        let planJSON: String = row["plan_json"]
        guard let data = planJSON.data(using: .utf8),
              let plan = try? JSONDecoder().decode(BlockPlan.self, from: data)
        else {
            throw StoreError.planDecodingFailed
        }
        guard let id = UUID(uuidString: idString) else {
            throw StoreError.planDecodingFailed
        }
        let url: URL? = urlString.flatMap(URL.init(string:))
        let originalURL: URL? = originalURLString.flatMap(URL.init(string:))
        return Document(id: id, url: url, originalURL: originalURL, title: title, plan: plan, addedAt: Date(timeIntervalSinceReferenceDate: addedAt))
    }

    static func decodePhrase(row: Row) throws -> Phrase {
        let idString: String = row["id"]
        let word: String = row["word"]
        let gloss: String = row["gloss"]
        let source: String = row["source"]
        let createdAt: Double = row["created_at"]
        guard let id = UUID(uuidString: idString) else {
            throw StoreError.planDecodingFailed
        }
        return Phrase(id: id, word: word, gloss: gloss, source: source, createdAt: Date(timeIntervalSinceReferenceDate: createdAt))
    }

    static func decodeOccurrence(row: Row) throws -> PhraseOccurrence {
        let id: Int64 = row["id"]
        let phraseString: String = row["phrase_id"]
        let documentString: String = row["document_id"]
        let blockID: Int = row["block_id"]
        let charOffset: Int = row["char_offset"]
        let createdAt: Double = row["created_at"]
        guard let phraseID = UUID(uuidString: phraseString),
              let documentID = UUID(uuidString: documentString)
        else {
            throw StoreError.planDecodingFailed
        }
        return PhraseOccurrence(
            id: id, phraseID: phraseID, documentID: documentID,
            blockID: blockID, charOffset: charOffset,
            createdAt: Date(timeIntervalSinceReferenceDate: createdAt))
    }
}

private func documentPayload(_ document: Document, planJSON: String) throws -> String {
    let encoder = JSONEncoder()
    func field<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }
    var parts = [#""id":\#(try field(document.id))"#]
    if let url = document.url {
        parts.append(#""url":\#(try field(url))"#)
    }
    if let originalURL = document.originalURL {
        parts.append(#""originalURL":\#(try field(originalURL))"#)
    }
    parts.append(#""title":\#(try field(document.title))"#)
    parts.append(#""plan":\#(planJSON)"#)
    parts.append(#""addedAt":\#(try field(document.addedAt))"#)
    return "{" + parts.joined(separator: ",") + "}"
}

private func encodedJSON<T: Encodable>(_ value: T) -> String? {
    guard let data = try? JSONEncoder().encode(value) else { return nil }
    return String(data: data, encoding: .utf8)
}
