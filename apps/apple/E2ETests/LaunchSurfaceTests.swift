#if os(macOS)
import Foundation
import XCTest

/// The interaction driver is the only consumer of `--debug.warmups` and
/// `--debug.storeDir`. Launch it end to end so a parser or store regression
/// fails here instead of in the #123 interaction job.
final class LaunchSurfaceTests: XCTestCase {
    func test_storeDirAndWarmupsReachTheInteractionDriver() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-launch-\(UUID().uuidString)", isDirectory: true)
        let store = root.appendingPathComponent("store", isDirectory: true)
        let telemetry = root.appendingPathComponent("telemetry", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storeFile = store.appendingPathComponent("store.sqlite")
        let sentinel = store.appendingPathComponent("keep.txt")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        // A stale entry at the database path. A skipped reset leaves it in
        // place and the store cannot open, so the benchmark never succeeds.
        try FileManager.default.createDirectory(at: storeFile, withIntermediateDirectories: true)
        try Data().write(to: sentinel)

        let seed = Data(Self.article.utf8).base64EncodedString()
        let app = AppLauncher.launch(extraArguments: [
            "--debug.seedTextB64=\(seed)",
            "--debug.voice=scripted",
            "--debug.voice-pace=80",
            "--debug.telemetryDir=\(telemetry.path)",
            "--debug.storeDir=\(store.path)",
            "--debug.interactions=4",
            "--debug.warmups=1",
        ])
        defer { app.terminate() }

        let end = try XCTUnwrap(
            benchmarkEnd(
                at: telemetry.appendingPathComponent("telemetry.jsonl"),
                timeout: 90
            ),
            "the interaction driver wrote no benchmark end event"
        )
        XCTAssertEqual(end["outcome"], "ok", end["reason"] ?? "")
        XCTAssertEqual(end["warmup"], "1")
        XCTAssertEqual(end["iterations"], "4")
        let stored = try FileManager.default.attributesOfItem(atPath: storeFile.path)
        XCTAssertEqual(
            stored[.type] as? FileAttributeType,
            .typeRegular,
            "a skipped reset left the stale store entry in place"
        )
        XCTAssertGreaterThan(
            (stored[.size] as? NSNumber)?.intValue ?? 0,
            0,
            "the seeded store was not written under --debug.storeDir"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: sentinel.path),
            "reset deleted a non-store file from --debug.storeDir"
        )
    }

    /// Polls the telemetry file because the app owns its process and writes
    /// the last event just before it terminates.
    private func benchmarkEnd(at url: URL, timeout: TimeInterval) -> [String: String]? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: url) {
                for line in data.split(separator: UInt8(ascii: "\n")) {
                    guard
                        let event = (try? JSONSerialization.jsonObject(with: Data(line)))
                            as? [String: Any],
                        let name = event["event"] as? String,
                        name == "benchmark.done" || name == "benchmark.failed",
                        let fields = event["fields"] as? [String: String]
                    else { continue }
                    return fields
                }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }

    private static let article = """
    The quiet reader

    A reader listens to a long article about careful listening while the paper moves slowly through quiet rooms. Every word waits for its turn in the order that the author chose, with patience and small details that matter more than grand claims.

    The article out-argues its own summary. It does not hurry. A sentence opens, turns once, and closes on a smaller word than it began with. The reader follows the wash and lets the voice carry the line.

    Some paragraphs are short. Others run longer, with commas, abbreviations such as Dr. and U.S., decimals such as 3.5, and a pause that asks the reader to wait. The point is not speed. The point is that the next word arrives before the reader wonders where the voice went.

    When the reader pauses, the room holds still. When the reader plays again, the voice resumes at the same word. A scrub moves the highlight and the voice follows on release. A lookup opens a card, and the card closes back to the place it came from.

    This text exists only for the benchmark. It is long enough to open the reader, short enough to run many times, and plain enough that every run measures the same plan.
    """
}
#endif
