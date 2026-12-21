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

    func test_parserIgnoresEmptySnapshotDirectory() {
        let options = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.snapshot=",
        ])

        XCTAssertNil(options.snapshotDirectory)
        XCTAssertEqual(options.warnings, ["ignored snapshot: the value is empty"])
    }

    func test_parserReadsSnapshotAppearance() {
        let dark = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.snapshotAppearance=dark",
        ])
        XCTAssertEqual(dark.snapshotAppearance, .dark)
        XCTAssertTrue(dark.warnings.isEmpty, "unexpected warnings: \(dark.warnings)")

        let light = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.snapshotAppearance=light",
        ])
        XCTAssertEqual(light.snapshotAppearance, .light)
        XCTAssertTrue(light.warnings.isEmpty, "unexpected warnings: \(light.warnings)")

        let invalid = LaunchOptions(arguments: [
            "ReadLater",
            "--debug.snapshotAppearance=dim",
        ])
        XCTAssertNil(invalid.snapshotAppearance)
        XCTAssertEqual(
            invalid.warnings,
            ["ignored snapshotAppearance=dim: expected light or dark"]
        )
    }
}
