import Foundation

public enum InstallState: Sendable, Equatable {
    case absent
    case offered
    case downloading
    case paused
    case verifying
    case installed(version: String)
    case failedHash
    case failedCorrupt
    case failedNetwork
    case failedRegistry
    case failedDisk
    case updateAvailable(version: String)
}

public enum PackTransitionError: Error, Sendable, Equatable {
    case illegal(from: InstallState, to: InstallState)
}

extension PackTransitionError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .illegal(let from, let to):
            return "Illegal pack transition from \(from) to \(to)."
        }
    }
}

extension InstallState {
    public func canTransition(to next: InstallState) -> Bool {
        switch (self, next) {
        case (.absent, .offered):
            return true
        case (.offered, .downloading):
            return true
        case (.offered, .absent):
            return true
        case (.downloading, .downloading):
            return true
        case (.downloading, .paused):
            return true
        case (.paused, .downloading):
            return true
        case (.downloading, .verifying):
            return true
        case (.verifying, .installed):
            return true
        case (.verifying, .failedHash):
            return true
        case (.verifying, .failedCorrupt):
            return true
        case (.downloading, .failedNetwork):
            return true
        case (.downloading, .failedRegistry):
            return true
        case (.downloading, .failedDisk):
            return true
        case (.failedHash, .offered):
            return true
        case (.failedCorrupt, .offered):
            return true
        case (.failedNetwork, .offered):
            return true
        case (.failedDisk, .offered):
            return true
        case (.failedRegistry, .absent):
            return true
        case (.installed, .updateAvailable):
            return true
        case (.updateAvailable, .downloading):
            return true
        case (.installed, .absent):
            return true
        default:
            return false
        }
    }

    public mutating func advance(to next: InstallState) throws {
        guard canTransition(to: next) else {
            throw PackTransitionError.illegal(from: self, to: next)
        }
        self = next
    }
}

public enum CardAction: String, Sendable, CaseIterable {
    case install = "Install"
    case notNow = "Not now"
    case close = "Close"
    case searchWeb = "Web search ↗"
}

public enum PackCardCopy {
    public static let failedNetworkMessage = "Download stopped — no network."
    public static let failedRegistryMessage = "The dictionary list is unavailable."
    public static let failedDiskMessage = "Not enough space (needs 14.47 MiB)."
    public static let failedHashMessage = "Download corrupted — try again."
    public static let failedCorruptMessage = "Dictionary could not be read — try again."

    public static let notInDictionary = "Not in dictionary."
    public static let notAWord = "This doesn't look like a word."
    public static let offlineMissMessage = "No offline entry for this word."

    public static let offerTitle = "English–Chinese dictionary (Traditional)"
    public static let offerMeta = "14.47 MiB · downloads once · works offline"
    public static let offerWayBack = "You can add it later in Settings › Dictionaries."
    public static let offerProvenance = "Source · Apple 譯典通 (built-in) · no entry"
    public static let installedMissProvenance = "Source · Apple 譯典通 (built-in) + English–Chinese pack · no entry"

    public static func message(for state: InstallState) -> String? {
        switch state {
        case .failedNetwork:
            return failedNetworkMessage
        case .failedRegistry:
            return failedRegistryMessage
        case .failedDisk:
            return failedDiskMessage
        case .failedHash:
            return failedHashMessage
        case .failedCorrupt:
            return failedCorruptMessage
        case .absent, .offered, .downloading, .paused, .verifying, .installed, .updateAvailable:
            return nil
        }
    }

    public static func actions(for state: InstallState) -> [CardAction] {
        switch state {
        case .absent:
            return []
        case .offered:
            return [.install, .notNow]
        case .downloading, .paused, .verifying:
            return [.close]
        case .installed:
            return [.close]
        case .failedHash, .failedCorrupt, .failedNetwork, .failedDisk:
            return [.install, .close]
        case .failedRegistry:
            return [.close]
        case .updateAvailable:
            return [.install, .close]
        }
    }
}
