import XCTest

final class LaunchOptionsTests: XCTestCase {
    func test_parserAppliesNonDefaultPace() {
        let options = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.voice=scripted",
            "--debug.voice-pace=120",
        ])

        XCTAssertEqual(options.voice, .scripted(millisecondsPerWord: 120))
        XCTAssertTrue(options.warnings.isEmpty, "unexpected warnings: \(options.warnings)")
    }

    func test_parserAcceptsSlowPaceForDeterministicPause() {
        let options = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.voice=scripted",
            "--debug.voice-pace=60000",
        ])

        XCTAssertEqual(options.voice, .scripted(millisecondsPerWord: 60000))
        XCTAssertTrue(options.warnings.isEmpty, "unexpected warnings: \(options.warnings)")
    }

    func test_parserReadsSnapshotDirectory() {
        let options = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.snapshot=/tmp/rlsnap",
        ])

        XCTAssertEqual(options.snapshotDirectory, "/tmp/rlsnap")
        XCTAssertTrue(options.warnings.isEmpty, "unexpected warnings: \(options.warnings)")
    }

    func test_parserIgnoresEmptySnapshotDirectory() {
        let options = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.snapshot=",
        ])

        XCTAssertNil(options.snapshotDirectory)
        XCTAssertEqual(options.warnings, ["ignored snapshot: the value is empty"])
    }

    func test_parserReadsEntryFixture() {
        let options = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.entryFixture=long-article-fixture",
        ])

        XCTAssertEqual(options.entryFixture, .longArticleFixture)
        XCTAssertEqual(options.entryFixture?.url.absoluteString, LongArticleFixture.url.absoluteString)
        XCTAssertTrue(options.warnings.isEmpty, "unexpected warnings: \(options.warnings)")
    }

    func test_parserRejectsUnknownEntryFixture() {
        let options = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.entryFixture=missing",
        ])

        XCTAssertNil(options.entryFixture)
        XCTAssertEqual(
            options.warnings,
            ["ignored entryFixture=missing: expected long-article-fixture"]
        )
    }
}
