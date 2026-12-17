import Foundation
import Observation
import ReadLaterCore

/// Tracks the single Library open in flight and reveals the row indicator only
/// after the threshold, so fast opens stay clean.
@Observable
@MainActor
public final class LibraryOpenState {
    public static let indicatorDelay: Duration = .milliseconds(400)

    public private(set) var openingRowID: LibraryRow.ID?
    public private(set) var indicatorRowID: LibraryRow.ID?

    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private var indicatorTask: Task<Void, Never>?

    public init(indicatorDelay: Duration = .milliseconds(400)) {
        delay = indicatorDelay
    }

    public var isOpening: Bool { openingRowID != nil }

    public func indicatorVisible(for row: LibraryRow) -> Bool {
        indicatorRowID == row.id
    }

    /// Starts one open. Returns `nil` when another open is already in flight.
    public func open(
        _ row: LibraryRow,
        perform: @escaping @MainActor () async -> Bool
    ) async -> Bool? {
        guard openingRowID == nil else { return nil }
        openingRowID = row.id
        indicatorRowID = nil

        let rowID = row.id
        let wait = delay
        indicatorTask?.cancel()
        indicatorTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            guard let self, self.openingRowID == rowID else { return }
            self.indicatorRowID = rowID
        }

        let didOpen = await perform()
        indicatorTask?.cancel()
        indicatorTask = nil
        openingRowID = nil
        indicatorRowID = nil
        return didOpen
    }
}
