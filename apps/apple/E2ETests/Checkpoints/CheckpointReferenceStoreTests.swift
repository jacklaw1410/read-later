import CoreGraphics
import Foundation
import XCTest
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

final class CheckpointReferenceStoreTests: XCTestCase {
    func test_changedCaptureReportsMismatchWithActualAndDiffAttachments() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "readlater-checkpoints-\(UUID().uuidString)",
                isDirectory: true
            )
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CheckpointReferenceStore(root: root)
        let venue = CheckpointVenue.current
        let reference = try solidPNG(red: 1, green: 0, blue: 0)
        let changed = try solidPNG(red: 0, green: 0, blue: 1)

        try store.record(actualPNG: reference, venue: venue, checkpoint: "checkpoint")
        let matched = store.compare(
            actualPNG: reference,
            venue: venue,
            checkpoint: "checkpoint"
        )
        XCTAssertEqual(matched, .matched)

        let mismatched = store.compare(
            actualPNG: changed,
            venue: venue,
            checkpoint: "checkpoint"
        )
        guard case let .mismatch(message, attachments) = mismatched else {
            return XCTFail("changed capture did not report a mismatch: \(mismatched)")
        }
        XCTAssertFalse(message.isEmpty)
        XCTAssertEqual(
            attachments.first { $0.name == "checkpoint-actual.png" }?.data,
            changed
        )
        XCTAssertNotNil(attachments.first { $0.name == "checkpoint-diff.png" })
    }

    func test_recordModeWritesReference() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "readlater-checkpoints-\(UUID().uuidString)",
                isDirectory: true
            )
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CheckpointReferenceStore(root: root)
        let venue = CheckpointVenue.current
        let actual = try solidPNG(red: 1, green: 0, blue: 0)

        let recorded = try store.update(
            actualPNG: actual,
            venue: venue,
            checkpoint: "checkpoint",
            selection: CheckpointSelection(isUpdating: true)
        )
        XCTAssertEqual(recorded, .recorded)
        XCTAssertEqual(
            try Data(contentsOf: store.referenceURL(venue: venue, checkpoint: "checkpoint")),
            actual
        )
    }

    func test_updateFlagAcceptsBareOrPrefixedEnvironment() {
        XCTAssertTrue(
            CheckpointSelection(
                environment: [CheckpointSelection.updateKey: "1"]
            ).isUpdating
        )
        XCTAssertTrue(
            CheckpointSelection(
                environment: ["TEST_RUNNER_\(CheckpointSelection.updateKey)": "1"]
            ).isUpdating
        )
        XCTAssertFalse(
            CheckpointSelection(
                environment: [CheckpointSelection.updateKey: "0"]
            ).isUpdating
        )
    }

    func test_verifyModeNeverWritesMissingReference() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "readlater-checkpoints-\(UUID().uuidString)",
                isDirectory: true
            )
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CheckpointReferenceStore(root: root)
        let venue = CheckpointVenue.current
        let actual = try solidPNG(red: 1, green: 0, blue: 0)

        let update = try store.update(
            actualPNG: actual,
            venue: venue,
            checkpoint: "missing",
            selection: CheckpointSelection(isUpdating: false)
        )
        guard case let .compared(.missingReference(path)) = update else {
            return XCTFail("verify mode did not report a missing reference: \(update)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    private func solidPNG(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 16,
                height: 16,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let cgImage = try XCTUnwrap(context.makeImage())
#if os(macOS)
        let representation = NSBitmapImageRep(cgImage: cgImage)
        return try XCTUnwrap(representation.representation(using: .png, properties: [:]))
#elseif os(iOS)
        return try XCTUnwrap(UIImage(cgImage: cgImage).pngData())
#endif
    }
}
