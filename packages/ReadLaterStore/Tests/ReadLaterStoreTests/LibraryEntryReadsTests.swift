import Foundation
import Testing
import ReadLaterCore
@testable import ReadLaterStore

/// The switch step: the library lists entries, and Save, Refresh, Remove and
/// the place all read and write the Entry/Version tables (research
/// `spec/library-identity.md` §§3, 6, 8).
@Suite("Library entries are the read path")
struct LibraryEntryReadsTests {
    @Test("The list shows one row per entry, resolving the newest version")
    func listResolvesNewestVersion() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var first = makeSampleDocument()
        first.addedAt = Date(timeIntervalSinceReferenceDate: 100)
        try store.save(document: first)
        try store.recordPosition(of: first, wordIndex: 2, at: Date(timeIntervalSinceReferenceDate: 100))

        // Same canonical article, changed bytes: a second version under one
        // entry, not a second library row.
        var edited = makeSamplePlan()
        edited.sourceSHA256 = "edited-bytes"
        var second = Document(url: first.url, title: "Edited", plan: edited,
                              addedAt: Date(timeIntervalSinceReferenceDate: 200))
        second.id = UUID()
        try store.save(document: second)
        try store.recordPosition(of: second, wordIndex: 4, at: Date(timeIntervalSinceReferenceDate: 200))

        let rows = try store.recentPositions()
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.entryKey == "https://example.com/article")
        #expect(row.contentHash == Store.resumeKey(for: second))
        #expect(row.title == "Edited")
        #expect(row.wordIndex == 4)
    }

    @Test("Opening resolves the place through the newest entry version")
    func openingResolvesNewestVersion() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let first = makeSampleDocument()
        try store.save(document: first)
        try store.recordPosition(of: first, wordIndex: 5)

        var edited = makeSamplePlan()
        edited.sourceSHA256 = "edited-bytes"
        var second = Document(url: first.url, title: "Edited", plan: edited)
        second.id = UUID()
        try store.save(document: second)
        try store.recordPosition(of: second, wordIndex: 1)

        let row = try #require(try store.recentPositions().first)
        #expect(row.contentHash == Store.resumeKey(for: second))
        // Same hash as the newest version: the stored word survives.
        #expect(store.resolve(row: row, newPlan: edited).start == 1)
        // The older bytes still resolve through the anchor, not the list.
        #expect(try storedVersion(store, contentHash: Store.resumeKey(for: first))?.wordIndex == 5)
    }

    @Test("Save, Refresh and Remove act on the entry")
    func actionsActOnEntry() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 3)
        let key = LibraryIdentity.entryKey(for: document)

        try store.setSaved(entryKey: key, saved: true)
        #expect(try store.savedPositions().map(\.entryKey) == [key])

        // Refresh drops every copy under the entry and keeps the place.
        try store.releaseCopy(entryKey: key)
        #expect(try store.document(id: document.id) == nil)
        let kept = try #require(try storedVersion(store, contentHash: Store.resumeKey(for: document)))
        #expect(kept.entryKey == key)
        #expect(kept.wordIndex == 3)
        #expect(kept.saved == true)

        // Remove tombstones the entry: no place, no list row, no saved queue.
        try store.forget(entryKey: key)
        #expect(try storedVersion(store, contentHash: Store.resumeKey(for: document)) == nil)
        #expect(try store.recentPositions().isEmpty)
        #expect(try store.savedPositions().isEmpty)

        // A later save resurrects the same entry with a fresh version at the
        // top; the forgotten place never comes back.
        try store.save(document: document)
        #expect(try storedVersion(store, contentHash: Store.resumeKey(for: document))?.wordIndex == 0)
        try store.recordPosition(of: document, wordIndex: 1)
        #expect(try store.recentPositions().map(\.entryKey) == [key])
    }

    @Test("A released sibling is absorbed across versions under one entry")
    func releasedSiblingAbsorbsAcrossVersions() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        // Old extraction: document already gone, place kept.
        var oldPlan = makeSamplePlan()
        oldPlan.sourceSHA256 = "old-bytes"
        let old = Document(url: URL(string: "https://example.com/article"),
                           title: "Old", plan: oldPlan)
        let oldKey = LibraryIdentity.entryKey(for: old)
        try store.dbQueue.write { db in
            try LibraryIdentity.upsertEntry(
                db, entryKey: oldKey, kind: "link", title: "Old",
                saved: true, markedDone: false, originalURL: nil,
                createdAt: 100, updatedAt: 100)
            try LibraryIdentity.upsertVersion(
                db, entryKey: oldKey, contentHash: "old-bytes", extractorVersion: 0,
                documentID: UUID().uuidString, totalWords: 14, wordIndex: 5,
                furthest: 5, anchorHash: "", anchorHead: "",
                fetchedAt: 100, updatedAt: 100)
        }

        // New extraction under the same identity, live and newest.
        var newPlan = makeSamplePlan()
        newPlan.sourceSHA256 = "new-bytes"
        var live = Document(url: old.url, title: "Live", plan: newPlan,
                            addedAt: Date(timeIntervalSinceReferenceDate: 200))
        live.id = UUID()
        try store.save(document: live)
        try store.recordPosition(of: live, wordIndex: 1,
                                 at: Date(timeIntervalSinceReferenceDate: 200))

        let siblings = try store.siblingRows(
            url: "https://example.com/article", excluding: Store.resumeKey(for: live))
        #expect(siblings.map(\.contentHash) == ["old-bytes"])

        // The open absorbs it: one version remains under the entry.
        try store.supersedeOnRefetch(
            oldRow: try #require(siblings.first), newDocument: live, startWord: 1)
        #expect(try storedVersion(store, contentHash: "old-bytes") == nil)
        #expect(try store.recentPositions().count == 1)
        #expect(try store.recentPositions().first?.saved == true)
    }

    @Test("An edit and a release both keep the place on reopen")
    func editAndReleaseKeepPlace() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 5)
        let oldRow = try #require(try storedVersion(store, contentHash: Store.resumeKey(for: document)))

        // Edit: changed bytes resolve through the anchor, then retire the old
        // version and seed the new one.
        var editedPlan = makeSamplePlan()
        editedPlan.sourceSHA256 = "edited-bytes"
        var edited = Document(url: document.url, originalURL: document.originalURL,
                              title: "Edited", plan: editedPlan)
        edited.id = UUID()
        try store.save(document: edited)
        let resolved = store.resolve(row: oldRow, newPlan: edited.plan)
        #expect(resolved.start == 0)
        try store.supersedeOnRefetch(oldRow: oldRow, newDocument: edited,
                                     startWord: resolved.start)

        let afterEdit = try #require(try store.recentPositions().first)
        #expect(afterEdit.entryKey == oldRow.entryKey)
        #expect(afterEdit.contentHash == Store.resumeKey(for: edited))

        // Release: the copy goes, the entry and place stay; a re-add under the
        // same identity still finds the place.
        try store.releaseCopy(entryKey: afterEdit.entryKey)
        let released = try #require(try store.recentPositions().first)
        #expect(released.contentHash == Store.resumeKey(for: edited))
        #expect(try store.document(id: edited.id) == nil)
        try store.save(document: edited)
        try store.recordPosition(of: edited, wordIndex: 2)
        #expect(try store.recentPositions().first?.contentHash == Store.resumeKey(for: edited))
    }

    @Test("Byte-identical link and paste list as two entries")
    func linkAndPasteListSeparately() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let link = makeSampleDocument()
        try store.save(document: link)
        try store.recordPosition(of: link, wordIndex: 2)

        var paste = makeSampleDocument()
        paste.id = UUID()
        paste.url = nil
        paste.originalURL = nil
        #expect(Store.resumeKey(for: paste) == Store.resumeKey(for: link))
        try store.save(document: paste)
        try store.recordPosition(of: paste, wordIndex: 6)

        let rows = try store.recentPositions()
        #expect(rows.count == 2)
        #expect(Set(rows.map(\.entryKey)).count == 2)
        let pasteKey = LibraryIdentity.entryKey(for: paste)
        #expect(rows.contains { $0.entryKey == pasteKey && $0.wordIndex == 6 })

        // Human flags are entry-scoped even when the bytes are identical.
        try store.setSaved(entryKey: pasteKey, saved: true)
        #expect(try store.savedPositions().map(\.entryKey) == [pasteKey])
        let linkKey = try #require(rows.first { $0.entryKey != pasteKey }?.entryKey)
        let refreshed = try store.recentPositions()
        #expect(refreshed.first { $0.entryKey == linkKey }?.saved == false)
    }

    @Test("The pasted link lives on the entry and survives a release")
    func pastedLinkLivesOnEntry() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var document = makeSampleDocument()
        document.originalURL = URL(string: "https://short.link/x?utm_source=feed")
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 1)

        let key = LibraryIdentity.entryKey(for: document)
        let before = try #require(try storedVersion(store, contentHash: Store.resumeKey(for: document)))
        #expect(before.entryKey == key)
        #expect(before.originalURL?.absoluteString == "https://short.link/x?utm_source=feed")

        // A tick that carries no link keeps the entry's provenance.
        var noLink = document
        noLink.originalURL = nil
        try store.recordPosition(of: noLink, wordIndex: 2)
        #expect(try storedVersion(store, contentHash: Store.resumeKey(for: document))?
            .originalURL?.absoluteString == "https://short.link/x?utm_source=feed")

        // A release keeps the entry key, so refetch still prefers the pasted
        // link and the canonical URL stays available as a fallback.
        try store.releaseCopy(entryKey: key)
        let released = try #require(try store.recentPositions().first)
        #expect(released.entryKey == key)
        #expect(released.url?.absoluteString == "https://example.com/article")
        #expect(released.originalURL?.absoluteString == "https://short.link/x?utm_source=feed")
    }
}
