import Foundation
import XCTest
@testable import ReadLater

/// The benchmark surface must stay idle on a normal launch and parse only the
/// explicit `--benchmark.` arguments the runner passes.
final class BenchmarkLaunchTests: XCTestCase {
    func test_noArgumentsLeavesTheSurfaceIdle() {
        let options = BenchmarkLaunch.Options(arguments: ["ReadLater"])

        XCTAssertFalse(options.isActive)
        XCTAssertNil(options.fixtureText)
        XCTAssertNil(options.telemetryDirectory)
        XCTAssertNil(options.storeDirectory)
        XCTAssertEqual(options.warmups, BenchmarkLaunch.Options.defaultWarmups)
        XCTAssertEqual(options.iterations, BenchmarkLaunch.Options.defaultIterations)
    }

    func test_parsesTheRunnerArguments() {
        let text = Data("A short fixture.".utf8).base64EncodedString()
        let options = BenchmarkLaunch.Options(arguments: [
            "ReadLater",
            "--benchmark.textB64=\(text)",
            "--benchmark.voice=scripted",
            "--benchmark.pace=40",
            "--benchmark.warmups=2",
            "--benchmark.iterations=5",
            "--benchmark.telemetryDir=/tmp/readlater-interactions",
            "--benchmark.storeDir=/tmp/readlater-interactions/store",
        ])

        XCTAssertTrue(options.isActive)
        XCTAssertEqual(options.fixtureText, "A short fixture.")
        XCTAssertEqual(options.voice, .scripted)
        XCTAssertEqual(options.millisecondsPerWord, 40)
        XCTAssertEqual(options.warmups, 2)
        XCTAssertEqual(options.iterations, 5)
        XCTAssertEqual(options.telemetryDirectory?.path, "/tmp/readlater-interactions")
        XCTAssertEqual(options.storeDirectory?.path, "/tmp/readlater-interactions/store")
    }

    func test_badFixtureLeavesNoText() {
        let options = BenchmarkLaunch.Options(arguments: [
            "ReadLater",
            "--benchmark.textB64=not-base64",
        ])

        XCTAssertTrue(options.isActive)
        XCTAssertNil(options.fixtureText)
    }
}
