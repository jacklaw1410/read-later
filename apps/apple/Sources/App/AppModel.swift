import Observation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

/// Holds the observable app state and the reader-facing wording. The document
/// and library work lives in `DocumentController`; this type applies the
/// controller's typed outcomes to the state the views read.
@MainActor
@Observable
final class AppModel {
    private(set) var session: ReaderSession?
    /// The browse list: every started article, newest first.
    private(set) var library: [ReadingPosition] = []
    /// One line the library view shows when an action fails.
    private(set) var libraryMessage: String?
    /// Ingress name for the Reader-entry event. Every open names its path.
    private(set) var readerSource: EntrySource = .library
    /// Changes on every open, so SwiftUI builds fresh Reader state per open.
    private(set) var openToken = 0
    /// One line the reader shows after an open that reset the place: the
    /// rewrite gate or a lost library row. Separate from `libraryMessage`
    /// because the library sheet closes the moment the reader opens, so a
    /// library line would never be seen (and would go stale there).
    private(set) var readerNotice: String?
    /// The root's two sheets. The model owns them so the open paths and the
    /// snapshot harness raise the same screens the buttons raise.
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
        #if DEBUG
        if ReaderPresentationFixture.isRequested {
            open(ReaderPresentationFixture.makeDocument(), source: .library)
        }
        #endif
    }

    /// The one place the voice is chosen. Production always gets the system
    /// synthesizer; a debug launch can substitute the scripted voice.
    @MainActor
    private static func makeSpeech(telemetry: TelemetryHub) -> SpeechController {
        #if DEBUG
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
        // A read failure before any open is named unconditionally; every
        // other path keeps the first failure of the attempt.
        let outcome = await controller.openLatestSavedPlace(current: session)
        // A different open may have landed while the saved page was re-planned.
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

    /// Marks or unmarks the open article finished. Returns the applied value:
    /// the session flips its label only on true, so the menu and the library
    /// checkmark read the same write. A failure names itself under the
    /// chrome, where the reader is looking.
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

    // MARK: - Applying outcomes

    /// Applies what landed after an open returned: the save's notice, the
    /// absorb's failure and the list read that ran after the row existed.
    /// Only the document still open may take it — a reader that closed, or
    /// a newer open, keeps its own line.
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
            // The session names the intent; the model owns the store write,
            // the library refresh and the failure line. Wired on every open so
            // a new session cannot inherit a stale closure.
            session.onMarkFinished = { [weak self] marked in
                self?.setMarkedFinished(marked) ?? false
            }
            openToken += 1
            readerSource = outcome.source
            // open() clears the notice, and this open's own notice replaces
            // it. A failed path leaves the previous notice alone.
            readerNotice = outcome.notice.map { Self.copy($0) }
            // A successful open re-lists, so a stale sheet message from an
            // earlier action clears here; its own failure sets below.
            libraryMessage = nil
        }
        if let error = outcome.error {
            if forceError || libraryMessage == nil {
                libraryMessage = Self.copy(error)
            }
        }
        apply(outcome.library)
        // The late row work has no owner until it lands: await it here, once
        // per open. The token check drops a result whose open was replaced
        // while the save queue ran.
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
