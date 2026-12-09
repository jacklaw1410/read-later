import Foundation
import ReadLaterCore
import ReadLaterUI
import XCTest

final class InteractionPerformanceTests: XCTestCase {
    private let pace = 120

    func testDeveloperInteractionDriverCompletes() throws {
        let fixture = try Self.fixtureText()
        let warmups = Self.integerEnvironment("READ_LATER_BENCH_WARMUPS", fallback: 1)
        let measured = Self.integerEnvironment("READ_LATER_BENCH_ITERATIONS", fallback: 20)
        guard warmups >= 0 else {
            XCTFail("READ_LATER_BENCH_WARMUPS must be zero or greater; got \(warmups)")
            return
        }
        guard measured > 0 else {
            XCTFail("READ_LATER_BENCH_ITERATIONS must be greater than zero; got \(measured)")
            return
        }
        let iterations = warmups + measured
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-interactions-\(UUID().uuidString)", isDirectory: true)
        let store = directory.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let app = XCUIApplication()
        app.launchArguments = [
            "--debug.seedTextB64=\(Data(fixture.utf8).base64EncodedString())",
            "--debug.voice=scripted",
            "--debug.voice-pace=\(pace)",
            "--debug.interactions=\(iterations)",
            "--debug.warmups=\(warmups)",
            "--debug.telemetryDir=\(directory.path)",
            "--debug.storeDir=\(store.path)",
        ]
        defer {
            app.terminate()
            try? FileManager.default.removeItem(at: directory)
        }

        app.launch()
        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: 30),
            "the Developer app did not reach the foreground"
        )
        let reader = app.descendants(matching: .any)[AccessibilityID.readerTitle]
        XCTAssertTrue(
            reader.waitForExistence(timeout: 20),
            "the seeded article did not open in the reader"
        )

        let events = waitForRun(in: directory, timeout: 180)
        try assertRun(
            events,
            fixture: fixture,
            warmups: warmups,
            measured: measured,
            iterations: iterations
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: store.appendingPathComponent("store.sqlite").path),
            "the run did not use the requested store directory"
        )
    }

    private func assertRun(
        _ events: [TelemetryEvent],
        fixture: String,
        warmups: Int,
        measured: Int,
        iterations: Int
    ) throws {
        let failed = events.filter { $0.event == TelemetryName.benchmarkFailed }
        XCTAssertTrue(
            failed.isEmpty,
            "the driver failed: \(failed.first?.fields["reason"] ?? "unknown")"
        )
        let done = events.filter { $0.event == TelemetryName.benchmarkDone }
        XCTAssertEqual(done.count, 1, "the run did not record exactly one completion")
        let run = try XCTUnwrap(done.first)
        XCTAssertEqual(run.fields["outcome"], "ok")
        XCTAssertEqual(run.fields["iterations"], String(iterations))
        XCTAssertEqual(run.fields["warmup"], String(warmups))
        XCTAssertEqual(run.fields["measured"], String(measured))
        XCTAssertEqual(run.fields["voice"], "scripted")
        XCTAssertEqual(run.fields["pace"], String(pace))

        let plan = try XCTUnwrap(PasteLoader.document(from: fixture, title: nil))
        let planReady = events.filter { $0.event == TelemetryName.planReady }
        XCTAssertTrue(
            planReady.contains { $0.fields["words"] == String(plan.plan.spokenWords) },
            "the run did not plan the fixture text"
        )

        XCTAssertNotEqual(
            warmups,
            3,
            "READ_LATER_BENCH_WARMUPS must differ from the three-warm-up default"
        )
        let kinds = ["play", "speed.apply", "pause", "scrub", "lookup.hit", "lookup.miss"]
        let interactions = events.filter { $0.event == TelemetryName.benchmarkInteraction }
        for kind in kinds {
            XCTAssertEqual(
                interactions.filter { $0.fields["kind"] == kind }.count,
                iterations,
                "the run did not record every \(kind) sample"
            )
        }
        let warmupRows = interactions.filter { $0.fields["warmup"] == "1" }
        XCTAssertEqual(
            warmupRows.count,
            warmups * kinds.count,
            "the run did not record every warm-up"
        )
        XCTAssertEqual(
            Set(warmupRows.compactMap { $0.fields["iteration"] }),
            Set((0 ..< warmups).map(String.init)),
            "the run recorded another warm-up set"
        )
        let measuredRows = interactions.filter { $0.fields["warmup"] == "0" }
        XCTAssertEqual(
            measuredRows.count,
            measured * kinds.count,
            "the run did not exclude warm-ups from the measured samples"
        )
        XCTAssertEqual(
            Set(measuredRows.compactMap { $0.fields["iteration"] }),
            Set((warmups ..< iterations).map(String.init)),
            "the run recorded measured samples in another set"
        )
        for event in interactions {
            XCTAssertEqual(event.fields["voice"], "scripted", "an interaction used another voice")
            XCTAssertEqual(event.fields["pace"], String(pace), "an interaction used another pace")
            XCTAssertEqual(event.fields["outcome"], "ok", "an interaction did not complete")
        }

        let closes = events.filter { $0.event == TelemetryName.cardClose }
        XCTAssertEqual(closes.count, iterations * 2, "every lookup card did not close")
    }

    private func waitForRun(in directory: URL, timeout: TimeInterval) -> [TelemetryEvent] {
        let url = directory.appendingPathComponent(TelemetryLog.defaultFileName)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var events: [TelemetryEvent] = []
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let data = try? Data(contentsOf: url),
               let text = String(data: data, encoding: .utf8) {
                events = Self.decode(text)
                if events.contains(where: {
                    $0.event == TelemetryName.benchmarkDone
                        || $0.event == TelemetryName.benchmarkFailed
                }) {
                    return events
                }
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return events
    }

    private static func integerEnvironment(_ name: String, fallback: Int) -> Int {
        ProcessInfo.processInfo.environment[name].flatMap(Int.init) ?? fallback
    }

    private static func decode(_ text: String) -> [TelemetryEvent] {
        let decoder = JSONDecoder()
        return text.split(separator: "\n").compactMap {
            try? decoder.decode(TelemetryEvent.self, from: Data($0.utf8))
        }
    }

    private static func fixtureText() throws -> String {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 4 {
            root.deleteLastPathComponent()
        }
        return try String(
            contentsOf: root.appendingPathComponent("fixtures/bench/interaction.txt"),
            encoding: .utf8
        )
    }
}
