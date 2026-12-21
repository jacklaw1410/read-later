import Foundation
import SnapshotTesting
import XCTest

#if os(macOS)
import AppKit
private typealias CheckpointImage = NSImage
#elseif os(iOS)
import UIKit
private typealias CheckpointImage = UIImage
#endif

/// One E2E venue. Behaviour checkpoints are keyed by venue, not appearance,
/// because each journey runs under one deterministic appearance per venue.
enum CheckpointVenue: String, Sendable {
    case macos
    case ios

    static var current: CheckpointVenue {
#if os(macOS)
        .macos
#else
        .ios
#endif
    }
}

/// Record mode selectors for behaviour checkpoints. Verify is the default and
/// never writes a reference. The flags match the visual suite so one record
/// step can refresh both baseline sets.
struct CheckpointSelection: Sendable {
    static let recordKey = "READ_LATER_VISUAL_RECORD"
    static let caseKey = "READ_LATER_VISUAL_CASE"

    let isRecording: Bool
    let caseFilter: Set<String>?

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        isRecording = Self.value(for: Self.recordKey, in: environment) == "1"
        caseFilter = Self.parseList(Self.value(for: Self.caseKey, in: environment))
    }

    init(isRecording: Bool, caseFilter: Set<String>? = nil) {
        self.isRecording = isRecording
        self.caseFilter = caseFilter
    }

    func records(checkpoint: String) -> Bool {
        guard isRecording else { return false }
        if let caseFilter, !caseFilter.contains(checkpoint) { return false }
        return true
    }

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

struct CheckpointAttachment: Equatable {
    let name: String
    let data: Data
}

enum CheckpointComparison: Equatable {
    case matched
    case missingReference(path: String)
    case unreadableReference(path: String)
    case unreadableCapture
    case mismatch(message: String, attachments: [CheckpointAttachment])
}

enum CheckpointUpdate: Equatable {
    case skipped
    case recorded
    case compared(CheckpointComparison)
}

/// Reads, compares and records behaviour baselines under
/// `E2ETests/__Snapshots__/<venue>/<checkpoint>.png`. Verify mode is
/// structurally unable to write.
struct CheckpointReferenceStore {
    let root: URL

    init(root: URL = CheckpointReferenceStore.defaultRoot) {
        self.root = root
    }

    static var defaultRoot: URL {
        URL(fileURLWithPath: #filePath, isDirectory: false)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__", isDirectory: true)
    }

    func referenceURL(venue: CheckpointVenue, checkpoint: String) -> URL {
        root
            .appendingPathComponent(venue.rawValue, isDirectory: true)
            .appendingPathComponent("\(checkpoint).png", isDirectory: false)
    }

    func update(
        actualPNG: Data,
        venue: CheckpointVenue,
        checkpoint: String,
        selection: CheckpointSelection
    ) throws -> CheckpointUpdate {
        if selection.isRecording {
            guard selection.records(checkpoint: checkpoint) else {
                return .skipped
            }
            try record(actualPNG: actualPNG, venue: venue, checkpoint: checkpoint)
            return .recorded
        }
        return .compared(compare(actualPNG: actualPNG, venue: venue, checkpoint: checkpoint))
    }

    func record(actualPNG: Data, venue: CheckpointVenue, checkpoint: String) throws {
        let url = referenceURL(venue: venue, checkpoint: checkpoint)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try actualPNG.write(to: url, options: .atomic)
    }

    func compare(
        actualPNG: Data,
        venue: CheckpointVenue,
        checkpoint: String
    ) -> CheckpointComparison {
        let url = referenceURL(venue: venue, checkpoint: checkpoint)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .missingReference(path: url.path)
        }
        guard let referenceData = try? Data(contentsOf: url),
            let reference = decode(referenceData)
        else {
            return .unreadableReference(path: url.path)
        }
        guard let actual = decode(actualPNG) else {
            return .unreadableCapture
        }

        let diffing = makeDiffing(precision: VisualTolerance.suiteWide)
        guard let (message, libraryAttachments) = diffing.diffV2(reference, actual) else {
            return .matched
        }

        var attachments = [
            CheckpointAttachment(name: "\(checkpoint)-actual.png", data: actualPNG)
        ]
        for attachment in libraryAttachments {
            guard case .data(let data, name: let name) = attachment else { continue }
            switch name {
            case "failure.png":
                continue
            case "reference.png":
                attachments.append(
                    CheckpointAttachment(
                        name: "\(checkpoint)-reference.png",
                        data: referenceData
                    )
                )
            case "difference.png":
                attachments.append(
                    CheckpointAttachment(name: "\(checkpoint)-diff.png", data: data)
                )
            default:
                attachments.append(
                    CheckpointAttachment(name: "\(checkpoint)-\(name)", data: data)
                )
            }
        }
        return .mismatch(message: message, attachments: attachments)
    }

    private func decode(_ data: Data) -> CheckpointImage? {
#if os(macOS)
        NSImage(data: data)
#elseif os(iOS)
        UIImage(data: data, scale: 1)
#endif
    }

    private func makeDiffing(precision: Float) -> Diffing<CheckpointImage> {
#if os(macOS)
        Diffing<NSImage>.image(precision: precision, perceptualPrecision: precision)
#elseif os(iOS)
        Diffing<UIImage>.image(
            precision: precision,
            perceptualPrecision: precision,
            scale: 1
        )
#endif
    }
}
