#if os(macOS)
import Foundation
import ReadLaterUI
import XCTest

/// `--debug.storeDir` is the only launch-surface key whose effect is a
/// filesystem outcome, so launch it end to end: the seeded article must
/// land in the requested store, the reset must clear a stale entry at
/// the database path, and no other file in the directory may be deleted.
/// Interaction counts are no longer launch flags (the XCUITest harness
/// counts them), so nothing here drives the reader beyond opening it.
final class LaunchSurfaceTests: XCTestCase {
    func test_storeDirSeedsAndOpensTheArticle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-launch-\(UUID().uuidString)", isDirectory: true)
        let store = root.appendingPathComponent("store", isDirectory: true)
        let telemetry = root.appendingPathComponent("telemetry", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storeFile = store.appendingPathComponent("store.sqlite")
        let sentinel = store.appendingPathComponent("keep.txt")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        // A stale entry at the database path. A skipped reset leaves it in
        // place and the store cannot open.
        try FileManager.default.createDirectory(at: storeFile, withIntermediateDirectories: true)
        try Data().write(to: sentinel)

        let seed = Data(Self.article.utf8).base64EncodedString()
        let app = AppLauncher.launch(extraArguments: [
            "--debug.seedTextB64=\(seed)",
            "--debug.voice=scripted",
            "--debug.voice-pace=80",
            "--debug.telemetryDir=\(telemetry.path)",
            "--debug.storeDir=\(store.path)",
        ])
        defer { app.terminate() }

        JourneySteps.openLibraryRow(
            app,
            title: PasteLoader.derivedTitle(from: Self.article)
        )
        let play = app.buttons[AccessibilityID.readerPlayPause]
        XCTAssertTrue(
            play.waitForExistence(timeout: Waits.screen),
            "the seeded article did not open from the --debug.storeDir store"
        )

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
