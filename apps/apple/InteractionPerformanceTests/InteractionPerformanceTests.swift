import Foundation
import ReadLaterCore
import ReadLaterUI
import XCTest

/// Release interaction runner. The app owns the seeded fixture, the scripted
/// voice and the waits; this test launches it and proves every recorded intent
/// completed. It attaches no XCTest metric yet.
final class InteractionPerformanceTests: XCTestCase {
    func testReleaseInteractionDriverCompletes() throws {
        let fixture = try Self.fixtureText()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-interactions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let app = XCUIApplication()
        app.launchArguments = [
            "--benchmark.textB64=\(Data(fixture.utf8).base64EncodedString())",
            "--benchmark.voice=scripted",
            "--benchmark.telemetryDir=\(directory.path)",
            "--benchmark.storeDir=\(directory.appendingPathComponent("store").path)",
        ]
        if let warmups = ProcessInfo.processInfo.environment["READ_LATER_BENCH_WARMUPS"] {
            app.launchArguments.append("--benchmark.warmups=\(warmups)")
        }
        if let iterations = ProcessInfo.processInfo.environment["READ_LATER_BENCH_ITERATIONS"] {
            app.launchArguments.append("--benchmark.iterations=\(iterations)")
        }
        defer {
            app.terminate()
            try? FileManager.default.removeItem(at: directory)
        }

        app.launch()
        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: 30),
            "the Release app did not reach the foreground"
        )
        let reader = app.descendants(matching: .any)[AccessibilityID.readerTitle]
        XCTAssertTrue(
            reader.waitForExistence(timeout: 20),
            "the seeded article did not open in the reader"
        )

        let events = waitForRun(in: directory, timeout: 90)
        assertRun(events)
    }

    private func assertRun(_ events: [TelemetryEvent]) {
        let failed = events.filter { $0.event == TelemetryName.benchmarkFailed }
        XCTAssertTrue(
            failed.isEmpty,
            "the driver failed: \(failed.first?.fields["reason"] ?? "unknown")"
        )

        let done = events.filter { $0.event == TelemetryName.benchmarkDone }
        XCTAssertEqual(done.count, 1, "the run did not record one benchmark.done")
        XCTAssertEqual(done.first?.fields["outcome"], "ok")
        let warmups = Int(done.first?.fields["warmups"] ?? "") ?? -1
        let iterations = Int(done.first?.fields["iterations"] ?? "") ?? -1
        XCTAssertGreaterThanOrEqual(warmups, 0, "the run did not record its warm-up count")
        XCTAssertGreaterThan(iterations, 0, "the run did not record a measured iteration count")

        let interactions = events.filter { $0.event == TelemetryName.benchmarkInteraction }
        let measured = interactionCounts(interactions, phase: "measured")
        for kind in ["play", "pause", "scrub", "lookup.hit", "lookup.miss"] {
            XCTAssertEqual(measured[kind], iterations, "missing measured \(kind) records")
        }
        XCTAssertEqual(
            measured["card.close"], iterations * 2,
            "each lookup needs a recorded card close"
        )

        let warm = interactionCounts(interactions, phase: "warmup")
        if warmups > 0 {
            for kind in ["play", "pause", "scrub", "lookup.hit", "lookup.miss"] {
                XCTAssertEqual(warm[kind], warmups, "missing warm-up \(kind) records")
            }
            XCTAssertEqual(warm["card.close"], warmups * 2)
        }

        let bad = interactions.filter { $0.fields["outcome"] != "ok" }
        XCTAssertTrue(
            bad.isEmpty,
            "an interaction did not complete: \(bad.first?.fields["kind"] ?? "unknown")"
        )

        let states: Set<String> = [
            TelemetryName.readerEntered,
            "speech.speaking",
            "speech.paused",
            TelemetryName.lookupHit,
            TelemetryName.lookupMiss,
            TelemetryName.cardShown,
            TelemetryName.cardClose,
        ]
        let recorded = Set(events.map(\.event))
        XCTAssertTrue(states.isSubset(of: recorded), "the run is missing a state mark")
    }

    private func interactionCounts(
        _ events: [TelemetryEvent],
        phase: String
    ) -> [String: Int] {
        var counts: [String: Int] = [:]
        for event in events where event.fields["phase"] == phase {
            guard let kind = event.fields["kind"] else { continue }
            counts[kind, default: 0] += 1
        }
        return counts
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
