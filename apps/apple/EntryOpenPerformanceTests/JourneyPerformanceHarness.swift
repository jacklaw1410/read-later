import Foundation
import ReadLaterCore
import ReadLaterUI
import XCTest

class JourneyPerformanceHarness: StagePerformanceHarness {
    private var app: XCUIApplication!
    private var directory: URL!
    private var warmups = 2
    private var measured = 10

    override func setUpWithError() throws {
        try super.setUpWithError()
        warmups = max(0, Self.integerEnvironment("READ_LATER_BENCH_WARMUPS", fallback: 2))
        measured = max(1, Self.integerEnvironment("READ_LATER_BENCH_ITERATIONS", fallback: 10))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-journey-\(UUID().uuidString)", isDirectory: true)
        let store = directory.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCUIApplication(bundleIdentifier: "app.readlater.reader").terminate()
        app = AppLauncher.launch(extraArguments: [
            "--debug.entryFixture=long-article-fixture",
            "--debug.telemetryDir=\(directory.path)",
            "--debug.storeDir=\(store.path)",
        ])
        XCTAssertTrue(
            app.buttons[AccessibilityID.entryOpen].waitForExistence(timeout: Waits.screen),
            "the entry screen did not appear"
        )
    }

    override func tearDown() {
        app?.terminate()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        app = nil
        directory = nil
        super.tearDown()
    }

    override func measureJourney(fixture label: String) throws {
        XCTAssertEqual(label, "long-article-480")
        for _ in 0 ..< max(1, warmups) {
            prepareEntry()
            openFromEntry()
            closeReader()
        }

        let metrics: [XCTMetric] = [
            XCTOSSignpostMetric(
                subsystem: "app.readlater",
                category: "interaction",
                name: "reader.open"
            ),
        ]
        let options = XCTMeasureOptions()
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        options.iterationCount = measured
        measure(metrics: metrics, options: options) {
            prepareEntry()
            startMeasuring()
            openFromEntry()
            stopMeasuring()
        }
    }

    private func prepareEntry() {
        if app.buttons[AccessibilityID.readerBack].exists {
            closeReader()
        }
        XCTAssertTrue(
            app.buttons[AccessibilityID.entryOpen].waitForExistence(timeout: Waits.screen),
            "the entry screen did not appear"
        )
        let field = app.textViews[AccessibilityID.entryLinkField]
        XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
        let value = (field.value as? String) ?? ""
        XCTAssertTrue(
            value.contains("fixture.readlater.invalid/long-article-fixture"),
            "the entry fixture link was not prefilled: \(value)"
        )
    }

    private func openFromEntry() {
        let open = app.buttons[AccessibilityID.entryOpen]
        XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "the Open button is missing")
        let firstFramesBefore = telemetryEvents().filter {
            $0.event == TelemetryName.readerFirstFrame
        }.count
        JourneySteps.tap(app, open)
        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(
            title.waitForExistence(timeout: 60),
            "the Reader did not open the long-article entry fixture"
        )
        XCTAssertEqual(
            JourneySteps.displayed(title), LongArticleFixture.title,
            "the Reader opened a different document"
        )
        XCTAssertTrue(
            pollFirstFrame(after: firstFramesBefore, timeout: 60),
            "the Reader never reported its first frame"
        )
    }

    private func closeReader() {
        let back = app.buttons[AccessibilityID.readerBack]
        XCTAssertTrue(back.waitForExistence(timeout: Waits.screen), "the reader Back button is missing")
        JourneySteps.tap(app, back)
        XCTAssertTrue(
            app.buttons[AccessibilityID.entryOpen].waitForExistence(timeout: Waits.screen),
            "the entry screen did not return after closing the reader"
        )
    }

    private func pollFirstFrame(after count: Int, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let frames = telemetryEvents().filter {
                $0.event == TelemetryName.readerFirstFrame
            }.count
            if frames > count { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return false
    }

    private func telemetryEvents() -> [TelemetryEvent] {
        let url = directory.appendingPathComponent(TelemetryLog.defaultFileName)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)
        else { return [] }
        let decoder = JSONDecoder()
        return text.split(separator: "\n").compactMap {
            try? decoder.decode(TelemetryEvent.self, from: Data($0.utf8))
        }
    }

    private static func integerEnvironment(_ name: String, fallback: Int) -> Int {
        let env = ProcessInfo.processInfo.environment
        return env["TEST_RUNNER_\(name)"].flatMap(Int.init)
            ?? env["TESTRUNNER_\(name)"].flatMap(Int.init)
            ?? env[name].flatMap(Int.init)
            ?? fallback
    }
}
