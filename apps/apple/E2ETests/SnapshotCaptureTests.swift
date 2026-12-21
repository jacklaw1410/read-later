#if os(macOS)
import AppKit
import XCTest

/// Proves the Debug binary accepts the shared `--debug.snapshot` flag and
/// writes the documented PNG set. The e2e-core job builds and launches Debug,
/// so this executes acceptance criterion 5 instead of inferring it.
final class SnapshotCaptureTests: XCTestCase {
    private let baseCaptures = [
        "01-entry.png", "01b-library.png", "01c-settings.png", "02-entry-progress.png",
        "03-reader.png", "04-playing.png", "05-playing-scrolled.png", "06-hold.png",
        "07-footnote.png", "07b-after-note.png", "08-middle-blocks.png", "09-notes.png",
        "10-miss-offer.png", "11-miss-resolved.png", "12-hit.png",
        "13-wrapping-token.png", "14-cjk.png",
        "15-list-ordered.png", "16-list-unordered.png",
    ]

    private let sheetBases = ["01b-library", "01c-settings"]
    private let sheetWidths = [390, 430]
    private let sheetAppearances = ["light", "dark"]

    private func sheetName(base: String, width: Int, appearance: String) -> String {
        "\(base)-\(width)-\(appearance).png"
    }

    private var expectedCaptures: [String] {
        let matrix = sheetBases.flatMap { base in
            sheetAppearances.flatMap { appearance in
                sheetWidths.map { sheetName(base: base, width: $0, appearance: appearance) }
            }
        }
        var captures = baseCaptures
        let insertion = captures.firstIndex(of: "01c-settings.png").map { $0 + 1 } ?? captures.endIndex
        captures.insert(contentsOf: matrix, at: insertion)
        return captures
    }

    private var expectedSheetWidths: [String: Int] {
        Dictionary(uniqueKeysWithValues: sheetBases.flatMap { base in
            sheetWidths.flatMap { width in
                sheetAppearances.map { appearance in
                    (sheetName(base: base, width: width, appearance: appearance), width)
                }
            }
        })
    }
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

    func test_debugLaunchWritesTheDocumentedPngSet() throws {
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
        let screenScale = NSScreen.screens.first?.backingScaleFactor ?? 1
        let expectedWidth = Int((CGFloat(430) * screenScale).rounded())
        let expectedHeight = Int((CGFloat(760) * screenScale).rounded())

        XCTAssertEqual(marker.status, "complete")
        XCTAssertEqual(marker.captured, expectedCases)
        XCTAssertEqual(try XCTUnwrap(marker.scale), Double(screenScale))
        XCTAssertEqual(try XCTUnwrap(marker.pixelWidth), expectedWidth)
        XCTAssertEqual(try XCTUnwrap(marker.pixelHeight), expectedHeight)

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
            let sheetWidth = expectedSheetWidths[name].map { Int((CGFloat($0) * screenScale).rounded()) }
            XCTAssertEqual(width, sheetWidth ?? expectedWidth, "\(name) has the wrong width")
            XCTAssertEqual(height, expectedHeight, "\(name) has the wrong height")
        }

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
        app.launchEnvironment["READ_LATER_SNAPSHOT_MATRIX"] = "1"
        for (key, value) in extraEnvironment {
            app.launchEnvironment[key] = value
        }
        app.launch()
        return app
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
