#if os(macOS)
import XCTest

/// Proves the Debug binary accepts the shared `--debug.snapshot` flag and
/// writes the documented PNG set. The e2e-core job builds and launches Debug,
/// so this executes acceptance criterion 5 instead of inferring it.
final class SnapshotCaptureTests: XCTestCase {
    private let expectedCaptures = [
        "01-entry.png", "01b-library.png", "01c-settings.png", "02-entry-progress.png",
        "03-reader.png", "04-playing.png", "05-playing-scrolled.png", "06-hold.png",
        "07-footnote.png", "07b-after-note.png", "08-middle-blocks.png", "09-notes.png",
        "10-miss-offer.png", "11-miss-resolved.png", "12-hit.png",
        "13-wrapping-token.png", "14-cjk.png",
        "01b-library-390-light.png", "01b-library-430-light.png",
        "01b-library-390-dark.png", "01b-library-430-dark.png",
        "01c-settings-390-light.png", "01c-settings-430-light.png",
        "01c-settings-390-dark.png", "01c-settings-430-dark.png",
    ]
    private let sheetWidths = [
        "01b-library-390-light.png": 390, "01b-library-430-light.png": 430,
        "01b-library-390-dark.png": 390, "01b-library-430-dark.png": 430,
        "01c-settings-390-light.png": 390, "01c-settings-430-light.png": 430,
        "01c-settings-390-dark.png": 390, "01c-settings-430-dark.png": 430,
    ]
    private let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    func test_debugLaunchWritesTheDocumentedPngSet() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-snapshots-\(UUID().uuidString)", isDirectory: true)
        let directory = root.appendingPathComponent("captures", isDirectory: true)
        let store = root.appendingPathComponent("store", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let app = XCUIApplication()
        app.launchArguments = [
            "--debug.snapshot=\(directory.path)",
            "--debug.storeDir=\(store.path)",
        ]
        // Redirect Application Support so the pack remove/install and defaults
        // stay in the temporary home, not the runner's real profile.
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.path
        app.launch()

        let finalCapture = directory.appendingPathComponent("14-cjk.png")
        // CI measured about 37 s for the complete run. 180 s leaves a wide
        // margin for a slow runner without hiding a hung harness.
        let deadline = Date().addingTimeInterval(180)
        while !FileManager.default.fileExists(atPath: finalCapture.path), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: finalCapture.path),
            "the Debug snapshot harness wrote no final capture"
        )
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: store.appendingPathComponent("store.sqlite").path),
            "the snapshot launch did not use the temporary store"
        )
        var widths: [String: Int] = [:]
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
            widths[name] = width
            XCTAssertGreaterThan(width, 0, "\(name) has no width")
            XCTAssertGreaterThan(height, 0, "\(name) has no height")
        }
        let scale = Double(widths["01-entry.png"] ?? 0) / 430
        for (name, expected) in sheetWidths {
            XCTAssertEqual(
                Double(widths[name] ?? 0), Double(expected) * scale, accuracy: 2,
                "\(name) did not take the \(expected) pt sheet width"
            )
        }
        for base in ["01b-library", "01c-settings"] {
            for width in [390, 430] {
                let light = try Data(contentsOf: directory.appendingPathComponent("\(base)-\(width)-light.png"))
                let dark = try Data(contentsOf: directory.appendingPathComponent("\(base)-\(width)-dark.png"))
                XCTAssertNotEqual(light, dark, "\(base) \(width) light and dark captures are identical")
            }
        }
        app.terminate()
    }
}
#endif
