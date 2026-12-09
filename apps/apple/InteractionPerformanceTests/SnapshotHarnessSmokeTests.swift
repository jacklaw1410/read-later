#if os(macOS)
import XCTest

/// Proves the Developer binary accepts the shared `--debug.snapshot` flag and
/// writes the documented PNG set. The interaction scheme builds the app with
/// the Developer configuration, so this is the Developer surface, not Debug.
final class SnapshotHarnessSmokeTests: XCTestCase {
    func testDeveloperLaunchWritesTheDocumentedPngSet() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-snapshots-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let app = XCUIApplication()
        app.launchArguments = ["--debug.snapshot=\(directory.path)"]
        app.launch()

        let finalCapture = directory.appendingPathComponent("12-hit.png")
        let deadline = Date().addingTimeInterval(90)
        while !FileManager.default.fileExists(atPath: finalCapture.path), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: finalCapture.path),
            "the Developer snapshot harness wrote no final capture"
        )
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        let expected = Set([
            "01-entry.png", "01b-library.png", "01c-settings.png", "02-entry-progress.png",
            "03-reader.png", "04-playing.png", "05-playing-scrolled.png", "06-hold.png",
            "07-footnote.png", "07b-after-note.png", "08-middle-blocks.png", "09-notes.png",
            "10-miss-offer.png", "11-miss-resolved.png", "12-hit.png",
        ])
        XCTAssertTrue(expected.isSubset(of: names), "missing captures: \(expected.subtracting(names))")
    }
}
#endif
