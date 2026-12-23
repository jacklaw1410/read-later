import Observation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

@MainActor
@Observable
final class AppModel {
    private(set) var session: ReaderSession?
    private(set) var library: [ReadingPosition] = []
    private(set) var libraryMessage: String?
    private(set) var readerSource: EntrySource = .library
    private(set) var openToken = 0
    private(set) var readerNotice: String?
    var isLibraryPresented = false
    var isSettingsPresented = false

    private let controller: DocumentController

    init(packs: any CapabilityPacks, connectivity: Connectivity, telemetry: TelemetryHub, speedStore: SpeedStore) {
        let store = StoreBootstrap.openStore(telemetry: telemetry)
        StoreBootstrap.seedIfRequested(store: store, telemetry: telemetry)
        self.controller = DocumentController(
            packs: packs, connectivity: connectivity, telemetry: telemetry,
            speedStore: speedStore, speech: Self.makeSpeech(telemetry: telemetry), store: store)
        refreshLibrary()
    }

    @MainActor
    private static func makeSpeech(telemetry: TelemetryHub) -> SpeechController {
        #if DEBUG || DEVELOPER
        return DebugLaunch.makeSpeech(telemetry: telemetry)
        #else
        return AVSpeechController(telemetry: telemetry)
        #endif
    }

    func open(
        _ document: ReadLaterCore.Document,
        startWord: Int? = nil,
        source: EntrySource,
        page: FetchedPage? = nil
    ) {
        apply(controller.open(
            document, startWord: startWord, source: source, page: page, current: session))
    }

    func closeDocument() {
        let library = controller.close(current: session)
        session = nil
        readerNotice = nil
        libraryMessage = nil
        apply(library)
    }

    func openLatestSavedPlace() async {
        guard session == nil else { return }
        let outcome = await controller.openLatestSavedPlace(current: session)
        guard session == nil else { return }
        apply(outcome, forceError: true)
    }

    func refreshLibrary() {
        apply(controller.librarySnapshot())
    }

    func openFromLibrary(_ row: ReadingPosition) async -> Bool {
        libraryMessage = nil
        let outcome = await controller.openFromLibrary(row, current: session)
        apply(outcome)
        return outcome.opened
    }

    func setSaved(_ row: ReadingPosition, saved: Bool) {
        libraryMessage = nil
        apply(controller.setSaved(row, saved: saved))
    }

    func releaseCopy(_ row: ReadingPosition) {
        libraryMessage = nil
        apply(controller.releaseCopy(row))
    }

    func forget(_ row: ReadingPosition) {
        libraryMessage = nil
        apply(controller.forget(row))
    }

    @discardableResult
    func setMarkedFinished(_ marked: Bool) -> Bool {
        guard let session else { return false }
        let result = controller.setMarkedFinished(session: session, marked: marked)
        apply(result.library)
        if !result.applied {
            readerNotice = LibraryCopy.markFailed
        }
        return result.applied
    }

    func flushPosition() {
        controller.flushPosition(session: session)
    }

    private func openRowLanded(_ result: OpenRowResult) {
        guard session?.document.id == result.documentID else { return }
        if let notice = result.notice,
           readerNotice == nil || readerNotice == LibraryCopy.articleUpdated {
            readerNotice = Self.copy(notice)
        }
        if let error = result.error, libraryMessage == nil {
            libraryMessage = Self.copy(error)
        }
        if let library = result.library {
            apply(library)
        }
    }

    private func apply(_ outcome: OpenOutcome, forceError: Bool = false) {
        if let session = outcome.session {
            self.session = session
            session.onMarkFinished = { [weak self] marked in
                self?.setMarkedFinished(marked) ?? false
            }
            openToken += 1
            readerSource = outcome.source
            readerNotice = outcome.notice.map { Self.copy($0) }
            libraryMessage = nil
        }
        if let error = outcome.error {
            if forceError || libraryMessage == nil {
                libraryMessage = Self.copy(error)
            }
        }
        apply(outcome.library)
        if let late = outcome.late {
            let token = openToken
            Task { @MainActor [weak self] in
                let result = await late.value
                guard let self, token == self.openToken else { return }
                self.openRowLanded(result)
            }
        }
    }

    private func apply(_ update: LibraryUpdate) {
        if let error = update.error, libraryMessage == nil {
            libraryMessage = Self.copy(error)
        }
        if let rows = update.rows {
            library = rows
        }
    }

    private static func copy(_ notice: OpenNotice) -> String {
        switch notice {
        case .noStore: LibraryCopy.noStore
        case .libraryRowLost: LibraryCopy.libraryRowLost
        case .articleUpdated: LibraryCopy.articleUpdated
        case .readFailed: LibraryCopy.readFailed
        case .refreshFailed: LibraryCopy.refreshFailed
        }
    }

    private static func copy(_ error: LibraryActionError) -> String {
        switch error {
        case .noStore: LibraryCopy.noStore
        case .openFailed: LibraryCopy.openFailed
        case .needsLink: LibraryCopy.needsLink
        case .saveFailed: LibraryCopy.saveFailed
        case .markFailed: LibraryCopy.markFailed
        case .refreshFailed: LibraryCopy.refreshFailed
        case .forgetFailed: LibraryCopy.forgetFailed
        case .readFailed: LibraryCopy.readFailed
        case .reported(let message): message
        }
    }
}
