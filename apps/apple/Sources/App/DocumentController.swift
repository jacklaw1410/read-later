import Foundation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

enum OpenNotice: Equatable, Sendable {
    case noStore
    case libraryRowLost
    case articleUpdated
    case readFailed
    case refreshFailed
}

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

struct LibraryUpdate: Sendable {
    var rows: [ReadingPosition]?
    var error: LibraryActionError?
}

struct OpenOutcome {
    var session: ReaderSession?
    var startWord: Int?
    var source: EntrySource
    var notice: OpenNotice?
    var error: LibraryActionError?
    var library: LibraryUpdate
    var late: Task<OpenRowResult, Never>?

    var opened: Bool { session != nil }
}

struct OpenRowResult: Sendable {
    var documentID: UUID
    var notice: OpenNotice?
    var error: LibraryActionError?
    var library: LibraryUpdate?
}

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
        systemLookup = SnapshotHarness.isEnabled ? SnapshotSystemLookup() : AppleDictionaryLookup()
        #else
        systemLookup = AppleDictionaryLookup()
        #endif
        self.lookup = PackLookupProvider(packs: packs, system: systemLookup)
        self.speech = speech
        self.store = store
        self.recorder = store.map { ReadLaterStore.PositionRecorder(store: $0) }
    }

    func open(
        _ document: ReadLaterCore.Document,
        startWord: Int? = nil,
        source: EntrySource,
        page: FetchedPage? = nil,
        absorb row: ReadingPosition? = nil,
        current: ReaderSession?
    ) -> OpenOutcome {
        if source == .library {
            telemetry.abortActiveReaderOpen(reason: "superseded")
            telemetry.beginInteraction(TelemetryName.readerOpen)
            telemetry.record(TelemetryName.readerOpen, fields: ["source": source.rawValue])
        }
        openSequence += 1
        let sequence = openSequence
        flushPosition(session: current, wait: false)
        current?.stop()
        var notice: OpenNotice?
        var late: Task<OpenRowResult, Never>?
        if store == nil {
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
            notice = .libraryRowLost
        }
        if let page {
            recorder?.persistRawPage(
                RawPage(html: page.html, status: page.status, finalURL: page.url),
                for: document)
        }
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
        return OpenOutcome(
            session: next, startWord: startWord, source: source,
            notice: notice, error: nil, library: LibraryUpdate(rows: nil, error: nil),
            late: late)
    }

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
        telemetry.abortActiveReaderOpen(reason: "closed")
        flushPosition(session: current)
        current?.stop()
        let library = librarySnapshot()
        telemetry.endRunIfActive(outcome: "closed")
        return library
    }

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
            return noOpen()
        }
        let reopened = await reopenedDocument(document)
        let resolved = store.resolve(row: saved, newPlan: reopened.plan)
        var outcome = open(
            reopened, startWord: resolved.start, source: .library, current: current)
        if resolved.rewrote, outcome.notice == nil {
            outcome.notice = .articleUpdated
        }
        return outcome
    }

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

    func openFromLibrary(_ row: ReadingPosition, current: ReaderSession?) async -> OpenOutcome {
        guard let store else {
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

    func setMarkedFinished(
        session: ReaderSession, marked: Bool, at date: Date = .now
    ) -> (applied: Bool, library: LibraryUpdate) {
        guard let store else {
            return (false, LibraryUpdate(rows: nil, error: .noStore))
        }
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
        let start: Int
        if let resolved {
            start = resolved.start
        } else {
            let total = SpokenWordNumbering(plan: document.plan).totalWords
            start = min(max(row.wordIndex, 0), max(total - 1, 0))
        }
        var outcome = open(
            document, startWord: start, source: .library, page: page, absorb: row, current: current)
        if resolved?.rewrote == true, outcome.notice == nil {
            outcome.notice = .articleUpdated
        }
        return outcome
    }

    @discardableResult
    private func absorbReleasedSiblings(
        document: ReadLaterCore.Document, row: ReadingPosition, startWord: Int
    ) -> OpenNotice? {
        guard let urlString = document.url?.absoluteString, let store else { return nil }
        let key = ReadLaterStore.Store.resumeKey(for: document)
        let siblings: [ReadingPosition]
        do {
            siblings = try store.siblingRows(url: urlString, excluding: key)
        } catch {
            return .readFailed
        }
        var failure: OpenNotice?
        for sibling in siblings {
            guard sibling.contentHash != row.contentHash else { continue }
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
            if let canonical = row.url,
               ArticleIngress.originalForRefetch(request: url, canonical: canonical) != nil {
                return await refetchAndOpen(row, url: canonical, current: current)
            }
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
                let sequence = openSequence
                var clearHash = row.contentHash
                var clearDoc = row.documentID
                if ReadLaterStore.Store.resumeKey(for: document) != row.contentHash {
                    guard let recorder else {
                        if outcome.error == nil {
                            outcome.error = .noStore
                        }
                        return outcome
                    }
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
                if let original = row.originalURL,
                   ArticleIngress.originalForRefetch(request: url, canonical: original) != nil {
                    recorder?.clearRescuedLink(contentHash: clearHash, documentID: clearDoc)
                    if clearHash != row.contentHash {
                        recorder?.clearRescuedLink(
                            contentHash: row.contentHash, documentID: row.documentID)
                    }
                }
                return outcome
            }
        }
    }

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
