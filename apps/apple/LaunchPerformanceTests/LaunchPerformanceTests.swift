import ReadLaterUI
import XCTest

final class LaunchPerformanceTests: XCTestCase {
    private static let iterations = 10

    func testLaunchPerformance() throws {
        let metric = XCTOSSignpostMetric(
            subsystem: "app.readlater",
            category: "ttfw",
            name: "launch"
        )
        let options = XCTMeasureOptions()
        options.iterationCount = Self.iterations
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
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline && !entry.exists && !reader.exists {
                Thread.sleep(forTimeInterval: 0.05)
            }
            XCTAssertTrue(
                entry.exists || reader.exists,
                "the app did not present its first surface"
            )
            Thread.sleep(forTimeInterval: 0.2)
            app.terminate()
        }
    }
}
