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
}
