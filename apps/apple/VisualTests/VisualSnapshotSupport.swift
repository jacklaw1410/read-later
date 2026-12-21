import Foundation
import SnapshotTesting
#if os(macOS)
import AppKit
typealias VisualImage = NSImage
#elseif os(iOS)
import UIKit
typealias VisualImage = UIImage
#endif

/// One visual mode. Its directory name is `<venue>[-<viewport>]-<appearance>`.
struct VisualMode: Sendable, Equatable {
    let venue: String
    let viewport: String?
    let appearance: String

    init(venue: String, viewport: String? = nil, appearance: String) {
        self.venue = venue
        self.viewport = viewport
        self.appearance = appearance
    }

    var id: String {
        var components = [venue]
        if let viewport { components.append(viewport) }
        components.append(appearance)
        return components.joined(separator: "-")
    }

    var runsOnCurrentPlatform: Bool {
#if os(macOS)
        venue == "macos"
#elseif os(iOS)
        venue == "iphone17"
#else
        false
#endif
    }

    static let all: [VisualMode] = [
        VisualMode(venue: "macos", viewport: "430x760", appearance: "light"),
        VisualMode(venue: "macos", viewport: "430x760", appearance: "dark"),
        VisualMode(venue: "iphone17", appearance: "light"),
        VisualMode(venue: "iphone17", appearance: "dark")
    ]
}

/// Suite-wide visual tolerance. A per-case override belongs in
/// `VisualTolerance.perCaseOverrides` and MUST carry a trailing comment that
/// explains why the case cannot be deterministic at the suite precision.
enum VisualTolerance {
    /// Passed as both `precision` and `perceptualPrecision` to
    /// swift-snapshot-testing. `0.99` requires at least 99% of pixels to stay
    /// within a Delta-E threshold of 1, so layout and colour regressions fail
    /// while sub-pixel anti-aliasing noise does not.
    static let suiteWide: Float = 0.99

    static let perCaseOverrides: [String: Float] = [:]

    static func precision(for caseName: String) -> Float {
        perCaseOverrides[caseName] ?? suiteWide
    }
}

/// Record mode selectors. Verify mode ignores filters and never writes.
struct VisualSelection: Sendable {
    static let recordKey = "READ_LATER_VISUAL_RECORD"
    static let caseKey = "READ_LATER_VISUAL_CASE"
    static let modeKey = "READ_LATER_VISUAL_MODE"

    let isRecording: Bool
    let caseFilter: Set<String>?
    let modeFilter: Set<String>?

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        isRecording = Self.value(for: Self.recordKey, in: environment) == "1"
        caseFilter = Self.parseList(Self.value(for: Self.caseKey, in: environment))
        modeFilter = Self.parseList(Self.value(for: Self.modeKey, in: environment))
    }

    init(isRecording: Bool, caseFilter: Set<String>? = nil, modeFilter: Set<String>? = nil) {
        self.isRecording = isRecording
        self.caseFilter = caseFilter
        self.modeFilter = modeFilter
    }

    func includes(modeID: String) -> Bool {
        guard isRecording else { return true }
        guard let modeFilter else { return true }
        return modeFilter.contains(modeID)
    }

    func records(caseName: String, modeID: String) -> Bool {
        guard isRecording else { return false }
        if let modeFilter, !modeFilter.contains(modeID) { return false }
        if let caseFilter, !caseFilter.contains(caseName) { return false }
        return true
    }

    /// xcodebuild passes host variables into a UI test runner only when they
    /// carry the `TEST_RUNNER_` prefix (which it strips before the process
    /// starts). Accept both names so in-process tests and xcodebuild work.
    private static func value(for key: String, in environment: [String: String]) -> String? {
        environment[key] ?? environment["TEST_RUNNER_\(key)"]
    }

    private static func parseList(_ raw: String?) -> Set<String>? {
        guard let raw else { return nil }
        let items = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return items.isEmpty ? nil : Set(items)
    }
}

struct VisualFailureAttachment: Equatable {
    let name: String
    let data: Data
}

enum VisualComparison: Equatable {
    case matched
    case missingReference(path: String)
    case unreadableReference(path: String)
    case unreadableCapture
    case mismatch(message: String, attachments: [VisualFailureAttachment])
}

enum VisualUpdate: Equatable {
    case skipped
    case recorded
    case compared(VisualComparison)
}

/// Reads, compares and records baselines one mode/case pair at a time.
/// Comparison goes through swift-snapshot-testing's image diffing; the thin
/// wrapper keeps the committed file name exactly `<case-name>.png` and makes
/// verify mode structurally unable to write.
struct VisualReferenceStore {
    let root: URL

    static var defaultRoot: URL {
        URL(fileURLWithPath: #filePath, isDirectory: false)
            .deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__", isDirectory: true)
    }

    func referenceURL(mode: VisualMode, caseName: String) -> URL {
        root
            .appendingPathComponent(mode.id, isDirectory: true)
            .appendingPathComponent("\(caseName).png", isDirectory: false)
    }

    func update(
        actualPNG: Data,
        mode: VisualMode,
        caseName: String,
        selection: VisualSelection
    ) throws -> VisualUpdate {
        if selection.isRecording {
            guard selection.records(caseName: caseName, modeID: mode.id) else {
                return .skipped
            }
            try record(actualPNG: actualPNG, mode: mode, caseName: caseName)
            return .recorded
        }
        return .compared(compare(actualPNG: actualPNG, mode: mode, caseName: caseName))
    }

    func record(actualPNG: Data, mode: VisualMode, caseName: String) throws {
        let url = referenceURL(mode: mode, caseName: caseName)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try actualPNG.write(to: url, options: .atomic)
    }

    func compare(actualPNG: Data, mode: VisualMode, caseName: String) -> VisualComparison {
        let url = referenceURL(mode: mode, caseName: caseName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .missingReference(path: url.path)
        }
        guard let referenceData = try? Data(contentsOf: url),
            let reference = VisualImage(data: referenceData)
        else {
            return .unreadableReference(path: url.path)
        }
        guard let actual = VisualImage(data: actualPNG) else {
            return .unreadableCapture
        }

        let precision = VisualTolerance.precision(for: caseName)
        let diffing = Diffing<VisualImage>.image(
            precision: precision,
            perceptualPrecision: precision
        )
        guard let (message, libraryAttachments) = diffing.diffV2(reference, actual) else {
            return .matched
        }

        var attachments = [
            VisualFailureAttachment(name: "\(caseName)-actual.png", data: actualPNG)
        ]
        for attachment in libraryAttachments {
            guard case .data(let data, name: let name) = attachment else { continue }
            switch name {
            case "failure.png":
                continue
            case "reference.png":
                attachments.append(
                    VisualFailureAttachment(
                        name: "\(caseName)-reference.png",
                        data: referenceData
                    )
                )
            case "difference.png":
                attachments.append(
                    VisualFailureAttachment(name: "\(caseName)-diff.png", data: data)
                )
            default:
                attachments.append(
                    VisualFailureAttachment(name: "\(caseName)-\(name)", data: data)
                )
            }
        }
        return .mismatch(message: message, attachments: attachments)
    }
}
