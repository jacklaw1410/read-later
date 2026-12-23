import Foundation
import GRDB
import Testing
import ReadLaterCore
@testable import ReadLaterStore

@Suite("Library identity placeholder schema")
struct LibraryIdentityTests {
    @Test("Furthest is monotonic across re-opens")
    func furthestNeverRegresses() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        let key = Store.resumeKey(for: document)
        try store.recordPosition(of: document, wordIndex: 5)
        #expect(try storedVersion(store, contentHash: key)?.furthest == 5)

        try store.recordPosition(of: document, wordIndex: 2)
        let back = try storedVersion(store, contentHash: key)
        #expect(back?.wordIndex == 2)
        #expect(back?.furthest == 5)
    }

    @Test("ReachedEnd derives from furthest, never stored")
    func reachedEndIsDerived() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        let total = SpokenWordNumbering(plan: document.plan).totalWords
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 1)

        let key = Store.resumeKey(for: document)
        #expect(try storedVersion(store, contentHash: key)?.reachedEnd == false)

        try store.recordPosition(of: document, wordIndex: total - 1)
        #expect(try storedVersion(store, contentHash: key)?.reachedEnd == true)

        try store.recordPosition(of: document, wordIndex: 0)
        #expect(try storedVersion(store, contentHash: key)?.reachedEnd == true)

        #expect(ReadingPosition.isReachedEnd(furthest: 0, totalWords: 0) == false)
    }

    @Test("MarkedDone defaults false and survives re-reads")
    func markedDoneDefaultSurvivesRereads() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        let key = Store.resumeKey(for: document)
        try store.recordPosition(of: document, wordIndex: 2)
        #expect(try storedVersion(store, contentHash: key)?.markedDone == false)

        try store.recordPosition(of: document, wordIndex: 3)
        #expect(try storedVersion(store, contentHash: key)?.markedDone == false)
    }

    @Test("Extractor version lands on the row, default zero")
    func extractorVersionRecorded() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 1)
        #expect(try storedVersion(store, contentHash: Store.resumeKey(for: document))?.extractorVersion == 0)

        var upgraded = makeSampleDocument()
        upgraded.plan.extractorVersion = 7
        upgraded.plan.sourceSHA256 = "new-parser-same-text"
        try store.save(document: upgraded)
        try store.recordPosition(of: upgraded, wordIndex: 1)
        #expect(try storedVersion(store, contentHash: Store.resumeKey(for: upgraded))?.extractorVersion == 7)
    }

    @Test("Resolve keeps the word on the same hash, migrates on a new one")
    func resolveMigratesAcrossVersions() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 5)
        let key = Store.resumeKey(for: document)
        let row = try #require(try storedVersion(store, contentHash: key))

        #expect(store.resolve(row: row, newPlan: document.plan).start == 5)

        var edited = makeSamplePlan()
        edited.blocks[1].text = "The mind wandres, and that is normal."
        edited.blocks[1].spoken = [Sentence(offset: 0, length: edited.blocks[1].text.count, text: edited.blocks[1].text)]
        edited.sourceSHA256 = "new-hash-same-text"
        #expect(store.resolve(row: row, newPlan: edited).start == 0)
    }

    @Test("Same hash with a newer parser falls through to the anchor path")
    func resolveSameHashNewParserReanchors() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 5)
        let key = Store.resumeKey(for: document)
        let row = try #require(try storedVersion(store, contentHash: key))

        #expect(store.resolve(row: row, newPlan: document.plan) == (5, false))

        var resplit = makeSamplePlan()
        resplit.sourceSHA256 = document.plan.sourceSHA256
        resplit.extractorVersion = document.plan.extractorVersion + 1
        let longText = "Completely rewritten filler sentence for the new parse."
        resplit.blocks = (0..<12).map { i in
            Block(id: i, kind: .prose, confidence: 0.9, reason: "p", text: longText,
                  spoken: [Sentence(offset: 0, length: longText.count, text: longText)])
        }
        #expect(store.resolve(row: row, newPlan: resplit) == (0, true))
    }

    @Test("Same hash with a newer parser keeps the word when totals agree")
    func resolveSameHashNewParserKeepsWord() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 5)
        let key = Store.resumeKey(for: document)
        let row = try #require(try storedVersion(store, contentHash: key))

        var rebuilt = document.plan
        rebuilt.extractorVersion = row.extractorVersion + 1
        #expect(store.resolve(row: row, newPlan: rebuilt) == (5, false))
    }

    @Test("Same version keeps the word without anchor proof (branch pin)")
    func resolveSameVersionKeepsWord() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 5)
        let key = Store.resumeKey(for: document)
        let row = try #require(try storedVersion(store, contentHash: key))

        var resplit = makeSamplePlan()
        let first = "Zebra quilt xenon jigsaw vivid orbit"
        let second = "Attention is a practice not repeatedly retold daily"
        resplit.blocks = [
            Block(id: 0, kind: .prose, confidence: 0.9, reason: "p", text: first,
                  spoken: [Sentence(offset: 0, length: first.count, text: first)]),
            Block(id: 1, kind: .prose, confidence: 0.9, reason: "p", text: second,
                  spoken: [Sentence(offset: 0, length: second.count, text: second)]),
        ]
        #expect(resplit.sourceSHA256 == row.contentHash)
        #expect(resplit.extractorVersion == row.extractorVersion)
        #expect(SpokenWordNumbering(plan: resplit).totalWords == row.totalWords)
        #expect(store.resolve(row: row, newPlan: resplit) == (5, false))
    }

    @Test("Same hash with truncated totals re-anchors instead of clamping")
    func resolveSameHashTruncatedReanchors() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 10)
        let key = Store.resumeKey(for: document)
        let row = try #require(try storedVersion(store, contentHash: key))

        var truncated = makeSamplePlan()
        truncated.blocks = [truncated.blocks[0]]
        #expect(truncated.sourceSHA256 == row.contentHash)
        #expect(truncated.extractorVersion == row.extractorVersion)
        #expect(store.resolve(row: row, newPlan: truncated) == (0, true))
    }

    @Test("Same total with a re-split parser re-anchors instead of keeping")
    func resolveSameTotalResplitReanchors() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 5)
        let key = Store.resumeKey(for: document)
        let row = try #require(try storedVersion(store, contentHash: key))

        var resplit = makeSamplePlan()
        resplit.extractorVersion = row.extractorVersion + 1
        let first = "Zebra quilt xenon jigsaw vivid orbit"
        let second = "Attention is a practice not repeatedly retold daily"
        resplit.blocks = [
            Block(id: 0, kind: .prose, confidence: 0.9, reason: "p", text: first,
                  spoken: [Sentence(offset: 0, length: first.count, text: first)]),
            Block(id: 1, kind: .prose, confidence: 0.9, reason: "p", text: second,
                  spoken: [Sentence(offset: 0, length: second.count, text: second)]),
        ]
        #expect(resplit.sourceSHA256 == row.contentHash)
        #expect(SpokenWordNumbering(plan: resplit).totalWords == row.totalWords)
        #expect(store.resolve(row: row, newPlan: resplit) == (6, false))
    }

    @Test("Same total with a moved anchor follows the hit instead of keeping")
    func resolveSameTotalMovedAnchorFollowsHit() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 5)
        let key = Store.resumeKey(for: document)
        let row = try #require(try storedVersion(store, contentHash: key))

        let movedText = "Attention is a practice, not a talent."
        let leadText = "Zebra quilt xenon jigsaw vivid orbit today"
        var moved = makeSamplePlan()
        moved.extractorVersion = row.extractorVersion + 1
        moved.blocks = [
            Block(id: 0, kind: .prose, confidence: 0.9, reason: "p", text: leadText,
                  spoken: [Sentence(offset: 0, length: leadText.count, text: leadText)]),
            Block(id: 1, kind: .prose, confidence: 0.9, reason: "p", text: movedText,
                  spoken: [Sentence(offset: 0, length: movedText.count, text: movedText)]),
        ]
        #expect(moved.sourceSHA256 == row.contentHash)
        #expect(SpokenWordNumbering(plan: moved).totalWords == row.totalWords)
        #expect(store.resolve(row: row, newPlan: moved) == (7, false))
    }

    @Test("Anchorless legacy row keeps the exact word, not the proportion")
    func resolveAnchorlessLegacyKeepsExactWord() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let words = (0..<100).map { "Word\($0)" }
        let blocks = words.enumerated().map { i, w in
            Block(id: i, kind: .prose, confidence: 0.9, reason: "p", text: w + ".",
                  spoken: [Sentence(offset: 0, length: w.count + 1, text: w + ".")])
        }
        var legacyPlan = BlockPlan(source: "legacy", sourceSHA256: "legacy-bytes", blocks: blocks)
        legacyPlan.extractorVersion = 0
        let document = Document(url: URL(string: "https://example.com/legacy"),
                                title: "Legacy", plan: legacyPlan)
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 29)
        let key = Store.resumeKey(for: document)
        var row = try #require(try storedVersion(store, contentHash: key))
        row.anchorHash = ""
        row.anchorHead = ""
        #expect(row.totalWords == 100)

        var rebuilt = legacyPlan
        rebuilt.extractorVersion = 1
        #expect(store.resolve(row: row, newPlan: rebuilt) == (29, false))
    }

    @Test("Same hash with lying stored counts resolves on computed totals")
    func lyingCountsResolveOnComputedTotals() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 5)
        let key = Store.resumeKey(for: document)
        let row = try #require(try storedVersion(store, contentHash: key))

        var lying = document.plan
        lying.spokenWords = -1
        #expect(SpokenWordNumbering(plan: lying).totalWords == row.totalWords)
        #expect(store.resolve(row: row, newPlan: lying) == (5, false))
    }

    @Test("Empty plans start at zero")
    func resolveEmptyPlan() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 5)
        let row = try #require(try storedVersion(store, contentHash: Store.resumeKey(for: document)))

        let empty = BlockPlan(source: "x", sourceSHA256: "y", blocks: [])
        #expect(store.resolve(row: row, newPlan: empty).start == 0)
    }

    @Test("Reached end is not offered again after a re-open at word zero")
    func reachedEndNotOffered() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        let total = SpokenWordNumbering(plan: document.plan).totalWords
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: total - 1)
        try store.recordPosition(of: document, wordIndex: 0)
        let row = try #require(try storedVersion(store, contentHash: Store.resumeKey(for: document)))
        #expect(row.finished == false)
        #expect(row.reachedEnd == true)
        #expect(try store.latestUnfinishedPosition() == nil)

        var otherPlan = makeSamplePlan()
        otherPlan.sourceSHA256 = "other-article"
        let other = Document(url: URL(string: "https://example.com/other"), title: "Other", plan: otherPlan)
        try store.save(document: other)
        try store.recordPosition(of: other, wordIndex: 0)
        #expect(try store.latestUnfinishedPosition()?.contentHash == Store.resumeKey(for: other))
    }

    @Test("An empty plan derives unreached but is never offered")
    func emptyPlanNotOffered() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let empty = Document(
            url: URL(string: "https://example.com/empty"), title: "Empty",
            plan: BlockPlan(source: "x", sourceSHA256: "empty-hash", blocks: []))
        try store.save(document: empty)
        try store.recordPosition(of: empty, wordIndex: 0)
        let key = Store.resumeKey(for: empty)
        let row = try #require(try storedVersion(store, contentHash: key))
        #expect(row.totalWords == 0)
        #expect(row.reachedEnd == false)
        #expect(try store.latestUnfinishedPosition() == nil)
    }

    @Test("Same-hash re-record updates the extractor version")
    func sameHashUpdatesExtractorVersion() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 1)
        let key = Store.resumeKey(for: document)
        #expect(try storedVersion(store, contentHash: key)?.extractorVersion == 0)

        var rebuilt = document
        rebuilt.plan.extractorVersion = 3
        try store.recordPosition(of: rebuilt, wordIndex: 2)
        #expect(try storedVersion(store, contentHash: key)?.extractorVersion == 3)
    }

    @Test("Links ride the position row and survive re-records")
    func linksRoundTrip() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var document = makeSampleDocument()
        document.originalURL = URL(string: "https://short.link/x?utm_source=feed")
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 1)
        let key = Store.resumeKey(for: document)
        let canonical = try #require(try storedVersion(store, contentHash: key)?.url)
        #expect(try storedVersion(store, contentHash: key)?.originalURL?.absoluteString == "https://short.link/x?utm_source=feed")

        var reread = document
        reread.originalURL = nil
        try store.recordPosition(of: reread, wordIndex: 2)
        #expect(try storedVersion(store, contentHash: key)?.originalURL?.absoluteString == "https://short.link/x?utm_source=feed")

        var repasted = document
        repasted.originalURL = URL(string: "https://short.link/y")
        try store.recordPosition(of: repasted, wordIndex: 3)
        #expect(try storedVersion(store, contentHash: key)?.originalURL?.absoluteString == "https://short.link/y")

        var pasted = document
        pasted.url = nil
        try store.recordPosition(of: pasted, wordIndex: 4)
        #expect(try storedVersion(store, contentHash: key)?.url == canonical)
    }

    @Test("Negative stored index clamps to zero on the fast path")
    func negativeIndexClamps() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 1)
        let key = Store.resumeKey(for: document)
        var row = try #require(try storedVersion(store, contentHash: key))
        row.wordIndex = -5
        #expect(store.resolve(row: row, newPlan: document.plan).start == 0)
        #expect(store.resolve(row: row, newPlan: document.plan).rewrote == false)
    }

    @Test("Same hash never reports a rewrite")
    func sameHashNeverRewrites() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 1)
        let key = Store.resumeKey(for: document)
        var row = try #require(try storedVersion(store, contentHash: key))
        row.anchorHash = ""
        row.anchorHead = ""
        var drifted = document.plan
        drifted.blocks = drifted.blocks + drifted.blocks + drifted.blocks
        #expect(SpokenWordNumbering(plan: drifted).totalWords > SpokenWordNumbering(plan: document.plan).totalWords)
        #expect(store.resolve(row: row, newPlan: drifted) == (3, false))
    }

    @Test("Document round-trips the pasted link with no tick yet")
    func documentKeepsOriginalURL() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var document = makeSampleDocument()
        document.originalURL = URL(string: "https://short.link/x?utm_source=feed")
        try store.save(document: document)
        let back = try #require(try store.document(id: document.id))
        #expect(back.originalURL?.absoluteString == "https://short.link/x?utm_source=feed")
        #expect(back.url?.absoluteString == "https://example.com/article")

        var reread = document
        reread.originalURL = nil
        try store.save(document: reread)
        #expect(try store.document(id: document.id)?.originalURL?.absoluteString == "https://short.link/x?utm_source=feed")

        try store.clearDocumentOriginalURL(documentID: document.id)
        #expect(try store.document(id: document.id)?.originalURL == nil)
    }

    @Test("One rescue clear drops the link from both rows")
    func rescueClearDropsBothRows() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var document = makeSampleDocument()
        document.originalURL = URL(string: "https://short.link/x?utm_source=feed")
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 1)
        let key = Store.resumeKey(for: document)

        let recorder = PositionRecorder(store: store)
        recorder.clearRescuedLink(contentHash: key, documentID: document.id)
        recorder.wait()

        #expect(try storedVersion(store, contentHash: key)?.originalURL == nil)
        #expect(try store.document(id: document.id)?.originalURL == nil)
    }

    @Test("Changed-content refetch retires the old row and keeps one row")
    func supersedeOnRefetchKeepsOneRow() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var document = makeSampleDocument()
        document.originalURL = URL(string: "https://short.link/x")
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 3)
        let oldKey = Store.resumeKey(for: document)
        try store.setSaved(entryKey: LibraryIdentity.entryKey(for: document), saved: true)
        let oldRow = try #require(try storedVersion(store, contentHash: oldKey))

        var plan2 = makeSamplePlan()
        plan2.sourceSHA256 = "def"
        let document2 = Document(url: document.url, title: "Sample v2", plan: plan2)
        try store.save(document: document2)
        try store.supersedeOnRefetch(oldRow: oldRow, newDocument: document2, startWord: 1)

        #expect(try storedVersion(store, contentHash: oldKey) == nil)
        #expect(try store.document(id: document.id) == nil)
        let newKey = Store.resumeKey(for: document2)
        let back = try #require(try storedVersion(store, contentHash: newKey))
        #expect(back.wordIndex == 1)
        #expect(back.saved == true)
        #expect(back.title == "Sample v2")
        #expect(back.originalURL?.absoluteString == "https://short.link/x")

        let deletes = try store.syncOplog.entries().filter { $0.op == "document.delete" }
        #expect(deletes.contains { $0.payload.contains(document.id.uuidString) })

        try store.recordPosition(of: document2, wordIndex: 2)
        let sameRow = try #require(try storedVersion(store, contentHash: newKey))
        try store.supersedeOnRefetch(oldRow: sameRow, newDocument: document2, startWord: 0)
        #expect(try storedVersion(store, contentHash: newKey)?.wordIndex == 2)

        var plan4 = makeSamplePlan()
        plan4.sourceSHA256 = "abc"
        let document4 = Document(url: document.url, title: "Sample v4", plan: plan4)
        try store.save(document: document4)
        try store.recordPosition(of: document4, wordIndex: 2)
        let key4 = Store.resumeKey(for: document4)
        try store.setSaved(entryKey: LibraryIdentity.entryKey(for: document4), saved: true)
        try store.releaseCopy(entryKey: LibraryIdentity.entryKey(for: document4))
        #expect(try store.document(id: document4.id) == nil)
        let presentRow = try #require(try storedVersion(store, contentHash: key4))
        #expect(presentRow.saved == true)
        var plan5 = makeSamplePlan()
        plan5.sourceSHA256 = "456"
        let document5 = Document(url: document.url, title: "Sample v5", plan: plan5)
        try store.save(document: document5)
        let deletesBeforeRetire = try store.syncOplog.entries().filter { $0.op == "document.delete" }.count
        try store.supersedeOnRefetch(oldRow: presentRow, newDocument: document5, startWord: 0)
        let key5 = Store.resumeKey(for: document5)
        let seeded = try #require(try storedVersion(store, contentHash: key5))
        #expect(try storedVersion(store, contentHash: key4) == nil)
        #expect(seeded.saved == true)
        #expect(seeded.wordIndex == 0)
        #expect(try store.syncOplog.entries().filter { $0.op == "document.delete" }.count == deletesBeforeRetire)
    }

    @Test("Negative totalWords heals to zero instead of rendering")
    func negativeTotalHeals() throws {
        let row = ReadingPosition(
            entryKey: "paste:x", contentHash: "x", documentID: UUID(), title: "T", wordIndex: 0,
            totalWords: -1, updatedAt: Date(timeIntervalSinceReferenceDate: 0))
        #expect(row.totalWords == 0)
        #expect(row.reachedEnd == false)
    }

    @Test("Sibling lookup finds same-URL rows with a different hash")
    func siblingRowsFindsSameURL() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 1)
        let key = Store.resumeKey(for: document)

        var plan2 = makeSamplePlan()
        plan2.sourceSHA256 = "def"
        let document2 = Document(url: document.url, title: "Sample v2", plan: plan2)
        try store.save(document: document2)
        try store.recordPosition(of: document2, wordIndex: 0)
        let key2 = Store.resumeKey(for: document2)

        let siblings = try store.siblingRows(url: "https://example.com/article", excluding: key)
        #expect(siblings.map(\.contentHash) == [key2])
        #expect(try store.siblingRows(url: "https://example.com/article", excluding: key2).map(\.contentHash) == [key])
        #expect(try store.siblingRows(url: "https://example.com/other", excluding: key).isEmpty)
        #expect(try store.siblingRows(url: "https://example.com/article?utm_source=x#s", excluding: key).map(\.contentHash) == [key2])
    }

    @Test("Sibling lookup never merges on the pasted link alone")
    func siblingIgnoresPastedLinkAlone() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var documentA = makeSampleDocument()
        documentA.originalURL = URL(string: "https://short.link/x")
        try store.save(document: documentA)
        try store.recordPosition(of: documentA, wordIndex: 1)

        var planB = makeSamplePlan()
        planB.sourceSHA256 = "other-bytes"
        let documentB = Document(
            url: URL(string: "https://short.link/x"), title: "Other",
            plan: planB)
        try store.save(document: documentB)
        try store.recordPosition(of: documentB, wordIndex: 0)
        let keyB = Store.resumeKey(for: documentB)

        #expect(try store.siblingRows(url: "https://short.link/x", excluding: keyB).isEmpty)
    }

    @Test("Corrupt flag cannot hide an unreached row from the offer")
    func corruptFinishedHealsOnDecode() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        try store.dbQueue.write { db in
            try LibraryIdentity.upsertEntry(
                db, entryKey: "https://example.com/article", kind: "link",
                title: "Corrupt", saved: false, markedDone: false, originalURL: nil,
                createdAt: 1000, updatedAt: 1000)
            try LibraryIdentity.upsertVersion(
                db, entryKey: "https://example.com/article", contentHash: "corrupt",
                extractorVersion: 1, documentID: UUID().uuidString,
                totalWords: 50, wordIndex: 2, furthest: 2,
                anchorHash: "", anchorHead: "", fetchedAt: 1000, updatedAt: 1000)
        }
        let back = try #require(try storedVersion(store, contentHash: "corrupt"))
        #expect(back.wordIndex == 2)
        #expect(back.furthest == 2)
        #expect(back.finished == false)
        #expect(back.reachedEnd == false)
        #expect(try store.latestUnfinishedPosition()?.contentHash == "corrupt")
    }

    @Test("Explicit furthest cannot overshoot the length")
    func explicitFurthestClamps() {
        let row = ReadingPosition(
            entryKey: "paste:x", contentHash: "x", documentID: UUID(), title: "T",
            wordIndex: 0, totalWords: 50, furthest: 999,
            updatedAt: .now)
        #expect(row.furthest == 49)
        #expect(row.reachedEnd == true)
        let empty = ReadingPosition(
            entryKey: "paste:e", contentHash: "e", documentID: UUID(), title: "E",
            wordIndex: 5, totalWords: 0, furthest: 999,
            updatedAt: .now)
        #expect(empty.furthest == 0)
        #expect(empty.reachedEnd == false)
        let negative = ReadingPosition(
            entryKey: "paste:n", contentHash: "n", documentID: UUID(), title: "N",
            wordIndex: 3, totalWords: 50, furthest: -5,
            updatedAt: .now)
        #expect(negative.furthest == 0)
        let wild = ReadingPosition(
            entryKey: "paste:w", contentHash: "w", documentID: UUID(), title: "W",
            wordIndex: 999, totalWords: 50,
            updatedAt: .now)
        #expect(wild.wordIndex == 49)
        #expect(wild.furthest == 49)
        let before = ReadingPosition(
            entryKey: "paste:b", contentHash: "b", documentID: UUID(), title: "B",
            wordIndex: -3, totalWords: 50,
            updatedAt: .now)
        #expect(before.wordIndex == 0)
        #expect(before.furthest == 0)
    }

    @Test("Same-hash shrink clamps furthest to the new length")
    func sameHashShrinkClampsFurthest() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        let document = makeSampleDocument()
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 8)
        let key = Store.resumeKey(for: document)
        #expect(try storedVersion(store, contentHash: key)?.furthest == 8)

        let shortText = "Hi there friend."
        let shortBlock = Block(
            id: 0, kind: .prose, confidence: 0.9, reason: "p", text: shortText,
            spoken: [Sentence(offset: 0, length: shortText.count, text: shortText)])
        var shortPlan = makeSamplePlan()
        shortPlan.blocks = [shortBlock]
        let shortDoc = Document(url: document.url, title: "Sample", plan: shortPlan)
        #expect(Store.resumeKey(for: shortDoc) == key)
        try store.save(document: shortDoc)
        try store.recordPosition(of: shortDoc, wordIndex: 10)

        let back = try #require(try storedVersion(store, contentHash: key))
        #expect(back.wordIndex == 2)
        #expect(back.furthest == 2)
        #expect(back.reachedEnd == true)
    }

    @Test("Supersede conflict clamps the kept word and bumps the timestamp")
    func supersedeConflictClampsWord() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var oldPlan = makeSamplePlan()
        oldPlan.sourceSHA256 = "oldhash"
        let oldDoc = Document(url: URL(string: "https://example.com/article"), title: "Old", plan: oldPlan)
        try store.save(document: oldDoc)
        try store.recordPosition(of: oldDoc, wordIndex: 1)
        let oldRow = try #require(try storedVersion(store, contentHash: Store.resumeKey(for: oldDoc)))

        var planA = makeSamplePlan()
        planA.sourceSHA256 = "conflict"
        let docA = Document(url: URL(string: "https://example.com/article"), title: "New A", plan: planA)
        try store.save(document: docA)
        let early = Date(timeIntervalSinceReferenceDate: 1000)
        try store.recordPosition(of: docA, wordIndex: 8, at: early)
        let keyB = Store.resumeKey(for: docA)

        let shortText = "Hi there friend."
        let shortBlock = Block(
            id: 0, kind: .prose, confidence: 0.9, reason: "p", text: shortText,
            spoken: [Sentence(offset: 0, length: shortText.count, text: shortText)])
        var planB = makeSamplePlan()
        planB.sourceSHA256 = "conflict"
        planB.blocks = [shortBlock]
        let docB = Document(url: URL(string: "https://example.com/article"), title: "New B", plan: planB)
        try store.save(document: docB)
        let late = Date(timeIntervalSinceReferenceDate: 2000)
        try store.supersedeOnRefetch(oldRow: oldRow, newDocument: docB, startWord: 10, at: late)

        let back = try #require(try storedVersion(store, contentHash: keyB))
        #expect(back.wordIndex == 2)
        #expect(back.finished == true)
        #expect(back.furthest == 2)
        #expect(back.updatedAt == late)
        #expect(back.title == "New B")
    }

    @Test("Empty-hash identical plans keep the word without rewrite")
    func emptyHashIdenticalPlansKeepWord() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var plan = makeSamplePlan()
        plan.sourceSHA256 = ""
        let document = Document(url: URL(string: "https://example.com/article"), title: "Sample", plan: plan)
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 1)
        let key = Store.resumeKey(for: document)
        var row = try #require(try storedVersion(store, contentHash: key))
        row.wordIndex = 1
        #expect(store.resolve(row: row, newPlan: plan) == (0, false))
    }

    @Test("One migration upgrades v6: schema, canonical URLs, and healed rows")
    func migrationUpgradesV6Database() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadLaterStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { removeTemporaryStore(at: dir) }
        let databaseURL = dir.appendingPathComponent("store.sqlite")

        var lying = makeSamplePlan()
        lying.spokenWords = 999
        let lyingJSON = try #require(String(data: try JSONEncoder().encode(lying), encoding: .utf8))
        let live = makeSampleDocument()
        let nilURLDocID = UUID()
        let corruptDocID = UUID()
        let queue = try DatabaseQueue(path: databaseURL.path)
        try makeMigrator().migrate(queue, upTo: "v6_syncoplog")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO document(id, url, title, added_at, plan_json) VALUES (?, ?, ?, ?, ?)
                """, arguments: [
                    live.id.uuidString, "https://Example.COM/article?utm_source=x#frag",
                    "Pre-canonical", 1000.0, lyingJSON,
                ])
            try db.execute(sql: """
                INSERT INTO document(id, url, title, added_at, plan_json) VALUES (?, ?, ?, ?, ?)
                """, arguments: [nilURLDocID.uuidString, nil, "Nil URL", 1000.0, lyingJSON])
            try db.execute(sql: """
                INSERT INTO document(id, url, title, added_at, plan_json) VALUES (?, ?, ?, ?, ?)
                """, arguments: [corruptDocID.uuidString, "https://example.com/corrupt", "Corrupt", 1000.0, "not json"])
            let rows: [(String, String, String, Int, String?, Int)] = [
                ("oldnull", live.id.uuidString, "Old row", 3, nil, 0),
                ("precanonical", live.id.uuidString, "Pre-canonical", 1,
                 "https://Example.COM/article?utm_source=x#frag", 50),
                ("nilurllive", nilURLDocID.uuidString, "Nil URL", 3, nil, 0),
                ("corruptplan", corruptDocID.uuidString, "Corrupt", 3, nil, 9),
                ("oldfinish", live.id.uuidString, "Finished", 13, nil, 0),
            ]
            for row in rows {
                try db.execute(sql: """
                    INSERT INTO reading_position(
                        content_hash, document_id, title, word_index, finished, saved, url, total_words, updated_at)
                    VALUES (?, ?, ?, ?, 0, 0, ?, ?, 1000.0)
                    """, arguments: [row.0, row.1, row.2, row.3, row.4, row.5])
            }
            try db.execute(sql: """
                INSERT INTO reading_position(
                    content_hash, document_id, title, word_index, finished, saved, url, total_words, updated_at)
                VALUES (?, ?, ?, ?, 0, 1, NULL, 14, 1000.0)
                """, arguments: ["released-old", UUID().uuidString, "Released", 3])
        }

        let store = try Store(databaseURL: databaseURL, device: "test-device", telemetry: TelemetryHub())

        let artifacts: [String] = try store.dbQueue.read { db in
            try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_master
                WHERE name IN (
                    'reading_position', 'idx_reading_position_url',
                    'idx_document_sha', 'idx_raw_page_document', 'raw_page')
                ORDER BY name
                """)
        }
        #expect(artifacts == [
            "idx_document_sha", "idx_raw_page_document", "raw_page",
        ])

        let liveSHA: String? = try store.dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT source_sha256 FROM document WHERE id = ?",
                                arguments: [live.id.uuidString])
        }
        let corruptSHA: String? = try store.dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT source_sha256 FROM document WHERE id = ?",
                                arguments: [corruptDocID.uuidString])
        }
        #expect(liveSHA == live.plan.sourceSHA256)
        #expect(corruptSHA == nil)

        #expect(try store.document(id: live.id)?.url?.absoluteString == "https://example.com/article")
        let pre = try #require(try storedVersion(store, contentHash: "precanonical"))
        #expect(pre.url?.absoluteString == "https://example.com/article")
        #expect(pre.originalURL == nil)
        #expect(pre.totalWords == 50)

        let healed = try #require(try storedVersion(store, contentHash: "oldnull"))
        #expect(healed.url?.absoluteString == "https://example.com/article")
        #expect(healed.totalWords == 14)
        #expect(healed.wordIndex == 3)
        #expect(healed.furthest == 3)
        #expect(try store.siblingRows(url: "https://example.com/article", excluding: "other")
            .map(\.contentHash).contains("oldnull"))

        let nilURL = try #require(try storedVersion(store, contentHash: "nilurllive"))
        #expect(nilURL.url == nil)
        #expect(nilURL.totalWords == 14)

        let corrupt = try #require(try storedVersion(store, contentHash: "corruptplan"))
        #expect(corrupt.url?.absoluteString == "https://example.com/corrupt")
        #expect(corrupt.totalWords == 9)

        let finished = try #require(try storedVersion(store, contentHash: "oldfinish"))
        #expect(finished.totalWords == 14)
        #expect(finished.wordIndex == 13)
        #expect(finished.furthest == 13)
        #expect(finished.reachedEnd == true)
        #expect(try store.latestUnfinishedPosition()?.contentHash != "oldfinish")

        let released = try #require(try storedVersion(store, contentHash: "released-old"))
        #expect(released.url == nil)
    }

    @Test("Sibling lookup falls back to the pasted link for URL-less rows")
    func siblingFallsBackToPastedLink() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadLaterStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { removeTemporaryStore(at: dir) }
        let databaseURL = dir.appendingPathComponent("store.sqlite")

        let store = try Store(databaseURL: databaseURL, device: "test-device", telemetry: TelemetryHub())
        try store.dbQueue.write { db in
            try LibraryIdentity.upsertEntry(
                db, entryKey: "https://example.com/article", kind: "link",
                title: "Old row", saved: true, markedDone: false,
                originalURL: "HTTPS://EXAMPLE.COM/article?utm_source=x#frag",
                createdAt: 1000, updatedAt: 1000)
            try LibraryIdentity.upsertVersion(
                db, entryKey: "https://example.com/article", contentHash: "released-old",
                extractorVersion: 0, documentID: UUID().uuidString,
                totalWords: 14, wordIndex: 3, furthest: 3,
                anchorHash: "", anchorHead: "", fetchedAt: 1000, updatedAt: 1000)
        }
        var plan2 = makeSamplePlan()
        plan2.sourceSHA256 = "new-bytes"
        let document2 = Document(
            url: URL(string: "https://example.com/article"), title: "Sample v2",
            plan: plan2)
        try store.save(document: document2)
        try store.recordPosition(of: document2, wordIndex: 0)
        let key2 = Store.resumeKey(for: document2)
        #expect(try store.siblingRows(url: "https://example.com/article", excluding: key2).map(\.contentHash) == ["released-old"])
    }

    @Test("Sibling fallback never selects a live URL-less row")
    func siblingFallbackSkipsLiveNilURLRow() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var liveDoc = makeSampleDocument()
        liveDoc.url = nil
        liveDoc.originalURL = URL(string: "https://example.com/article")
        try store.save(document: liveDoc)
        try store.recordPosition(of: liveDoc, wordIndex: 0)
        let liveRow = try #require(try storedVersion(store, contentHash: Store.resumeKey(for: liveDoc)))
        #expect(liveRow.url == nil)

        var other = makeSamplePlan()
        other.sourceSHA256 = "other-bytes"
        let otherDoc = Document(
            url: URL(string: "https://example.com/article"), title: "Other",
            plan: other)
        try store.save(document: otherDoc)
        try store.recordPosition(of: otherDoc, wordIndex: 0)
        let otherKey = Store.resumeKey(for: otherDoc)
        #expect(try store.siblingRows(url: "https://example.com/article", excluding: otherKey).isEmpty)
    }

    @Test("Clearing the original leaves the canonical URL for refetch")
    func clearOriginalURLKeepsCanonical() throws {
        let (store, dir) = try makeTemporaryStore()
        defer { removeTemporaryStore(at: dir) }

        var document = makeSampleDocument()
        document.originalURL = URL(string: "https://short.link/x")
        try store.save(document: document)
        try store.recordPosition(of: document, wordIndex: 1)
        let key = Store.resumeKey(for: document)

        try store.clearOriginalURL(contentHash: key)
        let back = try #require(try storedVersion(store, contentHash: key))
        #expect(back.originalURL == nil)
        #expect(back.url != nil)
    }

    @Test("The upgrade backfills the source hash used by hash-scoped deletes")
    func migrationBackfillsSourceHash() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadLaterStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { removeTemporaryStore(at: dir) }
        let databaseURL = dir.appendingPathComponent("store.sqlite")

        let first = makeSampleDocument()
        let planJSON = try #require(String(data: try JSONEncoder().encode(first.plan), encoding: .utf8))
        let queue = try DatabaseQueue(path: databaseURL.path)
        try makeMigrator().migrate(queue, upTo: "v6_syncoplog")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO document(id, url, title, added_at, plan_json) VALUES (?, ?, ?, ?, ?)
                """, arguments: [
                    first.id.uuidString, first.url?.absoluteString, first.title,
                    1000.0, planJSON,
                ])
        }

        let store = try Store(databaseURL: databaseURL, device: "test-device", telemetry: TelemetryHub())
        let second = makeSampleDocument()
        try store.save(document: second)
        let page = RawPage(html: "<p>x</p>", status: 200, finalURL: URL(string: "https://example.com/a")!)
        try store.saveRawPage(page, for: first)
        let key = Store.resumeKey(for: first)

        try store.deleteDocument(id: first.id)
        #expect(try store.rawPage(contentHash: key) != nil)

        try store.deleteDocument(id: second.id)
        #expect(try store.rawPage(contentHash: key) == nil)
    }
}
