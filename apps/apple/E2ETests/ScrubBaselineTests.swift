import Foundation
import ReadLaterCore
import ReadLaterUI
import XCTest

/// #184 measurement port for the pre-#107 base (57400b6). This file exists
/// only on the throwaway measurement branch: it drives the same stepwise
/// scrub act as the current-main interaction harness (repeated vertical
/// drags on `readerProgress`, tap-to-seek fallback recorded in the drag
/// report) against the base app, whose body counters ride the same
/// telemetry file so the Rust `scrubbaseline` tool segments both sides
/// identically. The base tree predates the interaction-performance
/// bundle, the Developer configuration, and the #106 scroll surface, so
/// this leg runs Debug and reports no scroll segment.
final class ScrubBaselineTests: XCTestCase {
    private var app: XCUIApplication!
    private var directory: URL!
    private var dragReport: [DragIteration] = []
    private var scrubForwardNext = true
    private var warmups = 2
    private var measured = 10

    private struct DragIteration: Codable {
        var iteration: Int
        var dragsAttempted: Int
        var dragsCommitted: Int
        var scrubBegins: Int
        var previewSnapshots: Int
        var fellBackToTap: Bool
    }

    override func setUpWithError() throws {
        warmups = max(0, Self.integerEnvironment("READ_LATER_BENCH_WARMUPS", fallback: 2))
        measured = max(1, Self.integerEnvironment("READ_LATER_BENCH_ITERATIONS", fallback: 10))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-scrub-base-\(UUID().uuidString)", isDirectory: true)
        let store = directory.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCUIApplication(bundleIdentifier: "app.readlater.reader").terminate()
        app = AppLauncher.launch(extraArguments: [
            "--debug.article=reader-presentation-fixture",
            "--debug.voice=scripted",
            "--debug.voice-pace=2000",
            "--debug.telemetryDir=\(directory.path)",
            "--debug.storeDir=\(store.path)",
            "--debug.bodyCounters=1",
        ])
        openFixture(app)
    }

    override func tearDownWithError() throws {
        publishOutputs()
        app?.terminate()
        app = nil
    }

    func testStepwiseScrubBaseline() {
        for _ in 0 ..< (warmups + measured) {
            ensurePlaying(app)
            scrubAct(app)
        }
        XCTAssertFalse(dragReport.isEmpty, "no scrub iteration ran")
        XCTAssertGreaterThan(
            dragReport.map(\.dragsCommitted).reduce(0, +), 0,
            "no scrub drag committed on this venue")
    }

    // MARK: - Acts

    private func scrubAct(_ app: XCUIApplication) {
        let progress = app.descendants(matching: .any)[AccessibilityID.readerProgress]
        XCTAssertTrue(
            progress.waitForExistence(timeout: Waits.screen),
            "the reading progress element is missing")
        let eventsBefore = telemetryEvents()
        let commitsBefore = eventsBefore.filter { $0.event == TelemetryName.scrubCommit }.count
        let beginsBefore = eventsBefore.filter { $0.event == TelemetryName.scrubBegin }.count
        let previewsBefore = eventsBefore.filter {
            $0.event == TelemetryName.bodyCounters && $0.fields["segment"] == "scrubPreview"
        }.count
        let sweep: [CGFloat] = scrubForwardNext ? [0.08, 0.24, 0.40, 0.56, 0.72] : [0.72, 0.56, 0.40, 0.24, 0.08]
        scrubForwardNext.toggle()
        JourneySteps.front(app)
        var dragsLanded = 0
        var fellBackToTap = false
        for index in 0 ..< (sweep.count - 1) {
            let start = progress.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: sweep[index]))
            let end = progress.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: sweep[index + 1]))
            #if os(macOS)
            start.click(forDuration: 0.1, thenDragTo: end)
            #else
            start.press(forDuration: 0.1, thenDragTo: end)
            #endif
            let landed = pollTelemetry(timeout: 3) {
                $0.filter { $0.event == TelemetryName.scrubCommit }.count > commitsBefore + dragsLanded
            }
            if landed {
                dragsLanded += 1
            } else if dragsLanded == 0 {
                fellBackToTap = true
                let coordinate = progress.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.5, dy: sweep[sweep.count - 1]))
                #if os(macOS)
                coordinate.click()
                #else
                coordinate.tap()
                #endif
                _ = pollTelemetry(timeout: Waits.state) {
                    $0.filter { $0.event == TelemetryName.scrubCommit }.count > commitsBefore
                }
                break
            } else {
                break
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
        let eventsAfter = telemetryEvents()
        dragReport.append(DragIteration(
            iteration: dragReport.count,
            dragsAttempted: fellBackToTap ? 1 : (dragsLanded == sweep.count - 1 ? dragsLanded : dragsLanded + 1),
            dragsCommitted: eventsAfter.filter { $0.event == TelemetryName.scrubCommit }.count - commitsBefore,
            scrubBegins: eventsAfter.filter { $0.event == TelemetryName.scrubBegin }.count - beginsBefore,
            previewSnapshots: eventsAfter.filter {
                $0.event == TelemetryName.bodyCounters && $0.fields["segment"] == "scrubPreview"
            }.count - previewsBefore,
            fellBackToTap: fellBackToTap))
        XCTAssertTrue(
            eventsAfter.filter { $0.event == TelemetryName.scrubCommit }.count > commitsBefore,
            "the scrub did not commit")
    }

    private func ensurePlaying(_ app: XCUIApplication) {
        let play = app.buttons[AccessibilityID.readerPlayPause]
        XCTAssertTrue(play.waitForExistence(timeout: Waits.screen), "the play button is missing")
        if play.label == "Pause" { return }
        XCTAssertEqual(play.label, "Play", "the reader is not in a playable state")
        JourneySteps.tap(app, play)
        if pollLabel("Pause", on: play, timeout: 2) { return }
        JourneySteps.tap(app, play)
        XCTAssertTrue(pollLabel("Pause", on: play, timeout: Waits.state), "playback did not start")
    }

    private func pollLabel(_ expected: String, on element: XCUIElement, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "label == %@", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func openFixture(_ app: XCUIApplication) {
        let library = app.buttons[AccessibilityID.entryLibrary]
        XCTAssertTrue(library.waitForExistence(timeout: Waits.screen), "the entry screen did not appear")
        JourneySteps.tap(app, library)
        let row = JourneySteps.texts(app, id: "Reader Presentation Fixture")
        XCTAssertTrue(row.waitForExistence(timeout: Waits.screen), "the fixture row is missing")
        JourneySteps.tap(app, row)
        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(title.waitForExistence(timeout: Waits.screen), "the reader did not open")
        XCTAssertEqual(
            JourneySteps.displayed(title), "Reader Presentation Fixture",
            "the reader presentation fixture is not the open article")
    }

    // MARK: - Outputs

    private func publishOutputs() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(dragReport) {
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            attachment.name = "scrub-drag-report.json"
            attachment.lifetime = .keepAlways
            XCTContext.runActivity(named: "scrub drag report") { activity in
                activity.add(attachment)
            }
            if let out = Self.environment("READ_LATER_BENCH_DRAG_REPORT_OUT") {
                let url = URL(fileURLWithPath: out)
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url)
            }
        }
        let telemetryURL = directory.appendingPathComponent(TelemetryLog.defaultFileName)
        if let telemetry = try? Data(contentsOf: telemetryURL) {
            let raw = XCTAttachment(data: telemetry, uniformTypeIdentifier: "public.jsonl")
            raw.name = "interaction-telemetry.jsonl"
            raw.lifetime = .keepAlways
            XCTContext.runActivity(named: "interaction telemetry") { activity in
                activity.add(raw)
            }
            if let out = Self.environment("READ_LATER_BENCH_TELEMETRY_OUT") {
                let url = URL(fileURLWithPath: out)
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? telemetry.write(to: url)
            }
        }
    }

    private func pollTelemetry(
        timeout: TimeInterval, where predicate: ([TelemetryEvent]) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate(telemetryEvents()) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return predicate(telemetryEvents())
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

    private static func environment(_ name: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        for key in ["TEST_RUNNER_\(name)", "TESTRUNNER_\(name)", name] {
            let value = env[key]
            if value?.isEmpty == false { return value }
        }
        return nil
    }

    private static func integerEnvironment(_ name: String, fallback: Int) -> Int {
        let env = ProcessInfo.processInfo.environment
        return env["TEST_RUNNER_\(name)"].flatMap(Int.init)
            ?? env[name].flatMap(Int.init)
            ?? fallback
    }
}
