import Foundation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

/// A notice the reader shows after an open that changed the stored place, or
/// failed to keep the article. The model owns the wording; this type only names
/// the case.
enum OpenNotice: Equatable, Sendable {
    case noStore
    case libraryRowLost
    case articleUpdated
    case readFailed
    case refreshFailed
}

/// A library or document action failure. `.reported` carries a message the
/// ingest path already wrote; every other case is named here and worded by the
/// model.
enum LibraryActionError: Sendable {
    case noStore
    case openFailed
    case needsLink
    case saveFailed
    case markFailed
    case refreshFailed
    case forgetFailed
    case readFailed
    case reported(String)
}

/// The result of a library read: the rows, and the first failure if the read
/// threw.
struct LibraryUpdate: Sendable {
    var rows: [ReadingPosition]?
    var error: LibraryActionError?
}

/// The result of an open. `session` is the new document, or nil when the path
/// failed before an article could open. `library` is set when a refresh ran.
struct OpenOutcome {
    var session: ReaderSession?
    var startWord: Int?
    var source: EntrySource
    var notice: OpenNotice?
    var error: LibraryActionError?
    var library: LibraryUpdate
    /// The row work that lands after this outcome returned: the save's
    /// outcome, sibling absorb, the list read. Nil when the open enqueued no
    /// save. Await it to test the late path; ignore it to let the model
    /// observe it.
    var late: Task<OpenRowResult, Never>?

    var opened: Bool { session != nil }
}

/// The result that lands after an open returned: the save's outcome and the
/// row work behind it (absorbing released siblings, retiring a re-fetched
/// row). The model applies it only while that document is still open, so a
/// late attempt cannot name a newer reader.
struct OpenRowResult: Sendable {
    var documentID: UUID
    var notice: OpenNotice?
    var error: LibraryActionError?
    /// A list read taken after the row work, so no main-thread read waits
    /// behind the save.
    var library: LibraryUpdate?
}

/// Owns the store, the recorder, and every path that opens or closes a
/// document. It imports no SwiftUI and writes no user-facing string: failures
/// come back as `OpenNotice` or `LibraryActionError`, and `AppModel` words
/// them. The recorder-drain-before-delete rule lives here once, so
/// `releaseCopy` and `forget` cannot drift apart.
@MainActor
final class DocumentController {
    private let speech: SpeechController
    private let packs: any CapabilityPacks
    private let connectivity: Connectivity
    private let telemetry: TelemetryHub
    private let speedStore: SpeedStore
    private let lookup: PackLookupProvider
    private let store: ReadLaterStore.Store?
    private let recorder: ReadLaterStore.PositionRecorder?

    /// Bumped by every `open`; a completion from an earlier attempt drops.
    private var openSequence = 0

    init(
        packs: any CapabilityPacks,
        connectivity: Connectivity,
        telemetry: TelemetryHub,
        speedStore: SpeedStore,
        speech: SpeechController,
        store: ReadLaterStore.Store?
    ) {
        self.packs = packs
        self.connectivity = connectivity
        self.telemetry = telemetry
        self.speedStore = speedStore
        let systemLookup: any LookupProvider
        #if (os(macOS) || os(iOS)) && (DEBUG || DEVELOPER)
        // A snapshot capture must not depend on the host dictionary: a cold
        // dictionary can outlast the readiness wait, and a machine whose
        // dictionary knows the tapped word would capture a different state.
        systemLookup = SnapshotHarness.isEnabled ? SnapshotSystemLookup() : AppleDictionaryLookup()
        #else
        systemLookup = AppleDictionaryLookup()
        #endif
        self.lookup = PackLookupProvider(packs: packs, system: systemLookup)
        self.speech = speech
        self.store = store
        self.recorder = store.map { ReadLaterStore.PositionRecorder(store: $0) }
    }

    // MARK: - Document lifecycle

    func open(
        _ document: ReadLaterCore.Document,
        startWord: Int? = nil,
        source: EntrySource,
        page: FetchedPage? = nil,
        absorb row: ReadingPosition? = nil,
        current: ReaderSession?
    ) -> OpenOutcome {
        openSequence += 1
        telemetry.beginInteraction(TelemetryName.readerOpen)
        let sequence = openSequence
        // Ordering, not durability: the queue keeps the previous session's
        // place behind its save, and this open's work lands after both.
        // Draining here would wait for the previous save on main and bring
        // back the stall #56 removes.
        flushPosition(session: current, wait: false)
        current?.stop()
        // A successful open re-lists, so a stale sheet message from an
        // earlier action is replaced; failures below set their own.
        // (openFromLibrary clears in the model; Entry opens land here.)
        // Cross-attempt trade-off, documented: a background task that named
        // its failure just before this open loses it to the clear, and this
        // open's own failures set fresh after. Within one attempt
        // first-failure-wins still holds; across attempts the latest action
        // wins, since its list is what the sheet will show.
        var notice: OpenNotice?
        var late: Task<OpenRowResult, Never>?
        // The save runs on the writer queue: the plan encode and the SQLite
        // write never block the open, so the reader opens without waiting
        // for the row (M8). FIFO on that queue puts the session's first
        // position tick behind this save, so the place always finds its row.
        if store == nil {
            // No library on this device: the reader still opens, but no
            // place is kept. Told in the reader, where it is seen.
            notice = .noStore
        } else if let recorder {
            late = Task { @MainActor [weak self] in
                let saved = await recorder.saveDocument(document)
                guard let self else {
                    return OpenRowResult(
                        documentID: document.id, notice: nil, error: nil, library: nil)
                }
                return self.openRowWork(
                    sequence: sequence, document: document, saved: saved,
                    absorb: row, startWord: startWord ?? 0)
            }
        } else {
            // Store without a recorder is not a real configuration, but the
            // row would vanish in silence; name it like a failed save.
            notice = .libraryRowLost
        }
        // The bytes this plan was read from, for a future re-plan on a
        // parser change. Best-effort on the recorder's background queue:
        // a zlib pass plus a write never blocks the open path (M8).
        if let page {
            recorder?.persistRawPage(
                RawPage(html: page.html, status: page.status, finalURL: page.url),
                for: document)
        }
        // The library read is needed twice: the outcome lists it, and the
        // session seeds its human finished state from the same row, so a
        // reopened article shows Undo exactly when the checkmark does. Match
        // by entry key, not document id: a new version of a marked article
        // must still open with its mark.
        let library = librarySnapshot()
        let key = ReadLaterStore.Store.entryKey(for: document)
        let row = library.rows?.first { $0.entryKey == key }
        let seed = ReaderSeed(
            document: document, savedWordIndex: startWord,
            entryKey: row?.entryKey ?? "", markedDone: row?.markedDone ?? false)
        let next = ReaderSession(
            seed: seed, speech: speech, lookupProvider: lookup, packs: packs,
            connectivity: connectivity, telemetry: telemetry, speedStore: speedStore)
        next.onProgress = { [weak self, weak next] index, source in
            guard let self, let next else { return }
            self.recordPosition(session: next, index: index, source: source)
        }
        next.warmUp()
        telemetry.record(TelemetryName.articleReady, fields: [
            "title": document.title,
            "words": String(document.plan.spokenWords),
        ])
        // No list read here: it would sit behind the save enqueued above.
        // The late task sends the list after the row lands.
        return OpenOutcome(
            session: next, startWord: startWord, source: source,
            notice: notice, error: nil, library: LibraryUpdate(rows: nil, error: nil),
            late: late)
    }

    /// Lands the open's save outcome on main, after the writer queue wrote
    /// the row. The reader still opens when the save failed: the failure is
    /// the library row, not the article, and it is named in the reader, not
    /// hidden (the identity PR's semantics). A stale attempt drops on the
    /// sequence check, so a reopened document does not inherit it. Absorb
    /// runs here too, not on the open: it reads the store, and behind the
    /// pending save that read would stall the transition. Absorb is skipped
    /// when the save failed: with no document row its supersede would seed
    /// a place against nothing, and the next open heals the siblings.
    private func openRowWork(
        sequence: Int, document: ReadLaterCore.Document, saved: Bool,
        absorb row: ReadingPosition?, startWord: Int
    ) -> OpenRowResult {
        var result = OpenRowResult(documentID: document.id, notice: nil, error: nil, library: nil)
        guard sequence == openSequence else { return result }
        if saved {
            if let row,
               let notice = absorbReleasedSiblings(
                   document: document, row: row, startWord: startWord) {
                result.notice = notice
                result.error = notice == .refreshFailed ? .refreshFailed : .readFailed
            }
        } else {
            result.notice = .libraryRowLost
        }
        result.library = librarySnapshot()
        return result
    }

    func close(current: ReaderSession?) -> LibraryUpdate {
        flushPosition(session: current)
        current?.stop()
        // Fresh list on exit: the model clears the stale message, and this
        // read's failure sets the new one.
        let library = librarySnapshot()
        telemetry.endRunIfActive(outcome: "closed")
        return library
    }

    /// Opens the newest saved place, if any. The resume offer is gone, so
    /// the debug autoplay and any future caller re-enter through the same
    /// door the library uses: latest row, resolved start. Routes through
    /// `store.resolve` like `openAtPlace`, so a parser re-split surfaces
    /// the "article updated" note instead of a blind clamp. A corrupt place
    /// row names `readFailed`; a missing document (released by design)
    /// skips silently, while a corrupt plan or disk failure names
    /// `readFailed` like the row fetch above.
    func openLatestSavedPlace(current: ReaderSession?) async -> OpenOutcome {
        guard let store else { return noOpen() }
        let saved: ReadingPosition
        do {
            guard let row = try store.latestUnfinishedPosition() else { return noOpen() }
            saved = row
        } catch {
            return failed(.readFailed)
        }
        let document: ReadLaterCore.Document?
        do {
            document = try store.document(id: saved.documentID)
        } catch {
            return failed(.readFailed)
        }
        guard let document else {
            // Released rows survive by design; the library path opens (and
            // names failures for) anything still present. Silent skip: the
            // next launch re-reads.
            return noOpen()
        }
        let reopened = await reopenedDocument(document)
        let resolved = store.resolve(row: saved, newPlan: reopened.plan)
        var outcome = open(
            reopened, startWord: resolved.start, source: .library, current: current)
        // Set after open: open() clears the notice, and the note is
        // informational, so a pre-existing failure would outrank it — but
        // this entry point names no failures, hence the plain nil guard.
        if resolved.rewrote, outcome.notice == nil {
            outcome.notice = .articleUpdated
        }
        return outcome
    }

    // MARK: - Library

    /// Reads the browse list again. Called on launch, open, close and after
    /// every library action, so the list never shows a stale row. Runs on
    /// main (dbQueue.read blocks the caller): accepted under the same M8
    /// exception as the deletes — a rare, user-initiated read whose result
    /// the sheet needs synchronously.
    func librarySnapshot() -> LibraryUpdate {
        guard let store else {
            return LibraryUpdate(rows: [], error: nil)
        }
        do {
            return LibraryUpdate(rows: try store.recentPositions(), error: nil)
        } catch {
            return LibraryUpdate(rows: [], error: .readFailed)
        }
    }

    /// Opens a library row. The stored plan is the normal path; only an older
    /// parser re-plans the saved page bytes first. After a release the plan is
    /// gone, so the page is fetched and read again from its last known URL,
    /// then opened at the same place. The outcome's `opened` flag is what the
    /// library sheet uses to close itself.
    func openFromLibrary(_ row: ReadingPosition, current: ReaderSession?) async -> OpenOutcome {
        guard let store else {
            // Unconditional: nothing in-attempt yet (the nil below runs only
            // on the happy path). Mid-attempt sites use if-nil instead, so a
            // sibling-loop failure stands; see the refetch supersede guard.
            return failed(.noStore)
        }
        do {
            if let document = try store.document(id: row.documentID) {
                let reopened = await reopenedDocument(document)
                return openAtPlace(reopened, row: row, current: current)
            }
        } catch {
            return failed(.openFailed)
        }
        // The row outlives a release, so its URL is the way back. The pasted
        // link goes first: the canonical URL may have stripped a key the
        // site needs.
        guard let url = row.originalURL ?? row.url else {
            return failed(.needsLink)
        }
        return await refetchAndOpen(row, url: url, current: current)
    }

    func setSaved(_ row: ReadingPosition, saved: Bool) -> LibraryUpdate {
        guard let store else {
            return LibraryUpdate(rows: nil, error: .noStore)
        }
        var failure: LibraryActionError?
        do {
            try store.setSaved(entryKey: row.entryKey, saved: saved)
        } catch {
            failure = .saveFailed
        }
        let library = librarySnapshot()
        return LibraryUpdate(rows: library.rows, error: failure ?? library.error)
    }

    /// Writes the human finished mark and records the mark or undo event.
    /// A mark stores its timestamp on the entry; an undo clears the flag and
    /// the timestamp together, so the pair never disagrees. The library list
    /// refreshes here, so the checkmark follows without a relaunch. Local
    /// only: no sync row, like the rest of the place.
    func setMarkedFinished(
        session: ReaderSession, marked: Bool, at date: Date = .now
    ) -> (applied: Bool, library: LibraryUpdate) {
        guard let store else {
            return (false, LibraryUpdate(rows: nil, error: .noStore))
        }
        // An empty key means the open could not read its entry. The library
        // lists entries now, so there is no second handle to guess a mark
        // from: fail rather than mark some other row.
        guard !session.entryKey.isEmpty else {
            return (false, LibraryUpdate(rows: nil, error: .markFailed))
        }
        var failure: LibraryActionError?
        do {
            try store.setMarkedDone(
                entryKey: session.entryKey, markedDone: marked, at: date)
        } catch {
            failure = .markFailed
        }
        if failure == nil {
            // The row timestamp, not the event clock: a mark and its event
            // name the same instant. An undo has no stamp to carry.
            telemetry.record(
                marked ? TelemetryName.finishedMark : TelemetryName.finishedUndo,
                fields: ["marked_at": marked ? date.formatted(.iso8601) : ""])
        }
        let library = librarySnapshot()
        return (failure == nil, LibraryUpdate(rows: library.rows, error: failure ?? library.error))
    }

    func releaseCopy(_ row: ReadingPosition) -> LibraryUpdate {
        guard let store else {
            return LibraryUpdate(rows: nil, error: .noStore)
        }
        // Drain the recorder queue first: a tick enqueued just before this
        // call must land before the delete, or it resurrects the row after.
        // A main-thread drain plus a main-thread delete, against the M8
        // no-block rule: accepted because deletes are rare, user-initiated,
        // and correctness (no resurrect) outranks the stall.
        recorder?.wait()
        var failure: LibraryActionError?
        do {
            try store.releaseCopy(entryKey: row.entryKey)
        } catch {
            failure = .refreshFailed
        }
        let library = librarySnapshot()
        return LibraryUpdate(rows: library.rows, error: failure ?? library.error)
    }

    func forget(_ row: ReadingPosition) -> LibraryUpdate {
        guard let store else {
            return LibraryUpdate(rows: nil, error: .noStore)
        }
        // Same drain as releaseCopy: no enqueued tick may land after this.
        // Same M8 exception: rare user action, correctness first.
        // The delete itself also runs on main (dbQueue.write blocks the
        // caller); same exception, same reason.
        recorder?.wait()
        var failure: LibraryActionError?
        do {
            try store.forget(entryKey: row.entryKey)
        } catch {
            failure = .forgetFailed
        }
        let library = librarySnapshot()
        return LibraryUpdate(rows: library.rows, error: failure ?? library.error)
    }

    /// A stored document with a current parser is returned untouched. An older
    /// parser re-plans from the saved page bytes only: no network fetch runs.
    /// The old plan stays on disk until `open` saves the validated result, so
    /// a failed extraction, a missing page or a hash mismatch keeps the
    /// article readable from the plan the reader already has.
    private func reopenedDocument(_ document: ReadLaterCore.Document) async -> ReadLaterCore.Document {
        guard document.plan.extractorVersion < BlockPlan.currentExtractorVersion,
              let store,
              let page = try? store.rawPage(
                contentHash: ReadLaterStore.Store.resumeKey(for: document))
        else {
            return document
        }
        return await LibraryReopen.document(
            document,
            page: FetchedPage(html: page.html, status: page.status, url: page.finalURL),
            telemetry: telemetry)
    }

    private func openAtPlace(
        _ document: ReadLaterCore.Document,
        row: ReadingPosition,
        page: FetchedPage? = nil,
        current: ReaderSession?
    ) -> OpenOutcome {
        let resolved = store?.resolve(row: row, newPlan: document.plan)
        // Total only for the no-store fallback: resolve already computed it
        // for the normal path, so a second plan walk here would be the third
        // of the open (resolve builds one field, not two, since round-50).
        let start: Int
        if let resolved {
            start = resolved.start
        } else {
            let total = SpokenWordNumbering(plan: document.plan).totalWords
            start = min(max(row.wordIndex, 0), max(total - 1, 0))
        }
        var outcome = open(
            document, startWord: start, source: .library, page: page, absorb: row, current: current)
        // Set after open: open() clears the notice, and a failed save
        // (row loss) outranks the rewrite note. Sibling absorb and its
        // failures land in `openRowWork`, after the save wrote the row.
        if resolved?.rewrote == true, outcome.notice == nil {
            outcome.notice = .articleUpdated
        }
        return outcome
    }

    /// Absorbs released siblings of the article just opened: same URL, bytes
    /// gone, so the row's only value is the saved flag it carries. Present
    /// siblings are live entries the user can still open — never touched.
    /// One small read per open plus rare writes. A retire that threw leaves
    /// a missing-document sibling behind; the next tick seeds a second row
    /// and the library shows two until something retires the stale one, so
    /// this heals on the next open.
    ///
    /// Returns the first failure, so the model names it on both surfaces:
    /// the sheet line is invisible until the sheet closes, and the failure
    /// outranks the informational rewrite note. A nil return means every
    /// sibling either absorbed or needed no action.
    @discardableResult
    private func absorbReleasedSiblings(
        document: ReadLaterCore.Document, row: ReadingPosition, startWord: Int
    ) -> OpenNotice? {
        guard let urlString = document.url?.absoluteString, let store else { return nil }
        let key = ReadLaterStore.Store.resumeKey(for: document)
        // A corrupt position row (bad UUID, undecodable) throws out of the
        // sibling lookup itself: name it like a corrupt document instead of
        // skipping in silence.
        let siblings: [ReadingPosition]
        do {
            siblings = try store.siblingRows(url: urlString, excluding: key)
        } catch {
            return .readFailed
        }
        var failure: OpenNotice?
        for sibling in siblings {
            // The refetch supersede retires `row` itself: absorbing it here
            // too would seed the new row twice (converges via the merge, but
            // costs a second write). The other caller of `openAtPlace`
            // passes a row whose hash already equals the new key, so it is
            // never a sibling and the skip never fires there.
            guard sibling.contentHash != row.contentHash else { continue }
            // A corrupt plan decodes to a throw, not a nil: never absorb it
            // (its history is not known-gone), and name the failure instead
            // of healing past it.
            let siblingDoc: ReadLaterCore.Document?
            do {
                siblingDoc = try store.document(id: sibling.documentID)
            } catch {
                if failure == nil { failure = .readFailed }
                continue
            }
            guard siblingDoc == nil else { continue }
            do {
                try store.supersedeOnRefetch(
                    oldRow: sibling, newDocument: document, startWord: startWord)
            } catch {
                // A real write failure (not a missing row): the stale
                // duplicate stays until the next open heals it. Other
                // siblings may still absorb.
                if failure == nil { failure = .refreshFailed }
                continue
            }
        }
        return failure
    }

    private func refetchAndOpen(
        _ row: ReadingPosition,
        url: URL,
        current: ReaderSession?
    ) async -> OpenOutcome {
        switch await ArticleIngress.fetch(url.absoluteString, telemetry: telemetry) {
        case .failure(let error):
            // An expired short link fails while the canonical URL still
            // works. One retry on the canonical URL, then the message.
            // Normalized like the rescue below: a case/port/fragment
            // variant of the canonical URL is the same resource, not a
            // reason to fetch twice.
            if let canonical = row.url,
               ArticleIngress.originalForRefetch(request: url, canonical: canonical) != nil {
                return await refetchAndOpen(row, url: canonical, current: current)
            }
            // First failure wins, like every other sheet message.
            return failed(.reported(error.message))
        case .success(let page):
            switch await Ingest.document(
                from: page,
                original: ArticleIngress.originalForRefetch(request: url, canonical: row.url),
                telemetry: telemetry
            ) {
            case .failure(let error):
                return failed(.reported(error.message))
            case .success(let document):
                var outcome = openAtPlace(document, row: row, page: page, current: current)
                // The open bumped the sequence; the retire below names it so
                // a newer open drops the late report.
                let sequence = openSequence
                // Changed bytes mint a new id and hash: retire the old row
                // so the library keeps one row per article. Enqueued behind
                // the open's save on the writer queue, so the transaction
                // sees the new row and the caller never waits for either
                // write. The seeded row carries the old link; a rescue still
                // in flight retargets below.
                var clearHash = row.contentHash
                var clearDoc = row.documentID
                if ReadLaterStore.Store.resumeKey(for: document) != row.contentHash {
                    guard let recorder else {
                        // First failure wins, like every other sheet message.
                        if outcome.error == nil {
                            outcome.error = .noStore
                        }
                        return outcome
                    }
                    // A failed supersede rolls back: no row seeded, old row
                    // intact with its bytes already gone (that is why this
                    // refetched). The next tick seeds the new row; the next
                    // open heals either way: the new row absorbs its
                    // document-less sibling, the old row refetches and
                    // retires again (see `openAtPlace`). Named through the
                    // late task; the save's result keeps first place.
                    let openLate = outcome.late
                    let startWord = outcome.startWord ?? 0
                    let retireLate = Task { @MainActor [weak self] in
                        let retired = await recorder.retireOnRefetch(
                            oldRow: row, newDocument: document, startWord: startWord)
                        guard let self else {
                            return OpenRowResult(
                                documentID: document.id, notice: nil, error: nil, library: nil)
                        }
                        return self.refetchRowResult(
                            sequence: sequence, document: document, retired: retired)
                    }
                    outcome.late = Task { @MainActor in
                        let openResult = await openLate?.value
                        let retireResult = await retireLate.value
                        guard let openResult else { return retireResult }
                        return Self.merge(openResult, retireResult)
                    }
                    clearHash = ReadLaterStore.Store.resumeKey(for: document)
                    clearDoc = document.id
                }
                // The canonical fallback rescued a dead pasted link: drop it
                // from both rows so later opens fetch once, from the
                // canonical URL. After `openAtPlace`: `open()` flushes the
                // old session (a tick carrying the dead link) and re-saves
                // the document (nil original keeps the old link via
                // COALESCE) — clears enqueued before either would lose to
                // them. Enqueued behind everything on the same serial queue,
                // so no drain blocks this path; new-session ticks carry nil
                // and keep the cleared NULL. A failed clear only costs a
                // double fetch: the next fallback retries. The request is
                // compared normalized, so case/port/fragment variants of
                // the pasted link still read as the link itself.
                if let original = row.originalURL,
                   ArticleIngress.originalForRefetch(request: url, canonical: original) != nil {
                    // One block clears both rows: split enqueues could leave
                    // the document row holding the dead link, and the next
                    // open would tick it back into the position row.
                    // Retargeted above when a supersede seeded a new row.
                    recorder?.clearRescuedLink(contentHash: clearHash, documentID: clearDoc)
                    if clearHash != row.contentHash {
                        // The supersede above may fail and leave the old row
                        // holding the dead link. Clearing it too costs one
                        // no-op write on success (the row is gone) and saves
                        // the extra fetch on failure.
                        recorder?.clearRescuedLink(
                            contentHash: row.contentHash, documentID: row.documentID)
                    }
                }
                return outcome
            }
        }
    }

    /// The refetch retire's late result. The session already holds the new
    /// bytes: a failed retire is the stale row, not the article. A newer
    /// open drops the report on the sequence check; otherwise the failure
    /// names both surfaces and the list re-reads either way.
    private func refetchRowResult(
        sequence: Int, document: ReadLaterCore.Document, retired: Bool
    ) -> OpenRowResult {
        var result = OpenRowResult(documentID: document.id, notice: nil, error: nil, library: nil)
        guard sequence == openSequence else { return result }
        if !retired {
            result.notice = .refreshFailed
            result.error = .refreshFailed
        }
        result.library = librarySnapshot()
        return result
    }

    /// First failure wins across the two late steps of a re-fetch, like the
    /// old inline loop: the save/absorb result stands, the retire fills the
    /// gaps. The retire's list read is the later one, so it wins whole.
    private static func merge(_ first: OpenRowResult, _ second: OpenRowResult) -> OpenRowResult {
        var merged = first
        if let notice = second.notice,
           merged.notice == nil || merged.notice == .articleUpdated {
            merged.notice = notice
        }
        if merged.error == nil {
            merged.error = second.error
        }
        if let library = second.library {
            merged.library = library
        }
        return merged
    }

    // MARK: - Place

    /// Writes the current place now. Called on pause-adjacent transitions the
    /// throttle might miss: close, background, and anywhere the app can die.
    /// The drain blocks the caller (main on close/background): accepted,
    /// because losing the place outranks the stall, and the record itself
    /// sits behind the open's save on one queue, so the saved place always
    /// names an existing document row. `wait: false` is for `open`, which
    /// needs the order, not the durability: a drain there would wait for the
    /// previous open's save on main.
    func flushPosition(session: ReaderSession?, wait: Bool = true) {
        guard let session, let recorder, session.progress.totalWords > 0 else { return }
        recorder.record(
            document: session.document, wordIndex: session.progress.wordIndex, source: "flush")
        if wait { recorder.wait() }
    }

    private func recordPosition(session: ReaderSession, index: Int, source: String) {
        guard let recorder else { return }
        recorder.record(document: session.document, wordIndex: index, source: source)
    }

    private func noOpen() -> OpenOutcome {
        OpenOutcome(
            session: nil, startWord: nil, source: .library,
            notice: nil, error: nil, library: LibraryUpdate(rows: nil, error: nil),
            late: nil)
    }

    private func failed(_ error: LibraryActionError) -> OpenOutcome {
        OpenOutcome(
            session: nil, startWord: nil, source: .library,
            notice: nil, error: error, library: LibraryUpdate(rows: nil, error: nil),
            late: nil)
    }
}
