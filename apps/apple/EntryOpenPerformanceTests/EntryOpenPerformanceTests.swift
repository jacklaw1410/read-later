import Foundation
import ReadLaterCore
import ReadLaterUI
import XCTest

final class EntryOpenPerformanceTests: XCTestCase {
    private static let fixtureTitle = "Long Article Performance Fixture"
    private static let fixtureBlockCount = "480"

    private var app: XCUIApplication!
    private var directory: URL!
    private var store: URL!
    private var warmups = 2
    private var measured = 10

    override func setUpWithError() throws {
        try super.setUpWithError()
        warmups = max(0, Self.integerEnvironment("READ_LATER_BENCH_WARMUPS", fallback: 2))
        measured = max(1, Self.integerEnvironment("READ_LATER_BENCH_ITERATIONS", fallback: 10))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-entry-open-\(UUID().uuidString)", isDirectory: true)
        store = directory.appendingPathComponent("store", isDirectory: true)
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
        store = nil
        super.tearDown()
    }

    func testEntryOpenPerformance() {
        defer { publishTelemetry() }
        let preflights = max(1, warmups)
        for index in 0 ..< preflights {
            prepareEntry()
            openFromEntry()
            if index == 0 {
                verifyFixtureTelemetry()
            }
            closeReader()
        }

        let metrics = EntryOpenMetricKind.allCases.map {
            EntryOpenMetric(directory: directory, kind: $0)
        }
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
        // Wait for the app's first-frame event before querying the reader
        // accessibility tree. Walking that tree during load runs on the app's
        // main thread and would perturb the measured open.
        XCTAssertTrue(
            pollFirstFrame(after: firstFramesBefore, timeout: 60),
            "the Reader never reported its first frame"
        )
        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(
            title.waitForExistence(timeout: 60),
            "the Reader did not open the long-article entry fixture"
        )
        XCTAssertEqual(
            JourneySteps.displayed(title), Self.fixtureTitle,
            "the Reader opened a different document"
        )
    }

    private func verifyFixtureTelemetry() {
        let events = telemetryEvents()
        let parsed = events.last { $0.event == TelemetryName.extractParsed }
        XCTAssertEqual(
            parsed?.fields["blocks"], Self.fixtureBlockCount,
            "the entry fixture did not extract to 480 reader blocks"
        )
        XCTAssertTrue(
            events.contains { $0.event == TelemetryName.fetchBodyDone },
            "the entry fixture did not use the fetch path"
        )
        XCTAssertTrue(
            events.contains { $0.event == TelemetryName.planReady },
            "the entry fixture did not use the plan path"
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
        readEntryTelemetry(directory)
    }

    private func publishTelemetry() {
        let telemetryURL = directory.appendingPathComponent(TelemetryLog.defaultFileName)
        guard let telemetry = try? Data(contentsOf: telemetryURL) else { return }
        let attachment = XCTAttachment(data: telemetry, uniformTypeIdentifier: "public.jsonl")
        attachment.name = "entry-telemetry.jsonl"
        attachment.lifetime = .keepAlways
        XCTContext.runActivity(named: "entry telemetry") { activity in
            activity.add(attachment)
        }
        if let out = Self.environment("READ_LATER_BENCH_ENTRY_TELEMETRY_OUT") {
            let url = URL(fileURLWithPath: out)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? telemetry.write(to: url)
        }
    }

    private static func environment(_ name: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        for key in ["TEST_RUNNER_\(name)", "TESTRUNNER_\(name)", name] {
            if let value = env[key], !value.isEmpty { return value }
        }
        return nil
    }

    private static func integerEnvironment(_ name: String, fallback: Int) -> Int {
        let env = ProcessInfo.processInfo.environment
        return env["TEST_RUNNER_\(name)"].flatMap(Int.init)
            ?? env["TESTRUNNER_\(name)"].flatMap(Int.init)
            ?? env[name].flatMap(Int.init)
            ?? fallback
    }
}

private enum EntryOpenMetricKind: String, CaseIterable {
    case active = "app.readlater.reader.open.active"
    case total = "app.readlater.reader.open.total"
    case hold = "app.readlater.reader.open.hold"

    var displayName: String {
        switch self {
        case .active: return "Reader Open Active"
        case .total: return "Reader Open Total"
        case .hold: return "Reader Open Ready Hold"
        }
    }
}

private final class EntryOpenMetric: NSObject, XCTMetric {
    private static let isoStyle: Date.ISO8601FormatStyle =
        .iso8601.year().month().day().time(includingFractionalSeconds: true)

    private let directory: URL
    private let kind: EntryOpenMetricKind
    private var started: Date?
    private var stopped: Date?

    init(directory: URL, kind: EntryOpenMetricKind) {
        self.directory = directory
        self.kind = kind
        super.init()
    }

    func copy(with zone: NSZone? = nil) -> Any {
        EntryOpenMetric(directory: directory, kind: kind)
    }

    func willBeginMeasuring() {
        started = Date()
    }

    func didStopMeasuring() {
        stopped = Date()
    }

    func reportMeasurements(
        from startTime: XCTPerformanceMeasurementTimestamp,
        to endTime: XCTPerformanceMeasurementTimestamp
    ) throws -> [XCTPerformanceMeasurement] {
        guard let started, let stopped else {
            throw Self.failure(code: 1, "entry open measurement was not bracketed by the metric lifecycle")
        }
        let start = Self.isoStyle.format(started)
        let end = Self.isoStyle.format(stopped)
        let deadline = Date().addingTimeInterval(5)
        var values: (active: Double, total: Double, hold: Double)?
        repeat {
            let events = readEntryTelemetry(directory).filter {
                [
                    TelemetryName.readerOpenBegin,
                    TelemetryName.readerOpenHoldStart,
                    TelemetryName.readerOpenHoldEnd,
                    TelemetryName.readerFirstFrame,
                    TelemetryName.readerOpenAbort,
                ].contains($0.event) && $0.iso >= start && $0.iso <= end
            }
            switch Self.measure(events) {
            case .success(let measured):
                values = measured
            case .failure(.incomplete):
                break
            case .failure(.malformed(let detail)):
                throw Self.failure(code: 3, detail)
            }
            if values != nil || Date() >= deadline { break }
            Thread.sleep(forTimeInterval: 0.1)
        } while true
        guard let values else {
            throw Self.failure(code: 2, "no complete entry open attempt in measured interval \(start)...\(end)")
        }
        let value: Double
        switch kind {
        case .active: value = values.active
        case .total: value = values.total
        case .hold: value = values.hold
        }
        return [
            XCTPerformanceMeasurement(
                identifier: kind.rawValue,
                displayName: kind.displayName,
                doubleValue: value,
                unitSymbol: "s"
            )
        ]
    }

    private enum MeasureError: Error {
        case incomplete
        case malformed(String)
    }

    private static func measure(
        _ events: [TelemetryEvent]
    ) -> Result<(active: Double, total: Double, hold: Double), MeasureError> {
        let begins = events.filter { $0.event == TelemetryName.readerOpenBegin }
        let aborted = Set(events.filter { $0.event == TelemetryName.readerOpenAbort }.compactMap {
            $0.fields["attempt"]
        })
        let frames = events.filter { $0.event == TelemetryName.readerFirstFrame }
        var completed: [(start: TelemetryEvent, frame: TelemetryEvent, attempt: String)] = []
        for begin in begins {
            guard let attempt = begin.fields["attempt"], !aborted.contains(attempt) else { continue }
            guard let frame = frames.first(where: { $0.fields["attempt"] == attempt }) else { continue }
            completed.append((begin, frame, attempt))
        }
        if completed.isEmpty { return .failure(.incomplete) }
        guard completed.count == 1 else {
            return .failure(.malformed("found \(completed.count) complete entry opens; expected one"))
        }
        let open = completed[0]
        let total = open.frame.t - open.start.t
        guard total > 0 else {
            return .failure(.malformed("first frame was not after the entry tap"))
        }
        let holdStarts = events.filter {
            $0.event == TelemetryName.readerOpenHoldStart && $0.fields["attempt"] == open.attempt
        }
        let holdEnds = events.filter {
            $0.event == TelemetryName.readerOpenHoldEnd && $0.fields["attempt"] == open.attempt
        }
        guard holdStarts.count == holdEnds.count, holdStarts.count <= 1 else {
            return .failure(.malformed("unpaired ready hold events for entry open attempt"))
        }
        var hold = 0.0
        if let holdStart = holdStarts.first, let holdEnd = holdEnds.first {
            hold = holdEnd.t - holdStart.t
            guard hold >= 0 else {
                return .failure(.malformed("ready hold ended before it started"))
            }
        }
        let active = total - hold
        guard active >= 0 else {
            return .failure(.malformed("ready hold exceeded total entry open time"))
        }
        return .success((active: active, total: total, hold: hold))
    }

    private static func failure(code: Int, _ message: String) -> NSError {
        NSError(
            domain: "app.readlater.reader.open.metric",
            code: code,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}

private func readEntryTelemetry(_ directory: URL) -> [TelemetryEvent] {
    let url = directory.appendingPathComponent(TelemetryLog.defaultFileName)
    guard let data = try? Data(contentsOf: url),
          let text = String(data: data, encoding: .utf8)
    else { return [] }
    let decoder = JSONDecoder()
    return text.split(separator: "\n").compactMap {
        try? decoder.decode(TelemetryEvent.self, from: Data($0.utf8))
    }
}
