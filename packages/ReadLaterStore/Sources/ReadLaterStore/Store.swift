import Foundation
import GRDB
import ReadLaterCore

/// Failures the store itself can report. SQLite errors surface as `DatabaseError`.
public enum StoreError: Error, Sendable, Equatable {
    case planEncodingFailed
    case planDecodingFailed
    /// The raw page bytes are corrupt (bad zlib, non-UTF-8, bad URL) — not a
    /// corrupt plan. Distinct so the future re-plan slice can route
    /// "refetch the page" separately from "re-plan the bytes".
    case rawPageCorrupted
    case payloadEncodingFailed
}

/// One saved sighting of a phrase inside a document block.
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

/// The fetched page one article was planned from: the HTML string the plan's
/// `sourceSHA256` covers, the HTTP status the extractor reads, and the URL
/// that answered. Headers and cookies are not kept.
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

/// Where the reader stopped in one started article.
///
/// One entry (canonical URL for a link, `paste:<content_hash>` for pasted
/// text) owns the identity; `contentHash` names the version inside it. The
/// library lists entries, so a re-pasted link resumes at the same word while
/// identical pasted text stays a separate entry. Local-only: place writes
/// append no sync oplog row, so a throttled write during reading never enters
/// sync.
public struct ReadingPosition: Sendable, Hashable, Equatable {
    /// The entry this place belongs to: canonical URL for a link, or
    /// `paste:<content_hash>` for pasted text. The library list shows one row
    /// per entry; `contentHash` names the version under it.
    public var entryKey: String
    public var contentHash: String
    public var documentID: UUID
    public var title: String
    public var wordIndex: Int
    /// Mechanical end flag, derived from the clamped word — never read for
    /// UI. The checkmark and the launch offer read derived `reachedEnd` (or
    /// human `markedDone`); reaching for this field reintroduces the §6 bug
    /// where scrub-back-from-end disagrees with the offer list.
    public private(set) var finished: Bool
    /// Chosen by the reader, not a side effect of reading. It is a library
    /// flag only; releasing a copy keeps the row whether or not it is set.
    public var saved: Bool
    /// The article URL, kept so the list can fetch the page again after a
    /// release, when the stored plan is gone.
    public var url: URL?
    /// The link as pasted, preferred for refetch. Nil for pasted text, the
    /// demo, and rows written before v7.
    public var originalURL: URL?
    /// Spoken length, so a row can say "word X of Y" with no store read.
    public var totalWords: Int
    /// Furthest word reached in this version. Monotonic: re-opening earlier
    /// never regresses it. Version-level signal (research
    /// `spec/library-identity.md` §5).
    public var furthest: Int
    /// Human done signal, set by Mark finished in the reading menu and
    /// cleared by its undo. Learnings read this, never the mechanical flag.
    /// Entry-level: a changed article keeps the mark.
    public var markedDone: Bool
    /// Parser build that produced the plan. Same hash plus a new parser is a
    /// new version (research `spec/library-identity.md` §3).
    public var extractorVersion: Int
    /// Sentence under the reader: sha256-16 of its normalized text. Empty
    /// when no anchor was recorded (research `spec/library-identity.md` §4).
    public var anchorHash: String
    /// First five normalized words of the anchor sentence. Fuzzy key when the
    /// exact hash misses. Empty when no anchor was recorded.
    public var anchorHead: String
    public var updatedAt: Date

    public init(
        entryKey: String, contentHash: String, documentID: UUID, title: String,
        wordIndex: Int, saved: Bool = false,
        url: URL? = nil, originalURL: URL? = nil, totalWords: Int = 0, furthest: Int? = nil,
        markedDone: Bool = false, extractorVersion: Int = 0,
        anchorHash: String = "", anchorHead: String = "", updatedAt: Date
    ) {
        // All three clamp together: the word bounds, furthest follows the
        // clamped word, and the mechanical flag derives from the clamped
        // word — so decode heals the whole row and every consumer can trust
        // the in-memory range. The only caller is `decodePosition` (plus
        // tests); writers compute the same values into SQL directly. The
        // total heals first: a negative renders "word 0 of -1" otherwise.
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
        // No stored row clamps here: bound the furthest either way, so a
        // directly built row cannot overshoot the end.
        self.furthest = min(max(furthest ?? clampedWord, 0), max(healedTotal - 1, 0))
        self.markedDone = markedDone
        self.extractorVersion = extractorVersion
        self.anchorHash = anchorHash
        self.anchorHead = anchorHead
        self.updatedAt = updatedAt
    }

    /// Derived completion: furthest reached the last spoken word. Never
    /// stored (research `spec/library-identity.md` §6); redefinable later
    /// without a schema change. Navigation-only; learnings read `markedDone`.
    public var reachedEnd: Bool {
        Self.isReachedEnd(furthest: furthest, totalWords: totalWords)
    }

    public static func isReachedEnd(furthest: Int, totalWords: Int) -> Bool {
        totalWords > 0 && furthest >= totalWords - 1
    }
}

/// Local-first SQLite store (GRDB, WAL, foreign keys on).
///
/// Every sync write appends exactly one row to the sync oplog in the same
/// transaction. Position writes stay local. The `device` identifier is
/// injected by the caller, never read from the machine.
///
/// Dates are stored as `timeIntervalSinceReferenceDate` REALs. `Date` keeps
/// that same value internally, so a save/read round-trips bit-exact. Unix
/// epoch storage would add and subtract 978307200 and drop the last bit.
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
        // Migrations run once at open on the caller thread (main at launch):
        // time the whole pass like any other write so a heavy backfill (the
        // source-hash re-read and URL canonicalization) shows in telemetry,
        // not silence.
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

    /// Single path for every write. Times the block and logs the write kind,
    /// duration and thread (M8: no main-thread writes). No write may call
    /// `dbQueue.write` direct.
    ///
    /// Encode/copy split: `copyMs` is the `dbQueue.write` itself (row bytes
    /// copied into the pager/WAL and committed) — the whole of the old `ms`,
    /// which keeps that meaning for backward compat. `encodeMs` is the
    /// caller-side pre-write preparation, passed in via `fields` (for
    /// `record.position`: the plan-to-words encode below); callers that
    /// report none get the row-prep (fields build/format) cost, which is
    /// ~microseconds. The telemetry dispatch itself (ISO format, JSON
    /// encode, buffer copy; disk flush stays async) is excluded from both.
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

    // MARK: - Documents

    public func save(document: Document) throws {
        // One plan encode serves both sinks: `plan_json` stores these bytes
        // and the sync payload splices the same bytes under `plan`. Encoding
        // the `Document` would walk every block and sentence a second time,
        // and the open path pays that on the writer thread for every
        // article.
        let planData = try JSONEncoder().encode(document.plan)
        guard let planJSON = String(data: planData, encoding: .utf8) else {
            throw StoreError.planEncodingFailed
        }
        // The changelog carries the full document JSON, including
        // `originalURL` when set. The pasted link (possibly with tracking
        // or session params) is provenance, kept for refetch and display
        // (spec §2, silent on sync). Whether sync strips it is a sync-slice
        // call; the local store keeps it either way.
        let payload: String
        do {
            payload = try documentPayload(document, planJSON: planJSON)
        } catch {
            throw StoreError.payloadEncodingFailed
        }
        // Op name is legacy `verb.noun` while every other write is
        // `noun.verb`; kept because the M8 net pins the write-kind set. New
        // writes use the `document.*` form.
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
            // Raw pages filed under this document id, read before the
            // delete: if the row is already gone (double release) the hash
            // above is unknown, but orphans still sweep below.
            let orphanHashes: [String] = try Row.fetchAll(db, sql: """
                SELECT content_hash FROM raw_page WHERE document_id = ?
                """, arguments: [id.uuidString]).map { row in row["content_hash"] }
            try db.execute(sql: "DELETE FROM document WHERE id = ?", arguments: [id.uuidString])
            // No row went (double release, forget-after-release): nothing to
            // sync — peers replaying a delete for a row they never saw would
            // just grow the log. Still sweep orphan raw pages filed under
            // this id whose bytes no remaining document reads.
            guard db.changesCount > 0 else {
                for orphan in orphanHashes {
                    try db.execute(sql: """
                        DELETE FROM raw_page WHERE content_hash = ?
                        AND NOT EXISTS (SELECT 1 FROM document WHERE source_sha256 = ?)
                        """, arguments: [orphan, orphan])
                }
                return
            }
            // One article can have several document rows under one hash
            // (re-fetch mints a new id). The raw page belongs to the hash, so
            // it goes only when no remaining document reads the same bytes.
            // Both lookups ride the `source_sha256` index: no plan parsing.
            // The id-scoped loop runs too: a raw page saved with a mutated
            // plan under this id keys a different hash than the stored row,
            // and only the id filing finds it. Each delete is a no-op for
            // hashes the other already removed. Serial `timedWrite`:
            // pre-multi-user, no interleave to race.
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

    /// Keeps the page one article was planned from. Local only: no changelog
    /// row. Upserts on the resume key, like the position row.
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
            // The page belongs to a version. Ensure the identity rows exist
            // even when no position tick ran yet (the raw page is saved
            // before the first tick in the reader). The page's own fetch
            // time is the version's `fetched_at`.
            try LibraryIdentity.upsertDocument(db, document: document, fetchedAt: page.fetchedAt)
        }
    }

    public func rawPage(contentHash: String) throws -> RawPage? {
        // Single-user local store: keyed by hash alone, not scoped to a
        // document id. The orphan sweep relies on the same correspondence
        // (one hash, one set of bytes); pre-multi-user this holds.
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

    // MARK: - Reading position

    /// The resume key for a document. The plan hash survives a re-paste that
    /// mints a new document id; the id fallback covers hand-made plans with
    /// an empty hash (tests, fixtures).
    public static func resumeKey(for document: Document) -> String {
        document.plan.sourceSHA256.isEmpty ? "doc:\(document.id.uuidString)" : document.plan.sourceSHA256
    }

    /// The entry key this document belongs to: the canonical URL for a link,
    /// or `paste:<content_hash>` for pasted text. Open paths seed the session
    /// from this key, so the menu label and the library checkmark read the
    /// same entry even when a new version carries a new document id.
    public static func entryKey(for document: Document) -> String {
        LibraryIdentity.entryKey(for: document)
    }

    // MARK: - Phrases

    // MARK: - Reading position

    /// Records where reading stands. Upserts the version under its entry, so
    /// one article keeps one place no matter how often it is re-pasted.
    ///
    /// Changed bytes hash differently and add a version under the same entry:
    /// the refetch path retires the old version via `supersedeOnRefetch`, so
    /// the library still shows one row per article. Link and paste never
    /// dedup: identical text still makes two entries with their own places
    /// (research `spec/library-identity.md` §3).
    ///
    /// Finish rule: the wash reached the last spoken word. Speech `.finished`
    /// lands on that same word, so the pause path and the finish path agree
    /// with no manual mark.
    ///
    /// DEPRECATED toward `reachedEnd`: `finished` stays mechanical
    /// (`clamped >= total - 1`) for compat. New reads use the derived
    /// `reachedEnd` (from monotonic `furthest`); learnings use `markedDone`.
    public func recordPosition(of document: Document, wordIndex: Int, at date: Date = .now, source: String = "record") throws {
        // Encode half of the tick cost: turning the plan into positioned
        // words (index build + clamp + resume key + anchor) before the
        // write. Timed here because it runs on the writer thread per
        // throttled tick but outside `timedWrite`, so the old single `ms`
        // never covered it. Per-tick rather than pause-only: a pause-only
        // anchor loses the place on an OS kill. Cost unmeasured; if the
        // timing harness flags `record.position`, measure before moving it.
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

    /// Where to start a plan that replaced the row's version, plus whether
    /// the rewrite gate tripped. Same hash and agreeing totals keep the
    /// stored word (clamped) and never rewrite: identical bytes read through
    /// identical splits, so a "starting at the top" note would contradict
    /// the resume. Anything else — new bytes, re-split text, truncated or
    /// corrupt counts — migrates through the anchor (exact single hit,
    /// nearest copy, rewrite gate, unique head, proportion, top). Pure: no
    /// database access. One function so the start and the flag cannot
    /// disagree.
    /// Same-total re-split asymmetry is intentional: an anchorless legacy
    /// row keeps the exact word (nothing to disprove the stream with),
    /// while an anchored row with a dead anchor re-anchors through the
    /// fuzzy head — same bytes, different outcomes by anchor presence.
    /// Empty-hash plans (hand-made, tests) skip the fast path by design:
    /// their key is the document id (`resumeKey`), never the empty hash, so
    /// equality here would be meaningless; identical empty-hash bytes still
    /// meet at the exact anchor with no rewrite.
    /// `extractorVersion` is consulted only to pick the cheap path, never
    /// the outcome: agreeing totals with a matching version keep the word
    /// directly, as do anchorless legacy rows (pre-v7: nothing to prove the
    /// stream with, so same bytes plus agreeing totals keep the exact word
    /// instead of a float proportion that can truncate one low). A bumped
    /// parser with agreeing totals must still prove the word stream survived
    /// — a re-split keeps the same total — so it keeps the word only on a
    /// single exact anchor hit; otherwise it re-anchors below. The column
    /// stays as provenance for the re-plan slice (research
    /// `spec/library-identity.md` §3).
    public func resolve(row: ReadingPosition, newPlan: BlockPlan) -> (start: Int, rewrote: Bool) {
        // One field build serves the gate and the fallback: `detailed`
        // carries the exact-hit count and the new total, so neither the
        // gate nor the caller pays for a second plan walk. (The field
        // itself walks blocks twice — index plus sentences — a pre-existing
        // shape covered by the DEBUG count assert, not something this gate
        // can fix without restructuring the index.)
        let detailed = AnchorResolver.resolveDetailed(old: row, newPlan: newPlan)
        let total = detailed.total
        guard total > 0 else { return (0, false) }
        // Same bytes, same splits: keep the precise word — the anchor path
        // would only return the sentence start, losing intra-sentence
        // precision on every parser bump. Same hash with different totals
        // (re-split, truncated, corrupt) falls through to re-anchor, even
        // when the extractor version matches: a blind clamp would point at
        // unrelated text. Same totals with a bumped parser need a single
        // exact anchor hit first: identical bytes usually mean an identical
        // word stream, but a new skip rule can re-split sentences at the
        // same total, and then the absolute index points at the wrong word.
        // Either arm skips the count (already built above, just unread):
        // both field lists derive from the same `flatten`, so a divergent
        // build is impossible in practice. Anchorless legacy rows (pre-v7,
        // version 0) keep the word for the same reason: there is no anchor
        // to prove a re-split with, and the
        // proportion fallback would only truncate (pinned: 29 survives where
        // proportion gives 28).
        // The exact-hit arm keeps the word only inside the hit span: a
        // stationary sentence keeps intra-sentence precision, but a moved
        // sentence (compensating re-split, same total) follows the hit to
        // its new start instead of resuming mid-wrong-sentence. Same-version
        // splits are deterministic, so the span always contains the word.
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

    /// Fallback for plans with an empty hash, where the key is the document id.
    /// Test and debug helper: the library lists entries, so production reads
    /// `recentPositions`. A document id names one version, which is what a
    /// test holding a stored document wants.
    public func position(documentID: UUID) throws -> ReadingPosition? {
        try dbQueue.read { db in
            try LibraryIdentity.position(db, documentID: documentID)
        }
    }

    /// Other versions under the same entry whose bytes are gone: leftovers
    /// from a retire that threw halfway, or a release the user re-added
    /// fresh. The newest open absorbs them, carrying the entry's flags; the
    /// caller skips versions whose document still exists, so live versions
    /// are never touched. A released version has no document URL, so its
    /// entry key is the identity. A live version with no URL of its own
    /// shares only provenance and is dropped: a re-pointed short link must
    /// never merge two articles.
    public func siblingRows(url: String, excluding contentHash: String) throws -> [ReadingPosition] {
        try dbQueue.read { db in
            try LibraryIdentity.siblings(db, url: url, excluding: contentHash)
        }
    }

    /// Drops a stale pasted link after the canonical fallback rescued it.
    /// A dead short link would otherwise force every later open to fetch
    /// twice. The canonical URL stays: refetch falls back to it directly.
    public func clearOriginalURL(contentHash: String) throws {
        try timedWrite("position.original_url.clear", fields: ["contentHash": contentHash]) { db in
            try LibraryIdentity.updateOriginalURL(db, contentHash: contentHash)
        }
    }

    /// Drops a rescued dead link from the document row. The position clear
    /// alone leaves `document(id:).originalURL` returning the dead short
    /// link on every later read (round-11 finding): a no-tick open never
    /// touches the position row. Called alongside the position clear.
    public func clearDocumentOriginalURL(documentID: UUID) throws {
        try timedWrite("document.original_url.clear", fields: ["documentID": documentID.uuidString]) { db in
            try db.execute(
                sql: "UPDATE document SET original_url = NULL WHERE id = ?",
                arguments: [documentID.uuidString])
        }
    }

    /// Clears the rescued dead link from both rows in one transaction, so a
    /// crash between two separate clears cannot split them (round-15
    /// finding). The recorder's production path; the single-row methods
    /// above stay as test primitives. Unlike `save`/`delete`, which sync,
    /// this clear writes no changelog row: peers keep the dead link until
    /// they fetch and rescue independently — each device meets the dead
    /// link on its own fetch, and the retry is one cheap fetch, not shared
    /// state.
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

    /// Retires the old row after a changed-content refetch. A refetch mints
    /// a new document id and changed bytes hash differently, so without this
    /// the library keeps two rows for one article (round-15 finding). Runs
    /// after `openAtPlace`: the start word is already resolved from the old
    /// row. One transaction: drops the old position row and the superseded
    /// document row (when it still exists under a different id, with the
    /// same sibling-guarded raw-page cleanup as `deleteDocument`), and seeds
    /// the new row at the resolved start, carrying `saved`/`markedDone`
    /// forward — a first tick would reset them. `furthest` restarts from the
    /// resolved start: the old furthest measured old bytes and could falsely
    /// mark the new bytes reached. New-session ticks upsert onto the seed.
    /// The old link carries like a tick (`COALESCE`): a nil refetch keeps
    /// the pasted link, and the caller clears the seeded row when the link
    /// was the dead one being rescued. Empty-hash plans key by document id,
    /// so different ids always differ and any empty-hash refetch retires the
    /// row — production plans always hash, so this only fires in tests.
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
            // Id-filed pages read before any delete: a raw page saved with a
            // mutated plan under the old id keys a different hash than the
            // stored row, and only the id filing finds it — the same orphan
            // case `deleteDocument` sweeps. Read outside the id guard so a
            // same-id retire (re-save under one id, then supersede) still
            // sweeps the old-hash page; the sibling guard below makes each
            // delete a no-op for live hashes. Callers save the new document
            // (open saves synchronously) before superseding, so the guard
            // sees the live hash. Serial `timedWrite`, like the
            // delete path: pre-multi-user, no interleave to race.
            let orphanHashes: [String] = try Row.fetchAll(db, sql: """
                SELECT content_hash FROM raw_page WHERE document_id = ?
                """, arguments: [oldRow.documentID.uuidString]).map { row in row["content_hash"] }
            if oldRow.documentID != newDocument.id {
                try db.execute(
                    sql: "DELETE FROM document WHERE id = ?",
                    arguments: [oldRow.documentID.uuidString])
                // Sync replays the log, never the store: a deleted document
                // needs its `document.delete` row like any other delete, or
                // peers keep the superseded row forever. Only when a row
                // actually went: the refetch path usually finds it already
                // gone (that is why it refetched).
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
            // Id-scoped sweep for the mutated-plan case above: each
            // delete is a no-op for hashes the other already removed.
            for orphan in orphanHashes {
                try db.execute(sql: """
                    DELETE FROM raw_page WHERE content_hash = ?
                    AND NOT EXISTS (SELECT 1 FROM document WHERE source_sha256 = ?)
                    """, arguments: [orphan, orphan])
            }
            // The new version carries the human flags forward. A first tick
            // would reset them, so the seed writes them on the entry now.
            // `furthest` restarts from the resolved start: the old furthest
            // measured old bytes and could falsely mark the new bytes reached.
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

    /// The newest reachable article, for the launch affordance. Finished
    /// articles are skipped: there is nothing to resume. Driven by derived
    /// `reachedEnd` (furthest), not the mechanical `finished` flag, so an
    /// article read to the end but re-opened at word 0 is not offered again.
    /// The predicate mirrors `isReachedEnd` exactly, including the
    /// `total_words = 0` edge: an empty plan is never "reached" — and with
    /// no words there is nothing to resume, so it is not offered either.
    /// Consistent writes keep `finished` and `furthest` in agreement, so
    /// the stored flag adds no signal — and a corrupt flag must not hide
    /// an unreached row the derived value would offer.
    public func latestUnfinishedPosition() throws -> ReadingPosition? {
        try dbQueue.read { db in
            try LibraryIdentity.latestUnfinished(db)
        }
    }

    /// The browse list: one row per entry, newest first. A visit row is a
    /// side effect of reading, so the list needs no consent and no save.
    public func recentPositions(limit: Int = 50) throws -> [ReadingPosition] {
        try dbQueue.read { db in
            try LibraryIdentity.recent(db, limit: limit)
        }
    }

    /// The saved queue: entries the reader chose. The flag is a library
    /// choice; it does not control whether an entry survives a release.
    public func savedPositions() throws -> [ReadingPosition] {
        try dbQueue.read { db in
            try LibraryIdentity.saved(db)
        }
    }

    /// Sets or clears the saved flag on the entry. The flag is local-only,
    /// like the rest of the place, so no sync oplog entry is appended.
    public func setSaved(entryKey: String, saved: Bool) throws {
        try timedWrite("position.saved") { db in
            try LibraryIdentity.updateSaved(db, entryKey: entryKey, saved: saved)
        }
    }

    /// Sets or clears the human finished flag on the entry and writes its
    /// timestamp. A mark stores `at`; an undo clears the flag and the
    /// timestamp together. Local-only, like the rest of the place: learnings
    /// read the mark from the export, not from a sync row
    /// (research `spec/library-identity.md` §5).
    public func setMarkedDone(entryKey: String, markedDone: Bool, at date: Date = .now) throws {
        try timedWrite("position.marked") { db in
            try LibraryIdentity.updateMarkedDone(
                db, entryKey: entryKey, markedDone: markedDone, at: date)
        }
    }

    /// Releases the derived bytes for one entry and keeps its place. Every
    /// version's document under the entry goes, so a later open refetches
    /// from the kept URL; the entries and places stay. The document deletes
    /// sync (`document.delete`); the kept place stays local-only. (Research
    /// `spec/library-identity.md` §8: save/release/forget.)
    public func releaseCopy(entryKey: String) throws {
        let documentIDs = try dbQueue.read { db in
            try LibraryIdentity.documentIDs(db, entryKey: entryKey)
        }
        for value in documentIDs {
            guard let id = UUID(uuidString: value) else { continue }
            try deleteDocument(id: id)
        }
    }

    /// Forgets one entry completely: every copy and the place. The entry
    /// takes one tombstone that covers every version under it. Safe on a
    /// missing row.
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

    // MARK: - Occurrences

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

    // MARK: - Decoding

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

/// The `document.save` sync payload: the JSON a synthesized `Document`
/// encode produces (`id`, `url`, `originalURL`, `title`, `plan`,
/// `addedAt`), with an already-encoded plan spliced in. Every leaf still
/// comes from `JSONEncoder`, so escaping and the Date/URL spelling match.
/// A nil optional is omitted, as the synthesized encoding does: a
/// pasted-text row has no `url` key, and a peer never reads `"url":null`
/// as "clear". Key order follows the declaration; JSON object order
/// carries no meaning.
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
