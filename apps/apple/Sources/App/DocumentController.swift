import Foundation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

/// A notice the reader shows after an open that changed the stored place, or
/// failed to keep the article. The model owns the wording; this type only names
/// the case.
enum OpenNotice: Equatable {
    case noStore
    case libraryRowLost
    case articleUpdated
    case readFailed
    case refreshFailed
}

/// A library or document action failure. `.reported` carries a message the
/// ingest path already wrote; every other case is named here and worded by the
/// model.
enum LibraryActionError {
    case noStore
    case openFailed
    case needsLink
    case saveFailed
    case refreshFailed
    case forgetFailed
    case readFailed
    case reported(String)
}

/// The result of a library read: the rows, and the first failure if the read
/// threw.
struct LibraryUpdate {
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

    var opened: Bool { session != nil }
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
        self.lookup = PackLookupProvider(packs: packs, apple: AppleDictionaryLookup())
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
        current: ReaderSession?
    ) -> OpenOutcome {
        flushPosition(session: current)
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
        // The save runs on main (dbQueue.write blocks the caller): accepted
        // under the same M8 exception as the deletes — one user-initiated
        // write per open, and the session needs the row to exist now.
        if store == nil {
            // No library on this device: the reader still opens, but no
            // place is kept. Told in the reader, where it is seen.
            notice = .noStore
        } else {
            do {
                try store?.save(document: document)
            } catch {
                // The reader still opens: the failure is the library row, not
                // the article. Told in the reader, where it is seen; the
                // library sheet is already closing.
                notice = .libraryRowLost
            }
        }
        // The bytes this plan was read from, for a future re-plan on a
        // parser change. Best-effort on the recorder's background queue:
        // a zlib pass plus a write never blocks the open path (M8).
        if let page {
            recorder?.persistRawPage(
                RawPage(html: page.html, status: page.status, finalURL: page.url),
                for: document)
        }
        let seed = ReaderSeed(document: document, savedWordIndex: startWord)
        let next = ReaderSession(
            seed: seed, speech: speech, lookupProvider: lookup, packs: packs,
            connectivity: connectivity, telemetry: telemetry, speedStore: speedStore)
        next.onProgress = { [weak self, weak next] index, source in
            guard let self, let next else { return }
            self.recordPosition(session: next, index: index, source: source)
        }
        next.warmUp()
        let library = librarySnapshot()
        telemetry.record(TelemetryName.articleReady, fields: [
            "title": document.title,
            "words": String(document.plan.spokenWords),
        ])
        return OpenOutcome(
            session: next, startWord: startWord, source: source,
            notice: notice, error: library.error, library: library)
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
            if row.entryKey.isEmpty {
                try store.setSaved(contentHash: row.contentHash, saved: saved)
            } else {
                try store.setSaved(entryKey: row.entryKey, saved: saved)
            }
        } catch {
            failure = .saveFailed
        }
        let library = librarySnapshot()
        return LibraryUpdate(rows: library.rows, error: failure ?? library.error)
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
            if row.entryKey.isEmpty {
                try store.releaseCopy(documentID: row.documentID)
            } else {
                try store.releaseCopy(entryKey: row.entryKey)
            }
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
            if row.entryKey.isEmpty {
                try store.forget(contentHash: row.contentHash, documentID: row.documentID)
            } else {
                try store.forget(entryKey: row.entryKey)
            }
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
            document, startWord: start, source: .library, page: page, current: current)
        // Set after open: open() clears the notice, and a failed save
        // (row loss) outranks the rewrite note.
        if resolved?.rewrote == true, outcome.notice == nil {
            outcome.notice = .articleUpdated
        }
        // A retire that threw leaves a missing-document sibling behind; the
        // next tick seeds a second row and the library shows two until
        // something retires the stale one. Absorb it now: same URL, bytes
        // gone, so its only value is the saved flag it carries. Present
        // siblings are live entries the user can still open — never touched.
        // One small read per open plus rare writes, under the same M8
        // exception as the save above. Libraries with released pre-v5 rows
        // pay a COUNT plus the widened scan, still gated to those rows.
        if let urlString = document.url?.absoluteString, let store {
            let key = ReadLaterStore.Store.resumeKey(for: document)
            // A corrupt position row (bad UUID, undecodable) throws out of
            // the sibling lookup itself: name it like a corrupt document
            // below instead of skipping in silence.
            let siblings: [ReadingPosition]
            do {
                siblings = try store.siblingRows(url: urlString, excluding: key)
            } catch {
                // The reader is open (open() already ran): the sheet line
                // is invisible until it closes, so name it on both surfaces
                // like the refetch supersede failure below. Failures outrank
                // the informational rewrite note but the first one wins.
                if outcome.error == nil {
                    outcome.error = .readFailed
                }
                if outcome.notice == nil || outcome.notice == .articleUpdated {
                    outcome.notice = .readFailed
                }
                return outcome
            }
            var absorbed = false
            for sibling in siblings {
                // The refetch supersede below retires `row` itself: absorbing
                // it here too would seed the new row twice (converges via the
                // merge, but costs a second write). The only other caller of
                // `openAtPlace` passes a row whose hash already equals the new
                // key, so it is never a sibling and the skip never fires
                // there.
                guard sibling.contentHash != row.contentHash else { continue }
                // A corrupt plan decodes to a throw, not a nil: never
                // absorb it (its history is not known-gone), and name
                // the failure instead of healing past it.
                let siblingDoc: ReadLaterCore.Document?
                do {
                    siblingDoc = try store.document(id: sibling.documentID)
                } catch {
                    if outcome.error == nil {
                        outcome.error = .readFailed
                    }
                    if outcome.notice == nil || outcome.notice == .articleUpdated {
                        outcome.notice = .readFailed
                    }
                    continue
                }
                guard siblingDoc == nil else { continue }
                do {
                    try store.supersedeOnRefetch(
                        oldRow: sibling, newDocument: document, startWord: start)
                    absorbed = true
                } catch {
                    // A real write failure (not a missing row): the stale
                    // duplicate stays until the next open heals it. Name it
                    // on both surfaces; other siblings may still absorb.
                    if outcome.error == nil {
                        outcome.error = .refreshFailed
                    }
                    if outcome.notice == nil || outcome.notice == .articleUpdated {
                        outcome.notice = .refreshFailed
                    }
                    continue
                }
            }
            if absorbed {
                let library = librarySnapshot()
                outcome.library = library
                if outcome.error == nil {
                    outcome.error = library.error
                }
            }
        }
        return outcome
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
                // Changed bytes mint a new id and hash: retire the old row
                // so the library keeps one row per article. Runs on main
                // (dbQueue.write blocks the caller): accepted under the same
                // M8 exception as the deletes — one rare user-initiated
                // write per refetch, and the rows must retire together.
                // The seeded row carries the old link; a rescue still in
                // flight retargets to the new row below. Refresh after: the
                // seed replaced the row `open()` already listed.
                var clearHash = row.contentHash
                var clearDoc = row.documentID
                if ReadLaterStore.Store.resumeKey(for: document) != row.contentHash {
                    guard let store else {
                        // First failure wins, like every other sheet message.
                        if outcome.error == nil {
                            outcome.error = .noStore
                        }
                        return outcome
                    }
                    do {
                        try store.supersedeOnRefetch(
                            oldRow: row, newDocument: document, startWord: outcome.startWord ?? 0)
                    } catch {
                        // The session already holds the new bytes, but the
                        // transaction rolled back: no row seeded, old row
                        // intact with its bytes already gone (that is why
                        // this refetched). The next tick seeds the new row;
                        // the next open heals either way: the new row
                        // absorbs its document-less sibling, the old row
                        // refetches and retires again (see `openAtPlace`).
                        // Name it where it is seen — the reader is open —
                        // and list what is there. A failure outranks the
                        // informational rewrite note; the first one wins, so
                        // an earlier sibling-loop failure stands on both.
                        if outcome.error == nil {
                            outcome.error = .refreshFailed
                        }
                        if outcome.notice == nil || outcome.notice == .articleUpdated {
                            outcome.notice = .refreshFailed
                        }
                        let library = librarySnapshot()
                        outcome.library = library
                        if outcome.error == nil {
                            outcome.error = library.error
                        }
                        return outcome
                    }
                    clearHash = ReadLaterStore.Store.resumeKey(for: document)
                    clearDoc = document.id
                    let library = librarySnapshot()
                    outcome.library = library
                    if outcome.error == nil {
                        outcome.error = library.error
                    }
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
                }
                return outcome
            }
        }
    }

    // MARK: - Place

    /// Writes the current place now. Called on pause-adjacent transitions the
    /// throttle might miss: close, background, and anywhere the app can die.
    /// The drain blocks the caller (main on close/background): accepted,
    /// because losing the place outranks the stall, and the queue holds at
    /// most a few lightweight writes.
    func flushPosition(session: ReaderSession?) {
        guard let session, let recorder, session.progress.totalWords > 0 else { return }
        recorder.record(
            document: session.document, wordIndex: session.progress.wordIndex, source: "flush")
        recorder.wait()
    }

    private func recordPosition(session: ReaderSession, index: Int, source: String) {
        guard let recorder else { return }
        recorder.record(document: session.document, wordIndex: index, source: source)
    }

    private func noOpen() -> OpenOutcome {
        OpenOutcome(
            session: nil, startWord: nil, source: .library,
            notice: nil, error: nil, library: LibraryUpdate(rows: nil, error: nil))
    }

    private func failed(_ error: LibraryActionError) -> OpenOutcome {
        OpenOutcome(
            session: nil, startWord: nil, source: .library,
            notice: nil, error: error, library: LibraryUpdate(rows: nil, error: nil))
    }
}
