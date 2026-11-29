import Foundation
import ReadLaterCore

/// The words Settings › Dictionaries shows for a pack's state. Reads only the
/// `CapabilityPacks` seam, so a test can drive it with a fake pack.
@MainActor
public struct DictionaryStatusText {
    private let packs: any CapabilityPacks

    public init(packs: any CapabilityPacks) {
        self.packs = packs
    }

    public var stateLine: String {
        if let failure = packs.failure { return failure }
        if packs.isInstalling { return "Downloading…" }
        if packs.isPaused { return "Paused · \(Self.formatMiB(packs.downloadedBytes)) kept" }
        if let version = packs.installedVersion { return "Installed · \(version)" }
        return "Not installed."
    }

    public var stateIsProblem: Bool { packs.failure != nil }

    public var progressLine: String {
        "\(Self.formatMiB(packs.downloadedBytes)) of \(Self.formatMiB(packs.totalBytes)) · \(percent)%"
    }

    public var percent: Int {
        guard packs.totalBytes > 0 else { return 0 }
        return Int((Double(packs.downloadedBytes) / Double(packs.totalBytes) * 100).rounded())
    }

    public var updateLine: String? {
        guard let version = packs.updateVersion else { return nil }
        if let size = packs.updateSizeBytes {
            return "Update available · \(version) · \(Self.formatMiB(size))"
        }
        return "Update available · \(version)"
    }

    public var updateButtonTitle: String {
        if let version = packs.updateVersion { return "Update to \(version)" }
        return "Update"
    }

    public static func formatMiB(_ bytes: Int) -> String {
        String(format: "%.2f MiB", Double(bytes) / 1_048_576)
    }
}
