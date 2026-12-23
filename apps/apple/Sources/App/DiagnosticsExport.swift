import Foundation
import ReadLaterCore

#if canImport(Darwin)
import Darwin
#endif

enum DiagnosticsExport {
    static var isEnabled: Bool {
        #if DEBUG || DEVELOPER
        return true
        #else
        return false
        #endif
    }

    struct Summary: Codable {
        var schema: String
        var buildSHA: String
        var bundleID: String
        var appVersion: String
        var buildNumber: String
        var os: String
        var deviceModel: String
        var pace: String
        var dictionaryVersion: String
        var exportedAtISO: String
        var sessionID: String
        var telemetrySource: String
        var telemetryFiles: [String]
    }

    static func stage(
        dictionaryVersion: String,
        pace: String,
        hub: TelemetryHub
    ) throws -> URL {
        hub.flush()
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadLater-Diagnostics-\(stamp)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var names: [String] = []
        for file in hub.telemetryLog.logFiles() {
            let target = folder.appendingPathComponent(file.lastPathComponent)
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            try FileManager.default.copyItem(at: file, to: target)
            names.append(file.lastPathComponent)
        }
        let summary = buildSummary(
            dictionaryVersion: dictionaryVersion, pace: pace,
            telemetryFiles: names.sorted(), hub: hub
        )
        let data = try JSONEncoder().encode(summary)
        try data.write(to: folder.appendingPathComponent("summary.json"), options: .atomic)
        return folder
    }

    /// The git SHA of this build. The stamp phase writes `GitSHA.txt` into
    /// the bundle. It does not rely on an Info.plist key: Xcode processes the
    /// generated plist after the script phase, so a key written there is lost
    /// on a clean build. The plist key stays as a fallback for old builds.
    static func buildSHA() -> String {
        if let url = Bundle.main.url(forResource: "GitSHA", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8)
        {
            let sha = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sha.isEmpty { return sha }
        }
        return (Bundle.main.infoDictionary?["GitSHA"] as? String) ?? "unknown"
    }

    static func buildSummary(
        dictionaryVersion: String,
        pace: String,
        telemetryFiles: [String] = [],
        hub: TelemetryHub
    ) -> Summary {
        let info = Bundle.main.infoDictionary
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return Summary(
            schema: "rl-diagnostics-2",
            buildSHA: Self.buildSHA(),
            bundleID: Bundle.main.bundleIdentifier ?? "unknown",
            appVersion: (info?["CFBundleShortVersionString"] as? String) ?? "unknown",
            buildNumber: (info?["CFBundleVersion"] as? String) ?? "unknown",
            os: ProcessInfo.processInfo.operatingSystemVersionString,
            deviceModel: Self.deviceModel(),
            pace: pace,
            dictionaryVersion: dictionaryVersion,
            exportedAtISO: formatter.string(from: Date()),
            sessionID: hub.telemetryLog.session,
            telemetrySource: hub.telemetryLog.configuredDirectory?.path ?? "memory-only (not configured)",
            telemetryFiles: telemetryFiles
        )
    }

    static func pullCommand(bundleID: String, source: String = "Library/Application Support/Telemetry") -> String {
        "xcrun devicectl device copy from --device <UDID>"
            + " --domain-type appDataContainer --domain-identifier \(bundleID)"
            + " --source \"\(source)\" --destination ./telemetry-from-device"
    }

    static func deviceModel() -> String {
        #if canImport(Darwin)
        var uts = utsname()
        uname(&uts)
        return withUnsafeBytes(of: uts.machine) { raw in
            let bytes = raw.bindMemory(to: CChar.self)
            return String(cString: bytes.baseAddress!)
        }
        #else
        return "unknown"
        #endif
    }
}
