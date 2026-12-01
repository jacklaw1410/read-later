import Foundation
import GRDB
import Testing
import ReadLaterCore
@testable import ReadLaterStore

/// The human finished signal: mark, undo and its timestamp
/// (research `spec/library-identity.md` §5; `SCOPE.md` §5 2026-12-01).
@Suite("Mark finished")
struct MarkFinishedTests {
    @Test("A mark sets the flag and stores its timestamp")
    func markSetsFlagAndStamp() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }
        let document = makeSampleDocument()
        try store.save(document: document)
        let row = try #require(try store.position(documentID: document.id))

        try store.setMarkedDone(
            entryKey: row.entryKey, markedDone: true,
            at: Date(timeIntervalSinceReferenceDate: 5_000))

        let marked = try #require(try store.position(documentID: document.id))
        #expect(marked.markedDone)
        #expect(try stamp(store, entryKey: row.entryKey) == 5_000)
    }

    @Test("Undo clears the flag and the timestamp together")
    func undoClearsBoth() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }
        let document = makeSampleDocument()
        try store.save(document: document)
        let row = try #require(try store.position(documentID: document.id))
        try store.setMarkedDone(
            entryKey: row.entryKey, markedDone: true,
            at: Date(timeIntervalSinceReferenceDate: 5_000))

        try store.setMarkedDone(
            entryKey: row.entryKey, markedDone: false,
            at: Date(timeIntervalSinceReferenceDate: 6_000))

        let undone = try #require(try store.position(documentID: document.id))
        #expect(!undone.markedDone)
        #expect(try stamp(store, entryKey: row.entryKey) == nil)
    }

    @Test("A re-mark replaces the timestamp")
    func remarkReplacesStamp() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }
        let document = makeSampleDocument()
        try store.save(document: document)
        let row = try #require(try store.position(documentID: document.id))
        try store.setMarkedDone(
            entryKey: row.entryKey, markedDone: true,
            at: Date(timeIntervalSinceReferenceDate: 5_000))

        try store.setMarkedDone(
            entryKey: row.entryKey, markedDone: true,
            at: Date(timeIntervalSinceReferenceDate: 7_000))

        #expect(try stamp(store, entryKey: row.entryKey) == 7_000)
    }

    @Test("A later place write keeps the mark and its stamp")
    func placeWriteKeepsMark() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }
        let document = makeSampleDocument()
        try store.save(document: document)
        let row = try #require(try store.position(documentID: document.id))
        try store.setMarkedDone(
            entryKey: row.entryKey, markedDone: true,
            at: Date(timeIntervalSinceReferenceDate: 5_000))

        // The entry upsert clamps `marked_done` with max(): a tick must not
        // clear the human signal, and it must not touch the stamp either.
        try store.recordPosition(of: document, wordIndex: 1)

        let after = try #require(try store.position(documentID: document.id))
        #expect(after.markedDone)
        #expect(try stamp(store, entryKey: row.entryKey) == 5_000)
    }

    @Test("A mark on one entry leaves the other alone")
    func markIsPerEntry() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }
        let first = makeSampleDocument()
        var second = makeSampleDocument()
        second.url = URL(string: "https://example.com/other")
        second.title = "Other"
        try store.save(document: first)
        try store.save(document: second)
        let firstRow = try #require(try store.position(documentID: first.id))

        try store.setMarkedDone(
            entryKey: firstRow.entryKey, markedDone: true,
            at: Date(timeIntervalSinceReferenceDate: 5_000))

        let other = try #require(try store.position(documentID: second.id))
        #expect(!other.markedDone)
    }

    private func stamp(_ store: Store, entryKey: String) throws -> Double? {
        try store.dbQueue.read { db in
            try Double.fetchOne(
                db, sql: "SELECT marked_at FROM library_entry WHERE entry_key = ?",
                arguments: [entryKey])
        }
    }
}
