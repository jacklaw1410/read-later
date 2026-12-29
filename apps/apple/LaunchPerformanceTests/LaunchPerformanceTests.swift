import ReadLaterUI
import XCTest

final class LaunchPerformanceTests: XCTestCase {
    private static func integerEnvironment(_ name: String, fallback: Int) -> Int {
        let env = ProcessInfo.processInfo.environment
        return env["TEST_RUNNER_\(name)"].flatMap(Int.init)
            ?? env["TESTRUNNER_\(name)"].flatMap(Int.init)
            ?? env[name].flatMap(Int.init)
            ?? fallback
    }

    func testLaunchPerformance() throws {
        let metric = XCTOSSignpostMetric(
            subsystem: "app.readlater",
            category: "ttfw",
            name: "launch"
        )
        let options = XCTMeasureOptions()
        options.iterationCount = max(
            1, Self.integerEnvironment("READ_LATER_BENCH_ITERATIONS", fallback: 10))
        measure(metrics: [metric], options: options) {
            let app = XCUIApplication()
            app.launchArguments = []
            app.terminate()
            app.launch()
            XCTAssertTrue(
                app.wait(for: .runningForeground, timeout: 30),
                "the app did not reach the foreground"
            )
            let entry = app.descendants(matching: .any)[AccessibilityID.entryStrip]
            let reader = app.descendants(matching: .any)[AccessibilityID.readerTitle]
            var surfaced = false
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                if entry.exists || reader.exists {
                    surfaced = true
                    break
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            XCTAssertTrue(surfaced, "the app did not present its first surface")
            Thread.sleep(forTimeInterval: 0.2)
            app.terminate()
        }
    }
}
