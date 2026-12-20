import Foundation
import ReadLaterCore
import ReadLaterUI
import XCTest

/// Reader-open gate. The app emits one `reader.open` signpost interval from
/// the open operation through the first painted Reader frame; this UI test
/// drives the real library-to-Reader path over the long-article fixture and
/// measures that interval alone.
final class ReaderOpenPerformanceTests: XCTestCase {
    private static let fixtureTitle = "Long Article Performance Fixture"

    private var app: XCUIApplication!
    private var directory: URL!
    private var store: URL!
    private var warmups = 2
    private var measured = 10

    override func setUpWithError() throws {
        warmups = max(0, Self.integerEnvironment("READ_LATER_BENCH_WARMUPS", fallback: 2))
        measured = max(1, Self.integerEnvironment("READ_LATER_BENCH_ITERATIONS", fallback: 10))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-reader-open-\(UUID().uuidString)", isDirectory: true)
        store = directory.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        XCUIApplication(bundleIdentifier: "app.readlater.reader").terminate()
        app = AppLauncher.launch(extraArguments: [
            "--debug.article=long-article-fixture",
            "--debug.voice=scripted",
            "--debug.telemetryDir=\(directory.path)",
            "--debug.storeDir=\(store.path)",
        ])
        XCTAssertTrue(
            app.buttons[AccessibilityID.entryLibrary].waitForExistence(timeout: Waits.screen),
            "the entry screen did not appear with the long-article fixture"
        )
    }

    override func tearDown() {
        app?.terminate()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        app = nil
        directory = nil
        store = nil
        super.tearDown()
    }

    func testReaderOpenPerformance() {
        for _ in 0 ..< warmups {
            prepareLibrary()
            openThroughLibrary()
            closeReader()
        }

        let options = XCTMeasureOptions()
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        options.iterationCount = measured
        let metric = XCTOSSignpostMetric(
            subsystem: "app.readlater",
            category: "interaction",
            name: "reader.open"
        )
        measure(metrics: [metric], options: options) {
            prepareLibrary()
            startMeasuring()
            openThroughLibrary()
            stopMeasuring()
        }
    }

    private func prepareLibrary() {
        if app.buttons[AccessibilityID.readerBack].exists {
            closeReader()
        }
        let library = app.buttons[AccessibilityID.entryLibrary]
        XCTAssertTrue(library.waitForExistence(timeout: Waits.screen), "the entry screen did not appear")
        JourneySteps.tap(app, library)
        let row = JourneySteps.texts(app, id: Self.fixtureTitle)
        XCTAssertTrue(row.waitForExistence(timeout: Waits.screen), "the long-article fixture row is missing")
    }

    private func openThroughLibrary() {
        let firstFramesBefore = telemetryEvents().filter {
            $0.event == TelemetryName.readerFirstFrame
        }.count
        let row = JourneySteps.texts(app, id: Self.fixtureTitle)
        XCTAssertTrue(row.waitForExistence(timeout: Waits.screen), "the long-article fixture row is missing")
        JourneySteps.tap(app, row)

        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(title.waitForExistence(timeout: 60), "the Reader did not open the long-article fixture")
        XCTAssertEqual(
            JourneySteps.displayed(title), Self.fixtureTitle,
            "the long-article fixture is not the open article"
        )
        XCTAssertTrue(
            pollFirstFrame(after: firstFramesBefore, timeout: 15),
            "reader.first_frame was not recorded after Reader open"
        )
    }

    private func closeReader() {
        let back = app.buttons[AccessibilityID.readerBack]
        XCTAssertTrue(back.waitForExistence(timeout: Waits.screen), "the Reader did not open")
        JourneySteps.tap(app, back)
        XCTAssertTrue(
            app.buttons[AccessibilityID.entryLibrary].waitForExistence(timeout: Waits.screen),
            "entry did not return after closing the Reader"
        )
    }

    private func pollFirstFrame(after count: Int, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let current = telemetryEvents().filter {
                $0.event == TelemetryName.readerFirstFrame
            }.count
            if current > count { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return telemetryEvents().filter {
            $0.event == TelemetryName.readerFirstFrame
        }.count > count
    }

    private func telemetryEvents() -> [TelemetryEvent] {
        readTelemetryEvents(directory)
    }

    private static func integerEnvironment(_ name: String, fallback: Int) -> Int {
        let env = ProcessInfo.processInfo.environment
        return env["TEST_RUNNER_\(name)"].flatMap(Int.init)
            ?? env[name].flatMap(Int.init)
            ?? fallback
    }
}
