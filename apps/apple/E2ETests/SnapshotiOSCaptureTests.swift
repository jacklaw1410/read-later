#if os(iOS)
import CoreGraphics
import Foundation
import ImageIO
import XCTest

/// Proves the Developer iOS simulator binary accepts the shared
/// `--debug.snapshot` flag and writes the documented PNG set. The e2e-full job
/// runs this on the pinned iPhone 17 simulator, so it executes the capture-path
/// criterion instead of inferring it from a build.
final class SnapshotiOSCaptureTests: XCTestCase {
    private let expectedCaptures = [
        "01-entry.png", "01b-library.png", "01c-settings.png", "02-entry-progress.png",
        "03-reader.png", "04-playing.png", "05-playing-scrolled.png", "06-hold.png",
        "07-footnote.png", "07b-after-note.png", "08-middle-blocks.png", "09-notes.png",
        "10-miss-offer.png", "11-miss-resolved.png", "12-hit.png",
        "13-wrapping-token.png", "14-cjk.png",
        "15-list-ordered.png", "16-list-unordered.png",
    ]
    private let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    private let completeMarker = "snapshot-complete.json"
    private let failureMarker = "snapshot-failed.json"

    private struct Marker: Decodable {
        let status: String
        let captured: [String]
        let failure: String?
        let scale: Double?
        let pixelWidth: Int?
        let pixelHeight: Int?
    }

    private struct Raster {
        let width: Int
        let height: Int
        let bytes: [UInt8]
    }

    func test_debugLaunchWritesTheDocumentedPngSetOnSimulator() throws {
        let screenPixels = try simulatorScreenPixels()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-snapshots-\(UUID().uuidString)", isDirectory: true)
        let directory = root.appendingPathComponent("captures", isDirectory: true)
        let store = root.appendingPathComponent("store", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let app = try launch(root: root)
        defer { app.terminate() }

        // Wait on the terminal marker rather than on a capture file. A
        // readiness failure writes the failure marker, so the wait ends when
        // the harness has an outcome instead of after a fixed long deadline.
        guard let markerPath = waitForMarker(in: directory, timeout: 180) else {
            XCTFail("the snapshot harness wrote no terminal marker")
            return
        }
        guard !markerPath.hasSuffix(failureMarker) else {
            let marker = try readMarker(at: markerPath)
            XCTFail("the snapshot harness failed: \(marker.failure ?? "unknown")")
            return
        }

        let marker = try readMarker(at: markerPath)
        let expectedCases = expectedCaptures.map { String($0.dropLast(".png".count)) }
        let markerScale = try XCTUnwrap(marker.scale)
        let markerWidth = try XCTUnwrap(marker.pixelWidth)
        let markerHeight = try XCTUnwrap(marker.pixelHeight)

        XCTAssertEqual(marker.status, "complete")
        XCTAssertEqual(marker.captured, expectedCases)
        XCTAssertGreaterThan(markerScale, 0)
        // The iOS harness captures the real app window at the simulator's
        // native screen bounds and scale, not a pinned macOS content frame.
        XCTAssertEqual(markerWidth, screenPixels.width)
        XCTAssertEqual(markerHeight, screenPixels.height)

        let names = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        XCTAssertFalse(names.contains(failureMarker), "failure marker present in a complete run")
        let pngNames = Set(names.filter { $0.hasSuffix(".png") })
        XCTAssertEqual(pngNames, Set(expectedCaptures), "capture set differs from the registry")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: store.appendingPathComponent("store.sqlite").path),
            "the snapshot launch did not use the temporary store"
        )
        for name in expectedCaptures {
            guard names.contains(name) else {
                XCTFail("missing capture: \(name)")
                continue
            }
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            XCTAssertTrue(data.starts(with: pngSignature), "\(name) is not a PNG")
            guard data.count >= 24 else {
                XCTFail("\(name) is truncated")
                continue
            }
            let width = data[16..<20].reduce(0) { ($0 << 8) | Int($1) }
            let height = data[20..<24].reduce(0) { ($0 << 8) | Int($1) }
            XCTAssertEqual(width, screenPixels.width, "\(name) has the wrong width")
            XCTAssertEqual(height, screenPixels.height, "\(name) has the wrong height")
            XCTAssertEqual(width, markerWidth, "\(name) differs from the marker width")
            XCTAssertEqual(height, markerHeight, "\(name) differs from the marker height")
        }

        // Presentation sheets live in the same window on iOS, so their
        // captures must show the sheet over the entry screen, not the parent
        // window alone. A bare comparison of PNG bytes or dimensions cannot
        // prove that; compare decoded pixels from this run only (no baseline).
        let entry = try raster(named: "01-entry.png", in: directory)
        let library = try raster(named: "01b-library.png", in: directory)
        let settings = try raster(named: "01c-settings.png", in: directory)
        XCTAssertTrue(entry.bytes.contains { $0 != 0 }, "the entry capture is empty")
        XCTAssertGreaterThan(
            differingPixelFraction(entry, library), 0.05,
            "the library sheet is not visible in its capture"
        )
        XCTAssertGreaterThan(
            differingPixelFraction(entry, settings), 0.05,
            "the settings sheet is not visible in its capture"
        )
        XCTAssertGreaterThan(
            differingPixelFraction(library, settings), 0.01,
            "the library and settings captures are indistinguishable"
        )

        // A forced readiness failure must surface as a failed run, not as a
        // silently missing capture that only the deadline notices.
        app.terminate()
        _ = app.wait(for: .notRunning, timeout: 10)
        let forcedRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-snapshots-\(UUID().uuidString)", isDirectory: true)
        let forcedDirectory = forcedRoot.appendingPathComponent("captures", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: forcedRoot) }
        let forcedApp = try launch(
            root: forcedRoot,
            extraEnvironment: ["READ_LATER_SNAPSHOT_FAIL_READINESS": "01-entry"]
        )
        defer { forcedApp.terminate() }

        guard let failurePath = waitForMarker(in: forcedDirectory, timeout: 60) else {
            XCTFail("the forced readiness failure wrote no terminal marker")
            return
        }
        XCTAssertTrue(
            failurePath.hasSuffix(failureMarker),
            "the forced readiness failure wrote the complete marker"
        )
        let failedMarker = try readMarker(at: failurePath)
        XCTAssertEqual(failedMarker.status, "failed")
        XCTAssertTrue(
            failedMarker.failure?.contains("readiness failed for 01-entry") == true,
            "unexpected failure: \(failedMarker.failure ?? "nil")"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: forcedDirectory.appendingPathComponent(completeMarker).path
            ),
            "the forced readiness failure also wrote a complete marker"
        )
    }

    private func launch(
        root: URL,
        extraEnvironment: [String: String] = [:]
    ) throws -> XCUIApplication {
        let directory = root.appendingPathComponent("captures", isDirectory: true)
        let store = root.appendingPathComponent("store", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let app = XCUIApplication()
        // The snapshot harness owns appearance, motion, and locale, so no
        // capture depends on host settings or debug overrides. The e2e preset
        // resets defaults and store.
        app.launchArguments = [
            "--debug.preset=e2e",
            "--debug.snapshot=\(directory.path)",
            "--debug.storeDir=\(store.path)",
        ]
        // Redirect Application Support so the pack remove/install and defaults
        // stay in the temporary home, not the runner's real profile.
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.path
        for (key, value) in extraEnvironment {
            app.launchEnvironment[key] = value
        }
        app.launch()
        return app
    }

    /// Derives the expected pixel size from a full-screen simulator screenshot,
    /// not from a hard-coded device resolution.
    private func simulatorScreenPixels() throws -> (width: Int, height: Int) {
        let screenshot = XCUIScreen.main.screenshot().pngRepresentation
        XCTAssertTrue(screenshot.starts(with: pngSignature), "the screen screenshot is not a PNG")
        let size = try XCTUnwrap(pngDimensions(screenshot), "the screen screenshot is truncated")
        XCTAssertGreaterThan(size.width, 0)
        XCTAssertGreaterThan(size.height, 0)
        return size
    }

    private func pngDimensions(_ data: Data) -> (width: Int, height: Int)? {
        guard data.count >= 24 else { return nil }
        let width = data[16..<20].reduce(0) { ($0 << 8) | Int($1) }
        let height = data[20..<24].reduce(0) { ($0 << 8) | Int($1) }
        return (width, height)
    }

    private func raster(named name: String, in directory: URL) throws -> Raster {
        let data = try Data(contentsOf: directory.appendingPathComponent(name))
        let source = try XCTUnwrap(
            CGImageSourceCreateWithData(data as CFData, nil),
            "\(name) is not a readable image"
        )
        let image = try XCTUnwrap(
            CGImageSourceCreateImageAtIndex(source, 0, nil),
            "\(name) could not be decoded"
        )
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drew = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            return true
        }
        XCTAssertTrue(drew, "\(name) could not be rasterized")
        return Raster(width: width, height: height, bytes: bytes)
    }

    private func differingPixelFraction(_ a: Raster, _ b: Raster) -> Double {
        guard a.width == b.width, a.height == b.height,
              a.bytes.count == b.bytes.count, !a.bytes.isEmpty
        else { return 0 }
        var differing = 0
        for index in stride(from: 0, to: a.bytes.count, by: 4) {
            if a.bytes[index] != b.bytes[index]
                || a.bytes[index + 1] != b.bytes[index + 1]
                || a.bytes[index + 2] != b.bytes[index + 2]
            {
                differing += 1
            }
        }
        return Double(differing) / Double(a.width * a.height)
    }

    private func waitForMarker(in directory: URL, timeout: TimeInterval) -> String? {
        let complete = directory.appendingPathComponent(completeMarker)
        let failed = directory.appendingPathComponent(failureMarker)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: failed.path) { return failed.path }
            if FileManager.default.fileExists(atPath: complete.path) { return complete.path }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        if FileManager.default.fileExists(atPath: failed.path) { return failed.path }
        if FileManager.default.fileExists(atPath: complete.path) { return complete.path }
        return nil
    }

    private func readMarker(at path: String) throws -> Marker {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try JSONDecoder().decode(Marker.self, from: data)
    }
}
#endif
