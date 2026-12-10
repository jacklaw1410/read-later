import XCTest

final class LaunchOptionsTests: XCTestCase {
    func test_parserAppliesNonDefaultPaceAndWarmups() {
        let options = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.voice=scripted",
            "--debug.voice-pace=120",
            "--debug.warmups=1",
            "--debug.interactions=5",
        ])

        XCTAssertEqual(options.voice, .scripted(millisecondsPerWord: 120))
        XCTAssertEqual(options.warmupIterations, 1)
        XCTAssertEqual(options.interactionIterations, 5)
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
}
