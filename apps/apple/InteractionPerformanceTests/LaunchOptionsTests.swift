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

    func test_parserReadsSnapshotDirectory() {
        let options = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.snapshot=/tmp/rlsnap",
        ])

        XCTAssertEqual(options.snapshotDirectory, "/tmp/rlsnap")
        XCTAssertTrue(options.warnings.isEmpty, "unexpected warnings: \(options.warnings)")
    }

    func test_parserDefaultsBodyCountersOff() {
        let options = LaunchOptions(arguments: ["ReadLater"])
        XCTAssertFalse(options.bodyCountersEnabled)
    }

    func test_parserEnablesBodyCounters() {
        for value in ["1", "true", "on"] {
            let options = LaunchOptions(arguments: ["ReadLater", "--debug.bodyCounters=\(value)"])
            XCTAssertTrue(options.bodyCountersEnabled, "value \(value) should enable")
            XCTAssertTrue(options.warnings.isEmpty, "unexpected warnings: \(options.warnings)")
        }
        let off = LaunchOptions(arguments: ["ReadLater", "--debug.bodyCounters=0"])
        XCTAssertFalse(off.bodyCountersEnabled)
    }

    func test_parserIgnoresUnknownBodyCountersValue() {
        let options = LaunchOptions(arguments: ["ReadLater", "--debug.bodyCounters=yes"])
        XCTAssertFalse(options.bodyCountersEnabled)
        XCTAssertEqual(options.warnings, ["ignored bodyCounters=yes: expected 1, true or on"])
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
