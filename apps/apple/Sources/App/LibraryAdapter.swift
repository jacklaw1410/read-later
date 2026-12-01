import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

/// Feeds `LibraryView` from the app model. An action maps its row back to the
/// store position with the same content hash, so it reaches the article shown.
@MainActor
final class LibraryAdapter: LibraryProvider {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    var rows: [LibraryRow] {
        model.library.map { position in
            LibraryRow(
                entryKey: position.entryKey,
                contentHash: position.contentHash,
                title: position.title,
                wordIndex: position.wordIndex,
                totalWords: position.totalWords,
                finished: position.reachedEnd || position.markedDone,
                saved: position.saved
            )
        }
    }

    var message: String? { model.libraryMessage }

    func open(_ row: LibraryRow) async -> Bool {
        guard let position = storedPosition(for: row) else { return false }
        return await model.openFromLibrary(position)
    }

    func setSaved(_ row: LibraryRow, saved: Bool) {
        guard let position = storedPosition(for: row) else { return }
        model.setSaved(position, saved: saved)
    }

    func releaseCopy(_ row: LibraryRow) {
        guard let position = storedPosition(for: row) else { return }
        model.releaseCopy(position)
    }

    func forget(_ row: LibraryRow) {
        guard let position = storedPosition(for: row) else { return }
        model.forget(position)
    }

    private func storedPosition(for row: LibraryRow) -> ReadingPosition? {
        guard !row.entryKey.isEmpty else {
            return model.library.first { $0.contentHash == row.contentHash }
        }
        return model.library.first { $0.entryKey == row.entryKey }
    }
}
