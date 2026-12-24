import Network
import Observation

@MainActor
@Observable
final class Connectivity {
    enum Status: Equatable {
        case unknown
        case online
        case offline
    }

    private(set) var status: Status
    private let monitor = NWPathMonitor()

    init(status: Status = .unknown) {
        self.status = status
    }

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let status = Self.status(for: path)
            Task { @MainActor in self?.status = status }
        }
        monitor.start(queue: .main)
    }

    func refresh() {
        status = Self.status(for: monitor.currentPath)
    }

    nonisolated private static func status(for path: NWPath) -> Status {
        path.status == .satisfied ? .online : .offline
    }
}
