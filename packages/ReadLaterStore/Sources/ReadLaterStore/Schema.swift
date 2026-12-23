import GRDB

enum Schema {
    static let document = "document"
    static let phrase = "phrase"
    static let phraseOccurrence = "phrase_occurrence"
    static let syncOplog = "syncoplog"
    static let legacyChangelog = "changelog"
    static let phraseFTS = "phrase_ft"
    static let libraryEntry = "library_entry"
    static let libraryVersion = "library_version"

    static func createBaseTables(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE document(
                id TEXT PRIMARY KEY,
                url TEXT,
                title TEXT,
                added_at REAL,
                plan_json TEXT NOT NULL
            )
            """)
        try db.execute(sql: """
            CREATE TABLE phrase(
                id TEXT PRIMARY KEY,
                word TEXT NOT NULL,
                gloss TEXT NOT NULL,
                source TEXT NOT NULL,
                created_at REAL NOT NULL
            )
            """)
        try db.execute(sql: """
            CREATE TABLE phrase_occurrence(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                phrase_id TEXT NOT NULL REFERENCES phrase(id) ON DELETE CASCADE,
                document_id TEXT NOT NULL REFERENCES document(id) ON DELETE CASCADE,
                block_id INTEGER NOT NULL,
                char_offset INTEGER NOT NULL,
                created_at REAL NOT NULL
            )
            """)
        try db.execute(sql: """
            CREATE TABLE \(Schema.legacyChangelog)(
                seq INTEGER PRIMARY KEY AUTOINCREMENT,
                device TEXT NOT NULL,
                "at" REAL NOT NULL,
                op TEXT NOT NULL,
                payload TEXT NOT NULL
            )
            """)
    }

    static func createPhraseFTS(_ db: Database) throws {
        try db.execute(sql: """
            CREATE VIRTUAL TABLE phrase_ft USING fts5(
                word, gloss,
                content='phrase', content_rowid='rowid',
                tokenize='unicode61'
            )
            """)
        try db.execute(sql: """
            CREATE TRIGGER phrase_ai AFTER INSERT ON phrase BEGIN
                INSERT INTO phrase_ft(rowid, word, gloss)
                VALUES (new.rowid, new.word, new.gloss);
            END
            """)
        try db.execute(sql: """
            CREATE TRIGGER phrase_ad AFTER DELETE ON phrase BEGIN
                INSERT INTO phrase_ft(phrase_ft, rowid, word, gloss)
                VALUES ('delete', old.rowid, old.word, old.gloss);
            END
            """)
        try db.execute(sql: """
            CREATE TRIGGER phrase_au AFTER UPDATE ON phrase BEGIN
                INSERT INTO phrase_ft(phrase_ft, rowid, word, gloss)
                VALUES ('delete', old.rowid, old.word, old.gloss);
                INSERT INTO phrase_ft(rowid, word, gloss)
                VALUES (new.rowid, new.word, new.gloss);
            END
            """)
    }

    static func createReadingPositionTable(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE reading_position(
                content_hash TEXT PRIMARY KEY,
                document_id TEXT NOT NULL,
                title TEXT NOT NULL,
                word_index INTEGER NOT NULL,
                finished INTEGER NOT NULL DEFAULT 0,
                updated_at REAL NOT NULL
            )
            """)
        try db.execute(sql: """
            CREATE INDEX idx_reading_position_updated
            ON reading_position(updated_at DESC)
            """)
    }

    static func createLibraryTables(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE \(libraryEntry)(
                entry_key TEXT PRIMARY KEY,
                kind TEXT NOT NULL CHECK(kind IN ('link', 'paste')),
                title TEXT NOT NULL,
                saved INTEGER NOT NULL DEFAULT 0,
                marked_done INTEGER NOT NULL DEFAULT 0,
                marked_at REAL,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                deleted_at REAL
            )
            """)
        try db.execute(sql: """
            CREATE INDEX idx_library_entry_updated
            ON \(libraryEntry)(updated_at DESC)
            """)
        try db.execute(sql: """
            CREATE TABLE \(libraryVersion)(
                entry_key TEXT NOT NULL REFERENCES \(libraryEntry)(entry_key) ON DELETE CASCADE,
                content_hash TEXT NOT NULL,
                extractor_version INTEGER NOT NULL,
                document_id TEXT NOT NULL,
                total_words INTEGER NOT NULL DEFAULT 0,
                word_index INTEGER NOT NULL DEFAULT 0,
                furthest INTEGER NOT NULL DEFAULT 0,
                anchor_hash TEXT NOT NULL DEFAULT '',
                anchor_head TEXT NOT NULL DEFAULT '',
                fetched_at REAL,
                updated_at REAL NOT NULL,
                deleted_at REAL,
                PRIMARY KEY(entry_key, content_hash, extractor_version)
            )
            """)
        try db.execute(sql: """
            CREATE INDEX idx_library_version_document
            ON \(libraryVersion)(document_id)
            """)
    }
}
