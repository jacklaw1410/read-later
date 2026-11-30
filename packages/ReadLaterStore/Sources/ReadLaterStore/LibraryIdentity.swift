import Foundation
import GRDB
import ReadLaterCore

/// Dual-write bridge between the flat `reading_position` row and the
/// Entry/Version tables (research `spec/library-identity.md` §6).
///
/// The flat row stays authoritative in this slice: every write here follows a
/// successful flat write and mirrors it. Reads still use the flat row, so a
/// reader sees no change until the switch lands.
enum LibraryIdentity {
    /// Keeps paste keys out of the URL namespace. Byte-identical text can
    /// never share an entry with a link (research `spec/library-identity.md`
    /// §3).
    static let pastePrefix = "paste:"

    /// The entry key for a document. A link keys by its canonical URL, a
    /// paste by `paste:<content_hash>`. The pasted link is the fallback when
    /// the canonical URL is absent, because it still names the article.
    static func entryKey(for document: Document) -> String {
        if let url = document.url ?? document.originalURL, !url.absoluteString.isEmpty {
            return CanonicalURL.canonicalize(url.absoluteString)
        }
        return pastePrefix + Store.resumeKey(for: document)
    }

    /// The entry key from stored row text. Empty URLs count as no identity.
    static func entryKey(urlString: String?, originalURLString: String?, contentHash: String) -> String {
        if let raw = nonEmpty(urlString) ?? nonEmpty(originalURLString) {
            return CanonicalURL.canonicalize(raw)
        }
        return pastePrefix + contentHash
    }

    static func kind(for document: Document) -> String {
        document.url == nil && document.originalURL == nil ? "paste" : "link"
    }

    static func kind(urlString: String?, originalURLString: String?) -> String {
        nonEmpty(urlString) == nil && nonEmpty(originalURLString) == nil ? "paste" : "link"
    }

    /// Mirrors a saved document: ensures the entry and version exist without
    /// touching progress. A re-save of the same version keeps the stored
    /// word; changed bytes or a new parser build add a version at word zero.
    /// `fetchedAt` overrides the document's added time when the caller holds
    /// the page's own fetch time.
    static func upsertDocument(_ db: Database, document: Document, fetchedAt: Date? = nil) throws {
        let key = entryKey(for: document)
        let addedAt = document.addedAt.timeIntervalSinceReferenceDate
        let fetched = (fetchedAt ?? document.addedAt).timeIntervalSinceReferenceDate
        let total = SpokenWordNumbering(plan: document.plan).totalWords
        try upsertEntry(
            db, entryKey: key, kind: kind(for: document), title: document.title,
            saved: false, markedDone: false, createdAt: addedAt, updatedAt: addedAt)
        try ensureVersion(
            db, entryKey: key, contentHash: Store.resumeKey(for: document),
            extractorVersion: document.plan.extractorVersion,
            documentID: document.id.uuidString, totalWords: total,
            fetchedAt: fetched, updatedAt: fetched)
    }

    /// Mirrors the flat position row after a write. Reading the row back is
    /// deliberate: the upsert's `COALESCE` link merge and the monotonic
    /// `furthest` merge happen in SQL, so only the stored row is the source
    /// of truth for the tables.
    static func upsertFromPosition(_ db: Database, contentHash: String) throws {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT content_hash, document_id, title, word_index, saved, url, original_url,
                   total_words, extractor_version, furthest, marked_done,
                   anchor_hash, anchor_head, updated_at
            FROM reading_position WHERE content_hash = ?
            """, arguments: [contentHash]) else { return }
        let hash: String = row["content_hash"]
        let documentID: String = row["document_id"]
        let title: String = row["title"]
        let wordIndex: Int = row["word_index"]
        let saved: Bool = row["saved"]
        let urlString: String? = row["url"]
        let originalURLString: String? = row["original_url"]
        let totalWords: Int = row["total_words"]
        let extractorVersion: Int = row["extractor_version"]
        let furthest: Int = row["furthest"]
        let markedDone: Bool = row["marked_done"]
        let anchorHash: String = row["anchor_hash"]
        let anchorHead: String = row["anchor_head"]
        let updatedAt: Double = row["updated_at"]
        let addedAt: Double? = try Double.fetchOne(
            db, sql: "SELECT added_at FROM document WHERE id = ?", arguments: [documentID])
        let createdAt = addedAt ?? updatedAt
        let key = entryKey(urlString: urlString, originalURLString: originalURLString, contentHash: hash)
        try upsertEntry(
            db, entryKey: key,
            kind: kind(urlString: urlString, originalURLString: originalURLString),
            title: title, saved: saved, markedDone: markedDone,
            createdAt: createdAt, updatedAt: updatedAt)
        try upsertVersion(
            db, entryKey: key, contentHash: hash, extractorVersion: extractorVersion,
            documentID: documentID, totalWords: totalWords, wordIndex: wordIndex,
            furthest: furthest, anchorHash: anchorHash, anchorHead: anchorHead,
            fetchedAt: addedAt ?? updatedAt, updatedAt: updatedAt)
    }

    /// Mirrors the human saved flag exactly: this is the one entry-level
    /// signal with a setter, so a clear must reach the entry too.
    static func updateSaved(_ db: Database, contentHash: String, saved: Bool, at date: Date) throws {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT url, original_url FROM reading_position WHERE content_hash = ?
            """, arguments: [contentHash]) else { return }
        let urlString: String? = row["url"]
        let originalURLString: String? = row["original_url"]
        let key = entryKey(urlString: urlString, originalURLString: originalURLString, contentHash: contentHash)
        try db.execute(sql: """
            UPDATE library_entry SET saved = ?, updated_at = max(updated_at, ?) WHERE entry_key = ?
            """, arguments: [saved, date.timeIntervalSinceReferenceDate, key])
    }

    // MARK: - Row writers

    /// Inserts or merges one entry. `saved` and `markedDone` merge with max:
    /// a sibling version's tick must never clear a human signal. `title`
    /// follows the newest version.
    static func upsertEntry(
        _ db: Database, entryKey: String, kind: String, title: String,
        saved: Bool, markedDone: Bool, createdAt: Double, updatedAt: Double
    ) throws {
        try db.execute(sql: """
            INSERT INTO library_entry(
                entry_key, kind, title, saved, marked_done, marked_at, created_at, updated_at, deleted_at)
            VALUES (?, ?, ?, ?, ?, NULL, ?, ?, NULL)
            ON CONFLICT(entry_key) DO UPDATE SET
                kind = excluded.kind,
                title = CASE WHEN excluded.updated_at >= library_entry.updated_at
                    THEN excluded.title ELSE library_entry.title END,
                saved = max(library_entry.saved, excluded.saved),
                marked_done = max(library_entry.marked_done, excluded.marked_done),
                created_at = min(library_entry.created_at, excluded.created_at),
                updated_at = max(library_entry.updated_at, excluded.updated_at),
                deleted_at = NULL
            """, arguments: [
                entryKey, kind, title, saved, markedDone, createdAt, updatedAt,
            ])
    }

    /// Inserts a version without changing progress. Used by document and raw
    /// page writes, which know the extraction but not the place.
    static func ensureVersion(
        _ db: Database, entryKey: String, contentHash: String, extractorVersion: Int,
        documentID: String, totalWords: Int, fetchedAt: Double, updatedAt: Double
    ) throws {
        try db.execute(sql: """
            INSERT INTO library_version(
                entry_key, content_hash, extractor_version, document_id, total_words,
                word_index, furthest, anchor_hash, anchor_head, fetched_at, updated_at, deleted_at)
            VALUES (?, ?, ?, ?, ?, 0, 0, '', '', ?, ?, NULL)
            ON CONFLICT(entry_key, content_hash, extractor_version) DO UPDATE SET
                document_id = excluded.document_id,
                total_words = excluded.total_words,
                fetched_at = COALESCE(library_version.fetched_at, excluded.fetched_at),
                updated_at = max(library_version.updated_at, excluded.updated_at),
                deleted_at = NULL
            """, arguments: [
                entryKey, contentHash, extractorVersion, documentID, totalWords, fetchedAt, updatedAt,
            ])
    }

    /// Inserts a version with the place copied from the flat row.
    static func upsertVersion(
        _ db: Database, entryKey: String, contentHash: String, extractorVersion: Int,
        documentID: String, totalWords: Int, wordIndex: Int, furthest: Int,
        anchorHash: String, anchorHead: String, fetchedAt: Double, updatedAt: Double
    ) throws {
        try db.execute(sql: """
            INSERT INTO library_version(
                entry_key, content_hash, extractor_version, document_id, total_words,
                word_index, furthest, anchor_hash, anchor_head, fetched_at, updated_at, deleted_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
            ON CONFLICT(entry_key, content_hash, extractor_version) DO UPDATE SET
                document_id = excluded.document_id,
                total_words = excluded.total_words,
                word_index = excluded.word_index,
                furthest = excluded.furthest,
                anchor_hash = excluded.anchor_hash,
                anchor_head = excluded.anchor_head,
                fetched_at = COALESCE(library_version.fetched_at, excluded.fetched_at),
                updated_at = excluded.updated_at,
                deleted_at = NULL
            """, arguments: [
                entryKey, contentHash, extractorVersion, documentID, totalWords,
                wordIndex, furthest, anchorHash, anchorHead, fetchedAt, updatedAt,
            ])
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
