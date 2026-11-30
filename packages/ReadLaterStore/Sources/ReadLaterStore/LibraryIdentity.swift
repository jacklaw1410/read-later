import Foundation
import GRDB
import ReadLaterCore

/// The Entry/Version layer beside the flat `reading_position` row.
///
/// Entry identity is settled (research `spec/library-identity.md` §§3, 6,
/// `SCOPE.md` §5 2026-11-30): a link keys by its canonical URL, a paste by
/// `paste:<content_hash>`. Every read now projects the newest version under
/// an entry, and every action writes the entry. The flat row stays as a
/// dual-written mirror until the contract step drops it.
enum LibraryIdentity {
    /// Keeps paste keys out of the URL namespace. Byte-identical text can
    /// never share an entry with a link (research `spec/library-identity.md`
    /// §3).
    static let pastePrefix = "paste:"

    static let linkKind = "link"
    static let pasteKind = "paste"

    // MARK: - Identity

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
        document.url == nil && document.originalURL == nil ? pasteKind : linkKind
    }

    static func kind(urlString: String?, originalURLString: String?) -> String {
        nonEmpty(urlString) == nil && nonEmpty(originalURLString) == nil ? pasteKind : linkKind
    }

    // MARK: - Reads

    /// Columns shared by every projection. `document_url` is the live
    /// document's URL; a released version falls back to the entry key.
    private static let projection = """
        e.entry_key AS entry_key,
        e.kind AS kind,
        e.title AS entry_title,
        e.saved AS saved,
        e.marked_done AS marked_done,
        e.original_url AS entry_original_url,
        v.content_hash AS content_hash,
        v.document_id AS document_id,
        v.total_words AS total_words,
        v.word_index AS word_index,
        v.furthest AS furthest,
        v.extractor_version AS extractor_version,
        v.anchor_hash AS anchor_hash,
        v.anchor_head AS anchor_head,
        v.updated_at AS version_updated_at,
        d.id AS document_present,
        d.url AS document_url
        """

    /// Keeps exactly one version per entry: the newest by `fetched_at`, then
    /// `updated_at`, then insertion order (research `spec/library-identity.md`
    /// §6). An entry tombstone hides the entry and every version under it.
    private static let newestVersion = """
        FROM library_entry e
        JOIN library_version v ON v.entry_key = e.entry_key AND v.deleted_at IS NULL
        LEFT JOIN document d ON d.id = v.document_id
        WHERE e.deleted_at IS NULL
          AND NOT EXISTS (
            SELECT 1 FROM library_version v2
            WHERE v2.entry_key = v.entry_key
              AND v2.deleted_at IS NULL
              AND (
                COALESCE(v2.fetched_at, 0) > COALESCE(v.fetched_at, 0)
                OR (COALESCE(v2.fetched_at, 0) = COALESCE(v.fetched_at, 0)
                    AND v2.updated_at > v.updated_at)
                OR (COALESCE(v2.fetched_at, 0) = COALESCE(v.fetched_at, 0)
                    AND v2.updated_at = v.updated_at
                    AND v2.rowid > v.rowid)
              )
          )
        """

    /// One version by its content hash. A hash can appear under more than
    /// one entry only for byte-identical link and paste text; the newest
    /// version wins so a caller holding a hash still lands somewhere sane.
    static func position(_ db: Database, contentHash: String) throws -> ReadingPosition? {
        let row = try Row.fetchOne(db, sql: """
            SELECT \(projection)
            FROM library_version v
            JOIN library_entry e ON e.entry_key = v.entry_key AND e.deleted_at IS NULL
            LEFT JOIN document d ON d.id = v.document_id
            WHERE v.deleted_at IS NULL AND v.content_hash = ?
            ORDER BY v.updated_at DESC, v.rowid DESC
            LIMIT 1
            """, arguments: [contentHash])
        return try row.map { try position(from: $0) }
    }

    static func position(_ db: Database, documentID: UUID) throws -> ReadingPosition? {
        let row = try Row.fetchOne(db, sql: """
            SELECT \(projection)
            FROM library_version v
            JOIN library_entry e ON e.entry_key = v.entry_key AND e.deleted_at IS NULL
            LEFT JOIN document d ON d.id = v.document_id
            WHERE v.deleted_at IS NULL AND v.document_id = ?
            ORDER BY v.updated_at DESC, v.rowid DESC
            LIMIT 1
            """, arguments: [documentID.uuidString])
        return try row.map { try position(from: $0) }
    }

    /// The browse list: one row per entry, newest first.
    static func recent(_ db: Database, limit: Int) throws -> [ReadingPosition] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT \(projection)
            \(newestVersion)
            ORDER BY e.updated_at DESC, e.entry_key ASC
            LIMIT ?
            """, arguments: [limit])
        return try rows.map { try position(from: $0) }
    }

    /// The saved queue: entries the reader chose.
    static func saved(_ db: Database) throws -> [ReadingPosition] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT \(projection)
            \(newestVersion)
            AND e.saved = 1
            ORDER BY e.updated_at DESC, e.entry_key ASC
            """)
        return try rows.map { try position(from: $0) }
    }

    /// The newest unfinished entry, for the launch affordance. Derived from
    /// the newest version's `furthest`, never a stored flag.
    static func latestUnfinished(_ db: Database) throws -> ReadingPosition? {
        let row = try Row.fetchOne(db, sql: """
            SELECT \(projection)
            \(newestVersion)
            AND v.total_words > 0
            AND NOT (v.furthest >= v.total_words - 1)
            ORDER BY e.updated_at DESC, e.entry_key ASC
            LIMIT 1
            """)
        return try row.map { try position(from: $0) }
    }

    /// Other versions under the same entry whose identity still matches the
    /// open URL. The caller absorbs only versions whose document is gone;
    /// live versions stay untouched. A released version has no document URL,
    /// so the entry key is its identity. A live version with no URL of its
    /// own shares only provenance and is dropped, as before: a re-pointed
    /// short link must never merge two articles.
    static func siblings(_ db: Database, url: String, excluding contentHash: String) throws -> [ReadingPosition] {
        let canonical = CanonicalURL.canonicalize(url)
        let direct = try siblingVersions(
            db, entryKey: canonical, canonical: canonical, excluding: contentHash)
        if !direct.isEmpty { return direct }
        // Release-only fallback: an entry keyed by the pasted link when the
        // document's own URL was never recorded. Scan only when the direct
        // identity found nothing, so the common open pays one lookup.
        guard let fallback = try releasedEntryKey(db, matching: canonical) else {
            return direct
        }
        return try siblingVersions(
            db, entryKey: fallback, canonical: canonical, excluding: contentHash)
    }

    private static func siblingVersions(
        _ db: Database, entryKey: String, canonical: String, excluding contentHash: String
    ) throws -> [ReadingPosition] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT \(projection)
            FROM library_entry e
            JOIN library_version v ON v.entry_key = e.entry_key AND v.deleted_at IS NULL
            LEFT JOIN document d ON d.id = v.document_id
            WHERE e.deleted_at IS NULL
              AND e.entry_key = ?
              AND v.content_hash != ?
            ORDER BY v.updated_at DESC, v.rowid DESC
            """, arguments: [entryKey, contentHash])
        var result: [ReadingPosition] = []
        for row in rows {
            let live: String? = row["document_present"]
            if live != nil {
                let raw: String? = row["document_url"]
                guard let raw = nonEmpty(raw),
                      CanonicalURL.canonicalize(raw) == canonical
                else { continue }
            }
            result.append(try position(from: row))
        }
        return result
    }

    /// A link entry whose pasted link canonicalizes to `canonical` and whose
    /// documents are all gone. This is the release-only fallback: a live row
    /// that merely shares a pasted link is never an identity match.
    private static func releasedEntryKey(_ db: Database, matching canonical: String) throws -> String? {
        let rows = try Row.fetchAll(db, sql: """
            SELECT entry_key, original_url FROM library_entry
            WHERE deleted_at IS NULL AND original_url IS NOT NULL
            """)
        for row in rows {
            let key: String = row["entry_key"]
            guard key != canonical,
                  let raw: String = row["original_url"],
                  CanonicalURL.canonicalize(raw) == canonical
            else { continue }
            let live = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(
                    SELECT 1 FROM library_version v
                    JOIN document d ON d.id = v.document_id
                    WHERE v.entry_key = ? AND v.deleted_at IS NULL
                )
                """, arguments: [key]) ?? false
            if !live { return key }
        }
        return nil
    }

    // MARK: - Writes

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
        let hash = Store.resumeKey(for: document)
        try upsertEntry(
            db, entryKey: key, kind: kind(for: document), title: document.title,
            saved: false, markedDone: false,
            originalURL: document.originalURL?.absoluteString,
            createdAt: addedAt, updatedAt: addedAt)
        try ensureVersion(
            db, entryKey: key, contentHash: hash,
            extractorVersion: document.plan.extractorVersion,
            documentID: document.id.uuidString, totalWords: total,
            fetchedAt: fetched, updatedAt: fetched)
        try updateFlatMirror(db, entryKey: key, contentHash: hash,
                             extractorVersion: document.plan.extractorVersion)
    }

    /// Writes one reading tick. Entry identity prefers the version already
    /// stored for this document, so a tick that carries no URL never invents
    /// a second entry for the same article. A first tick on an unknown
    /// document derives the key from the document itself.
    static func recordPosition(
        _ db: Database, document: Document, contentHash: String, totalWords: Int,
        wordIndex: Int, extractorVersion: Int, anchor: SentenceAnchor, at date: Date
    ) throws {
        let documentID = document.id.uuidString
        let existingKey = try String.fetchOne(db, sql: """
            SELECT entry_key FROM library_version
            WHERE content_hash = ? AND document_id = ?
            ORDER BY updated_at DESC, rowid DESC LIMIT 1
            """, arguments: [contentHash, documentID])
        let key: String
        let kind: String
        if let existingKey {
            key = existingKey
            kind = try String.fetchOne(db, sql: """
                SELECT kind FROM library_entry WHERE entry_key = ?
                """, arguments: [key]) ?? self.kind(for: document)
        } else {
            key = entryKey(for: document)
            kind = self.kind(for: document)
        }
        let createdAt = try Double.fetchOne(db, sql: """
            SELECT created_at FROM library_entry WHERE entry_key = ?
            """, arguments: [key]) ?? document.addedAt.timeIntervalSinceReferenceDate
        let updated = date.timeIntervalSinceReferenceDate
        try upsertEntry(
            db, entryKey: key, kind: kind, title: document.title,
            saved: false, markedDone: false,
            originalURL: document.originalURL?.absoluteString,
            createdAt: createdAt, updatedAt: updated)
        try recordVersion(
            db, entryKey: key, contentHash: contentHash,
            extractorVersion: extractorVersion, documentID: documentID,
            totalWords: totalWords, wordIndex: wordIndex,
            anchorHash: anchor.hash, anchorHead: anchor.head,
            fetchedAt: updated, updatedAt: updated)
        try upsertFlatMirror(db, entryKey: key, contentHash: contentHash,
                             extractorVersion: extractorVersion)
    }

    /// Mirrors the human saved flag on the entry. The flag has no timestamp
    /// of its own, so saving does not reorder the library.
    static func updateSaved(_ db: Database, entryKey: String, saved: Bool) throws {
        try db.execute(
            sql: "UPDATE library_entry SET saved = ? WHERE entry_key = ?",
            arguments: [saved, entryKey])
        try db.execute(sql: """
            UPDATE reading_position SET saved = ?
            WHERE content_hash IN (
                SELECT content_hash FROM library_version WHERE entry_key = ?
            )
            """, arguments: [saved, entryKey])
    }

    /// Legacy hash lookup for callers that still hold a content hash.
    static func updateSaved(_ db: Database, contentHash: String, saved: Bool) throws {
        guard let key = try entryKey(db, forContentHash: contentHash) else {
            try db.execute(
                sql: "UPDATE reading_position SET saved = ? WHERE content_hash = ?",
                arguments: [saved, contentHash])
            return
        }
        try updateSaved(db, entryKey: key, saved: saved)
    }

    /// Sets the pasted link as provenance on the newest entry for this hash
    /// and on its flat mirror.
    static func updateOriginalURL(_ db: Database, contentHash: String, entryKey: String?) throws {
        let key: String?
        if let entryKey {
            key = entryKey
        } else {
            key = try self.entryKey(db, forContentHash: contentHash)
        }
        if let key {
            try db.execute(
                sql: "UPDATE library_entry SET original_url = ? WHERE entry_key = ?",
                arguments: [nil, key])
        }
        try db.execute(
            sql: "UPDATE reading_position SET original_url = NULL WHERE content_hash = ?",
            arguments: [contentHash])
    }

    /// Entry key for a content hash. Nil when the hash only exists in the
    /// legacy flat row.
    static func entryKey(_ db: Database, forContentHash contentHash: String) throws -> String? {
        try String.fetchOne(db, sql: """
            SELECT entry_key FROM library_version
            WHERE content_hash = ?
            ORDER BY updated_at DESC, rowid DESC LIMIT 1
            """, arguments: [contentHash])
    }

    static func entryKey(_ db: Database, forDocumentID documentID: String) throws -> String? {
        try String.fetchOne(db, sql: """
            SELECT entry_key FROM library_version
            WHERE document_id = ?
            ORDER BY updated_at DESC, rowid DESC LIMIT 1
            """, arguments: [documentID])
    }

    static func documentIDs(_ db: Database, entryKey: String) throws -> [String] {
        try String.fetchAll(db, sql: """
            SELECT DISTINCT document_id FROM library_version WHERE entry_key = ?
            """, arguments: [entryKey])
    }

    /// Retires one version after a changed-content refetch. The version row
    /// and its flat mirror go; versions under another entry with the same
    /// hash are not touched.
    static func deleteVersion(
        _ db: Database, entryKey: String?, contentHash: String, extractorVersion: Int
    ) throws {
        if let entryKey {
            try db.execute(sql: """
                DELETE FROM library_version
                WHERE entry_key = ? AND content_hash = ? AND extractor_version = ?
                """, arguments: [entryKey, contentHash, extractorVersion])
        } else {
            try db.execute(sql: """
                DELETE FROM library_version
                WHERE content_hash = ? AND extractor_version = ?
                """, arguments: [contentHash, extractorVersion])
        }
        try db.execute(
            sql: "DELETE FROM reading_position WHERE content_hash = ?",
            arguments: [contentHash])
    }

    /// Seeds the new version after a refetch. A raced first tick must keep
    /// its live word: the stored word wins, clamped to the new length, and
    /// `furthest` merges under the same ceiling.
    static func seedVersion(
        _ db: Database, entryKey: String, kind: String, title: String,
        contentHash: String, extractorVersion: Int, documentID: String,
        totalWords: Int, wordIndex: Int, furthest: Int,
        anchorHash: String, anchorHead: String,
        saved: Bool, markedDone: Bool, originalURL: String?,
        createdAt: Double, at date: Date
    ) throws {
        let updated = date.timeIntervalSinceReferenceDate
        try upsertEntry(
            db, entryKey: entryKey, kind: kind, title: title,
            saved: saved, markedDone: markedDone, originalURL: originalURL,
            createdAt: createdAt, updatedAt: updated)
        try db.execute(sql: """
            INSERT INTO library_version(
                entry_key, content_hash, extractor_version, document_id, total_words,
                word_index, furthest, anchor_hash, anchor_head, fetched_at, updated_at, deleted_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
            ON CONFLICT(entry_key, content_hash, extractor_version) DO UPDATE SET
                document_id = excluded.document_id,
                total_words = excluded.total_words,
                word_index = excluded.word_index,
                furthest = min(max(library_version.furthest, excluded.furthest), max(excluded.total_words - 1, 0)),
                anchor_hash = excluded.anchor_hash,
                anchor_head = excluded.anchor_head,
                fetched_at = COALESCE(library_version.fetched_at, excluded.fetched_at),
                updated_at = excluded.updated_at,
                deleted_at = NULL
            """, arguments: [
                entryKey, contentHash, extractorVersion, documentID, totalWords,
                wordIndex, furthest, anchorHash, anchorHead, updated, updated,
            ])
        try upsertFlatMirror(db, entryKey: entryKey, contentHash: contentHash,
                             extractorVersion: extractorVersion)
    }

    /// Drops the launch offer. The newest version for this hash goes; an
    /// entry with no versions left takes an entry tombstone so the list and
    /// the offer agree. The next tick resurrects the entry.
    static func dismiss(_ db: Database, contentHash: String, at date: Date) throws {
        let keys = try String.fetchAll(db, sql: """
            SELECT DISTINCT entry_key FROM library_version WHERE content_hash = ?
            """, arguments: [contentHash])
        for key in keys {
            try db.execute(sql: """
                DELETE FROM library_version WHERE entry_key = ? AND content_hash = ?
                """, arguments: [key, contentHash])
            let remaining = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM library_version WHERE entry_key = ?
                """, arguments: [key]) ?? 0
            if remaining == 0 {
                try db.execute(sql: """
                    UPDATE library_entry SET deleted_at = ? WHERE entry_key = ?
                    """, arguments: [date.timeIntervalSinceReferenceDate, key])
            }
        }
        try db.execute(
            sql: "DELETE FROM reading_position WHERE content_hash = ?",
            arguments: [contentHash])
    }

    /// Remove: one tombstone on the entry covers every version under it.
    /// Locally the flat mirrors go so no query reads a live-looking row.
    static func tombstoneEntry(_ db: Database, entryKey: String, at date: Date) throws {
        try db.execute(sql: """
            UPDATE library_entry
            SET deleted_at = COALESCE(deleted_at, ?), updated_at = max(updated_at, ?)
            WHERE entry_key = ?
            """, arguments: [date.timeIntervalSinceReferenceDate, date.timeIntervalSinceReferenceDate, entryKey])
        try db.execute(sql: """
            DELETE FROM reading_position
            WHERE content_hash IN (
                SELECT content_hash FROM library_version WHERE entry_key = ?
            )
            """, arguments: [entryKey])
        // A version whose document already went can still leave an orphan
        // raw page. Drop it unless another live document reads the bytes.
        try db.execute(sql: """
            DELETE FROM raw_page
            WHERE content_hash IN (
                SELECT content_hash FROM library_version WHERE entry_key = ?
            )
            AND NOT EXISTS (
                SELECT 1 FROM document WHERE source_sha256 = raw_page.content_hash
            )
            """, arguments: [entryKey])
        // Remove drops the place too. The entry tombstone covers every
        // version, so the local rows go; a later save starts a fresh version
        // at word zero instead of resurrecting forgotten progress.
        try db.execute(
            sql: "DELETE FROM library_version WHERE entry_key = ?",
            arguments: [entryKey])
    }

    // MARK: - Row writers

    /// Inserts or merges one entry. `saved` and `markedDone` merge with max:
    /// a sibling version's tick must never clear a human signal. `title`
    /// follows the newest version. `original_url` is last-non-nil-wins: a
    /// tick without a link keeps the one an earlier open wrote.
    static func upsertEntry(
        _ db: Database, entryKey: String, kind: String, title: String,
        saved: Bool, markedDone: Bool, originalURL: String?,
        createdAt: Double, updatedAt: Double
    ) throws {
        try db.execute(sql: """
            INSERT INTO library_entry(
                entry_key, kind, title, saved, marked_done, marked_at, created_at, updated_at,
                deleted_at, original_url)
            VALUES (?, ?, ?, ?, ?, NULL, ?, ?, NULL, ?)
            ON CONFLICT(entry_key) DO UPDATE SET
                kind = excluded.kind,
                title = CASE WHEN excluded.updated_at >= library_entry.updated_at
                    THEN excluded.title ELSE library_entry.title END,
                saved = max(library_entry.saved, excluded.saved),
                marked_done = max(library_entry.marked_done, excluded.marked_done),
                created_at = min(library_entry.created_at, excluded.created_at),
                updated_at = max(library_entry.updated_at, excluded.updated_at),
                deleted_at = NULL,
                original_url = COALESCE(excluded.original_url, library_entry.original_url)
            """, arguments: [
                entryKey, kind, title, saved, markedDone, createdAt, updatedAt, originalURL,
            ])
    }

    /// v8 backfill writer. The original-URL column arrives in v9, so the
    /// migration cannot call the current upsert. Kept beside it so the two
    /// stay visibly the same shape.
    static func upsertEntryForBackfill(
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

    /// Writes one tick into its version. The current word moves; `furthest`
    /// is monotonic and clamped to the new length, so a same-hash shrink
    /// cannot derive a false `reachedEnd`.
    static func recordVersion(
        _ db: Database, entryKey: String, contentHash: String, extractorVersion: Int,
        documentID: String, totalWords: Int, wordIndex: Int,
        anchorHash: String, anchorHead: String,
        fetchedAt: Double, updatedAt: Double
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
                furthest = min(max(library_version.furthest, excluded.word_index), max(excluded.total_words - 1, 0)),
                anchor_hash = excluded.anchor_hash,
                anchor_head = excluded.anchor_head,
                fetched_at = COALESCE(library_version.fetched_at, excluded.fetched_at),
                updated_at = excluded.updated_at,
                deleted_at = NULL
            """, arguments: [
                entryKey, contentHash, extractorVersion, documentID, totalWords,
                wordIndex, wordIndex, anchorHash, anchorHead, fetchedAt, updatedAt,
            ])
    }

    /// Inserts a version with the place copied from a flat row (migration).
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

    // MARK: - Flat mirror

    /// Updates an existing flat row after a save or page write. It never
    /// creates one: a save with no tick yet has no place to mirror.
    private static func updateFlatMirror(
        _ db: Database, entryKey: String, contentHash: String, extractorVersion: Int
    ) throws {
        let exists = try Bool.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM reading_position WHERE content_hash = ?)
            """, arguments: [contentHash]) ?? false
        guard exists else { return }
        try writeFlatMirror(db, entryKey: entryKey, contentHash: contentHash,
                            extractorVersion: extractorVersion)
    }

    /// Writes the flat row for one version. Every tick and seed calls this:
    /// the flat row is the compatibility mirror until the contract step.
    private static func upsertFlatMirror(
        _ db: Database, entryKey: String, contentHash: String, extractorVersion: Int
    ) throws {
        try writeFlatMirror(db, entryKey: entryKey, contentHash: contentHash,
                            extractorVersion: extractorVersion)
    }

    private static func writeFlatMirror(
        _ db: Database, entryKey: String, contentHash: String, extractorVersion: Int
    ) throws {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT \(projection)
            FROM library_entry e
            JOIN library_version v ON v.entry_key = e.entry_key
            LEFT JOIN document d ON d.id = v.document_id
            WHERE e.entry_key = ? AND v.content_hash = ? AND v.extractor_version = ?
            LIMIT 1
            """, arguments: [entryKey, contentHash, extractorVersion])
        else { return }
        let projected = try position(from: row)
        try db.execute(sql: """
            INSERT INTO reading_position(
                content_hash, document_id, title, word_index, finished, saved, url, original_url,
                total_words, extractor_version, furthest, marked_done, anchor_hash, anchor_head,
                updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(content_hash) DO UPDATE SET
                document_id = excluded.document_id,
                title = excluded.title,
                word_index = excluded.word_index,
                finished = excluded.finished,
                saved = excluded.saved,
                url = excluded.url,
                original_url = excluded.original_url,
                total_words = excluded.total_words,
                extractor_version = excluded.extractor_version,
                furthest = excluded.furthest,
                marked_done = excluded.marked_done,
                anchor_hash = excluded.anchor_hash,
                anchor_head = excluded.anchor_head,
                updated_at = excluded.updated_at
            """, arguments: [
                projected.contentHash,
                projected.documentID.uuidString,
                projected.title,
                projected.wordIndex,
                projected.finished,
                projected.saved,
                projected.url?.absoluteString,
                projected.originalURL?.absoluteString,
                projected.totalWords,
                projected.extractorVersion,
                projected.furthest,
                projected.markedDone,
                projected.anchorHash,
                projected.anchorHead,
                projected.updatedAt.timeIntervalSinceReferenceDate,
            ])
    }

    // MARK: - Decoding

    private static func position(from row: Row) throws -> ReadingPosition {
        let entryKey: String = row["entry_key"]
        let kind: String = row["kind"]
        let title: String = row["entry_title"]
        let saved: Bool = row["saved"]
        let markedDone: Bool = row["marked_done"]
        let originalURLString: String? = row["entry_original_url"]
        let contentHash: String = row["content_hash"]
        let documentString: String = row["document_id"]
        let totalWords: Int = row["total_words"]
        let wordIndex: Int = row["word_index"]
        let furthest: Int = row["furthest"]
        let extractorVersion: Int = row["extractor_version"]
        let anchorHash: String = row["anchor_hash"]
        let anchorHead: String = row["anchor_head"]
        let updatedAt: Double = row["version_updated_at"]
        guard let documentID = UUID(uuidString: documentString) else {
            throw StoreError.planDecodingFailed
        }
        // A live document supplies its own URL, exactly like the flat row.
        // A released version has no document, so a link falls back to the
        // entry key (the canonical URL); a paste stays URL-less.
        let live: String? = row["document_present"]
        let urlString: String?
        if live != nil {
            let raw: String? = row["document_url"]
            urlString = nonEmpty(raw)
        } else {
            urlString = kind == linkKind ? nonEmpty(entryKey) : nil
        }
        return ReadingPosition(
            entryKey: entryKey, contentHash: contentHash, documentID: documentID,
            title: title, wordIndex: wordIndex, saved: saved,
            url: urlString.flatMap(URL.init(string:)),
            originalURL: nonEmpty(originalURLString).flatMap(URL.init(string:)),
            totalWords: totalWords, furthest: furthest, markedDone: markedDone,
            extractorVersion: extractorVersion,
            anchorHash: anchorHash, anchorHead: anchorHead,
            updatedAt: Date(timeIntervalSinceReferenceDate: updatedAt))
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
