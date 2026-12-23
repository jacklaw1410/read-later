import Foundation
import GRDB
import ReadLaterCore

func makeMigrator() -> DatabaseMigrator {
    var migrator = DatabaseMigrator()
    migrator.eraseDatabaseOnSchemaChange = false

    migrator.registerMigration("v1_initial") { db in
        try Schema.createBaseTables(db)
    }

    migrator.registerMigration("v2_fts") { db in
        try Schema.createPhraseFTS(db)
        try db.execute(sql: "INSERT INTO phrase_ft(phrase_ft) VALUES('rebuild')")
    }

    migrator.registerMigration("v3_positions") { db in
        try Schema.createReadingPositionTable(db)
    }

    migrator.registerMigration("v4_saved") { db in
        try db.execute(sql: "ALTER TABLE reading_position ADD COLUMN saved INTEGER NOT NULL DEFAULT 0")
    }

    migrator.registerMigration("v5_position_origin") { db in
        try db.execute(sql: "ALTER TABLE reading_position ADD COLUMN url TEXT")
        try db.execute(sql: "ALTER TABLE reading_position ADD COLUMN total_words INTEGER NOT NULL DEFAULT 0")
    }

    migrator.registerMigration("v6_syncoplog") { db in
        try db.execute(sql: "ALTER TABLE \(Schema.legacyChangelog) RENAME TO \(Schema.syncOplog)")
    }

    migrator.registerMigration("v7_library_identity") { db in
        try db.execute(sql: "ALTER TABLE reading_position ADD COLUMN extractor_version INTEGER NOT NULL DEFAULT 0")
        try db.execute(sql: "ALTER TABLE reading_position ADD COLUMN furthest INTEGER NOT NULL DEFAULT 0")
        try db.execute(sql: "ALTER TABLE reading_position ADD COLUMN marked_done INTEGER NOT NULL DEFAULT 0")
        try db.execute(sql: "ALTER TABLE reading_position ADD COLUMN anchor_hash TEXT NOT NULL DEFAULT ''")
        try db.execute(sql: "ALTER TABLE reading_position ADD COLUMN anchor_head TEXT NOT NULL DEFAULT ''")
        try db.execute(sql: "ALTER TABLE reading_position ADD COLUMN original_url TEXT")
        try db.execute(sql: "ALTER TABLE document ADD COLUMN source_sha256 TEXT")
        try db.execute(sql: "ALTER TABLE document ADD COLUMN original_url TEXT")
        try db.execute(sql: """
            CREATE TABLE raw_page(
                content_hash TEXT PRIMARY KEY,
                document_id TEXT NOT NULL,
                html_zlib BLOB NOT NULL,
                status INTEGER NOT NULL,
                final_url TEXT NOT NULL,
                fetched_at REAL NOT NULL
            )
            """)
        try db.execute(sql: "CREATE INDEX idx_raw_page_document ON raw_page(document_id)")

        try db.execute(sql: "UPDATE reading_position SET furthest = min(max(word_index, 0), max(total_words - 1, 0))")

        let documentsToHash = try Row.fetchAll(db, sql: "SELECT id, plan_json FROM document")
        for row in documentsToHash {
            let id: String = row["id"]
            guard let planJSON: String = row["plan_json"],
                  let data = planJSON.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let hash = object["source_sha256"] as? String
            else { continue }
            try db.execute(sql: "UPDATE document SET source_sha256 = ? WHERE id = ?", arguments: [hash, id])
        }
        try db.execute(sql: "CREATE INDEX idx_document_sha ON document(source_sha256)")

        let positions = try Row.fetchAll(db, sql: "SELECT content_hash, url FROM reading_position WHERE url IS NOT NULL")
        for row in positions {
            let hash: String = row["content_hash"]
            let url: String = row["url"]
            let canonical = CanonicalURL.canonicalize(url)
            if canonical != url {
                try db.execute(sql: "UPDATE reading_position SET url = ? WHERE content_hash = ?",
                               arguments: [canonical, hash])
            }
        }
        let documents = try Row.fetchAll(db, sql: "SELECT id, url FROM document WHERE url IS NOT NULL")
        for row in documents {
            let id: String = row["id"]
            let url: String = row["url"]
            let canonical = CanonicalURL.canonicalize(url)
            if canonical != url {
                try db.execute(sql: "UPDATE document SET url = ? WHERE id = ?",
                               arguments: [canonical, id])
            }
        }

        let rows = try Row.fetchAll(db, sql: """
            SELECT content_hash, document_id, total_words, word_index, furthest FROM reading_position WHERE url IS NULL OR url = ''
            """)
        for row in rows {
            let hash: String = row["content_hash"]
            let docID: String = row["document_id"]
            let total: Int = (row["total_words"] as Int?) ?? 0
            let word: Int = (row["word_index"] as Int?) ?? 0
            let furthest: Int = (row["furthest"] as Int?) ?? 0
            guard let doc = try Row.fetchOne(db, sql: """
                SELECT url, plan_json FROM document WHERE id = ?
                """, arguments: [docID]) else { continue }
            let url: String? = doc["url"]
            var healed = total
            if total <= 0,
               let planJSON: String = doc["plan_json"],
               let data = planJSON.data(using: .utf8),
               let plan = try? JSONDecoder().decode(BlockPlan.self, from: data) {
                healed = SpokenWordNumbering(plan: plan).totalWords
            }
            let healedTotal = max(0, healed)
            let clampedWord = min(max(word, 0), max(healedTotal - 1, 0))
            let seeded = min(max(furthest, clampedWord), max(healedTotal - 1, 0))
            let finished: Int = (healedTotal > 0 && clampedWord >= healedTotal - 1) ? 1 : 0
            try db.execute(sql: """
                UPDATE reading_position SET url = ?, total_words = ?, word_index = ?, finished = ?, furthest = ? WHERE content_hash = ?
                """, arguments: [url, healedTotal, clampedWord, finished, seeded, hash])
        }

        try db.execute(sql: """
            CREATE INDEX idx_reading_position_url ON reading_position(url, original_url)
            """)
    }

    migrator.registerMigration("v8_library_tables") { db in
        try Schema.createLibraryTables(db)

        let rows = try Row.fetchAll(db, sql: """
            SELECT content_hash, document_id, title, word_index, saved, url, original_url,
                   total_words, extractor_version, furthest, marked_done,
                   anchor_hash, anchor_head, updated_at
            FROM reading_position
            """)
        for row in rows {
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
            let key = LibraryIdentity.entryKey(
                urlString: urlString, originalURLString: originalURLString, contentHash: hash)
            try LibraryIdentity.upsertEntryForBackfill(
                db, entryKey: key,
                kind: LibraryIdentity.kind(urlString: urlString, originalURLString: originalURLString),
                title: title, saved: saved, markedDone: markedDone,
                createdAt: addedAt ?? updatedAt, updatedAt: updatedAt)
            try LibraryIdentity.upsertVersion(
                db, entryKey: key, contentHash: hash, extractorVersion: extractorVersion,
                documentID: documentID, totalWords: totalWords, wordIndex: wordIndex,
                furthest: furthest, anchorHash: anchorHash, anchorHead: anchorHead,
                fetchedAt: addedAt ?? updatedAt, updatedAt: updatedAt)
        }
    }

    migrator.registerMigration("v9_entry_original_url") { db in
        try db.execute(sql: "ALTER TABLE library_entry ADD COLUMN original_url TEXT")
        let keys = try String.fetchAll(db, sql: "SELECT entry_key FROM library_entry")
        for key in keys {
            let original: String? = try String.fetchOne(db, sql: """
                SELECT rp.original_url
                FROM library_version v
                JOIN reading_position rp ON rp.content_hash = v.content_hash
                WHERE v.entry_key = ?
                ORDER BY COALESCE(v.fetched_at, 0) DESC, v.updated_at DESC
                LIMIT 1
                """, arguments: [key])
            guard let original, !original.isEmpty else { continue }
            try db.execute(
                sql: "UPDATE library_entry SET original_url = ? WHERE entry_key = ?",
                arguments: [original, key])
        }
    }

    migrator.registerMigration("v10_drop_flat_position") { db in
        try db.execute(sql: "DROP TABLE reading_position")
    }

    return migrator
}
