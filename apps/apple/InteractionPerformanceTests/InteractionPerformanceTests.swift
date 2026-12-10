import Foundation
import ReadLaterCore
import ReadLaterUI
import XCTest

final class InteractionPerformanceTests: XCTestCase {
    private let pace = 80

    func testDeveloperInteractionDriverCompletes() throws {
        let fixture = try Self.fixtureText()
        let warmups = Self.integerEnvironment("READ_LATER_BENCH_WARMUPS", fallback: 3)
        let measured = Self.integerEnvironment("READ_LATER_BENCH_ITERATIONS", fallback: 20)
        let counts: InteractionCounts
        do {
            counts = try InteractionCounts(warmups: warmups, measured: measured)
        } catch {
            XCTFail("invalid interaction counts: \(error)")
            return
        }
        let iterations = counts.iterations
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
        // Frame counters are diagnostics (#126, #174): publish them before
        // the defer deletes the telemetry directory. Warn-only: a failure
        // here never fails the run.
        publishFrameCounters(events, warmups: warmups, measured: measured, in: directory)
    }

    /// Tap/scrub (and speed/playback) frames-over-budget counts, computed
    /// with the legacy judge's rules (`tools/telemetrybench` `frame_counters`:
    /// measured play/pause rows paired with the tap window preceding each,
    /// warm-ups skipped for the other windows, gaps over the 60 Hz budget).
    /// Written before the telemetry directory is deleted, as a kept XCTest
    /// attachment and, when the workflow names an output path, as a file the
    /// interaction job publishes into its summary and artifact.
    private func publishFrameCounters(
        _ events: [TelemetryEvent], warmups: Int, measured: Int, in directory: URL
    ) {
        let report = Self.frameCounterReport(events, warmups: warmups, measured: measured)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(report) else { return }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "frame-counters.json"
        attachment.lifetime = .keepAlways
        XCTContext.runActivity(named: "frame counters") { activity in
            activity.add(attachment)
        }
        if let out = Self.environment("READ_LATER_BENCH_FRAME_COUNTERS_OUT") {
            let url = URL(fileURLWithPath: out)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
        }
        // Raw telemetry rides the same attachment channel (the env copy
        // below is a best-effort second path; env vars do not reliably
        // reach this runner process, see `environment`).
        let telemetryURL = directory.appendingPathComponent(TelemetryLog.defaultFileName)
        if let telemetry = try? Data(contentsOf: telemetryURL) {
            let raw = XCTAttachment(
                data: telemetry, uniformTypeIdentifier: "public.jsonl")
            raw.name = "telemetry.jsonl"
            raw.lifetime = .keepAlways
            XCTContext.runActivity(named: "telemetry") { activity in
                activity.add(raw)
            }
        }
        if let out = Self.environment("READ_LATER_BENCH_TELEMETRY_OUT") {
            let url = URL(fileURLWithPath: out)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: telemetryURL, to: url)
        }
    }

    private struct FrameCounterReport: Codable {
        struct Counter: Codable {
            var over: Int
            var n: Int
        }

        var budgetMs: Double
        var warmups: Int
        var measured: Int
        var counters: [String: Counter]
    }

    private static let frameBudgetMs = 16.68

    private static func frameCounterReport(
        _ events: [TelemetryEvent], warmups: Int, measured: Int
    ) -> FrameCounterReport {
        var counters: [String: FrameCounterReport.Counter] = [:]
        func count(_ key: String, _ windows: [TelemetryEvent]) {
            guard !windows.isEmpty else { return }
            counters[key] = FrameCounterReport.Counter(
                over: windows.map(overBudgetFrames).reduce(0, +),
                n: windows.count
            )
        }
        count("tap.framesOverBudget", measuredTapEvents(events))
        count(
            "scrub.framesOverBudget",
            measuredEvents(events, TelemetryName.frameScrubWindow, skip: warmups)
        )
        count(
            "speed.framesOverBudget",
            measuredEvents(events, "frame.speed_window", skip: warmups)
        )
        count(
            "playback.framesOverBudget",
            measuredEvents(events, "frame.playback_window", skip: warmups)
        )
        return FrameCounterReport(
            budgetMs: frameBudgetMs, warmups: warmups, measured: measured, counters: counters)
    }

    /// Measured windows of one frame event, warm-ups excluded.
    private static func measuredEvents(
        _ events: [TelemetryEvent], _ name: String, skip: Int
    ) -> [TelemetryEvent] {
        Array(events.filter { $0.event == name }.dropFirst(skip))
    }

    /// Pair each measured play/pause row with the tap window that precedes
    /// it (within half a second, none reused), as the legacy judge does.
    private static func measuredTapEvents(_ events: [TelemetryEvent]) -> [TelemetryEvent] {
        let taps = events.filter { $0.event == TelemetryName.frameTapWindow }
            .sorted { $0.t < $1.t }
        var used = [Bool](repeating: false, count: taps.count)
        let rows = events.filter {
            $0.event == TelemetryName.benchmarkInteraction
                && $0.fields["warmup"] != "1"
                && ($0.fields["kind"] == "play" || $0.fields["kind"] == "pause")
        }.sorted { $0.t < $1.t }
        var lastRow = -Double.infinity
        var out: [TelemetryEvent] = []
        for row in rows {
            var best: Int?
            for (index, tap) in taps.enumerated() {
                if used[index] || tap.t <= lastRow || tap.t > row.t || row.t - tap.t > 0.5 {
                    continue
                }
                if best == nil || tap.t > taps[best!].t { best = index }
            }
            if let best {
                used[best] = true
                out.append(taps[best])
            }
            lastRow = row.t
        }
        return out
    }

    /// One over-budget frame is one adjacent gap above the 60 Hz budget. The
    /// ordered list is authoritative; old windows without it fall back to
    /// their worst gap and contribute at most one. An empty `gapsMs` counts
    /// zero (matching the Rust judge, which parses the empty string to no
    /// over-budget gaps rather than falling back); current windows always
    /// carry at least one gap, so this only matters for foreign telemetry.
    private static func overBudgetFrames(_ window: TelemetryEvent) -> Int {
        if let gaps = window.fields["gapsMs"] {
            return gaps.split(separator: ",")
                .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                .filter { $0 > frameBudgetMs }
                .count
        }
        guard let longest = window.fields["longestGapMs"].flatMap(Double.init) else { return 0 }
        return longest > frameBudgetMs ? 1 : 0
    }

    // MARK: - XCTHitchMetric probe (#174)

    /// Dispatch-only probe: does `XCTHitchMetric(application:)` emit on the
    /// pinned runner, and does it respond to a deliberate main-thread hitch?
    /// The workflow sets `READ_LATER_BENCH_HITCH_PROBE=1` on dispatch only;
    /// pull requests skip without launching the app. Two tests keep the
    /// no-hitch and hitch values separable in the exported xcresult metrics.
    func testXCTHitchMetricNoHitch() throws {
        try hitchProbe(hitch: false)
    }

    func testXCTHitchMetricHitch() throws {
        try hitchProbe(hitch: true)
    }

    /// The workflow touches this on dispatch. Env vars do not reliably
    /// reach the UI-test runner process (proven on the pinned runner:
    /// the frame-counter env copy never arrived), so the marker file on
    /// the shared host is the gate that provably lands. Locally, touch
    /// the same path to run the probe by hand.
    private static let hitchProbeMarkerPath = "/tmp/readlater-hitch-probe-enabled"

    private func hitchProbe(hitch: Bool) throws {
        let enabled = Self.environment("READ_LATER_BENCH_HITCH_PROBE") == "1"
            || FileManager.default.fileExists(atPath: Self.hitchProbeMarkerPath)
        guard enabled else {
            throw XCTSkip("hitch probe is dispatch-only (marker \(Self.hitchProbeMarkerPath))")
        }
        if #available(macOS 26.0, *) {
            try hitchProbeAvailable(hitch: hitch)
        } else {
            throw XCTSkip("XCTHitchMetric needs macOS 26 or later")
        }
    }

    /// One measured launch of the scripted interaction driver. The first
    /// probe attempt measured an idle entry screen (no driver, so the
    /// reader never opened) and both variants exported zero hitches; the
    /// driver keeps frames flowing and opens the reader, which is the
    /// surface a hitch metric has to answer on. The hitch variant creates
    /// the trigger file once `reader.entered` lands for this launch, so
    /// the deliberate 250 ms main-thread block falls inside playback.
    /// Two iterations per variant keep the dispatch cost bounded while
    /// still recording two values per series.
    @available(macOS 26.0, *)
    private func hitchProbeAvailable(hitch: Bool) throws {
        let fixture = try Self.fixtureText()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-hitch-\(UUID().uuidString)", isDirectory: true)
        let store = directory.appendingPathComponent("store", isDirectory: true)
        let trigger = directory.appendingPathComponent("hitch-trigger")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let app = XCUIApplication()
        app.launchArguments = [
            "--debug.seedTextB64=\(Data(fixture.utf8).base64EncodedString())",
            "--debug.voice=scripted",
            "--debug.voice-pace=\(pace)",
            "--debug.interactions=4",
            "--debug.warmups=1",
            "--debug.telemetryDir=\(directory.path)",
            "--debug.storeDir=\(store.path)",
            "--debug.hitchTrigger=\(trigger.path)",
            "--debug.hitchMs=250",
        ]
        defer {
            app.terminate()
            attachTelemetry(in: directory)
            try? FileManager.default.removeItem(at: directory)
        }

        let options = XCTMeasureOptions()
        options.iterationCount = 2
        measure(metrics: [XCTHitchMetric(application: app)], options: options) {
            app.terminate()
            let eventsSoFar = self.telemetryEvents(in: directory)
            let entered = eventsSoFar.filter { $0.event == TelemetryName.readerEntered }.count
            let done = eventsSoFar.filter { $0.event == TelemetryName.benchmarkDone }.count
            app.launch()
            _ = app.wait(for: .runningForeground, timeout: 30)
            // Wait for this launch's reader entry, then hitch (or not)
            // while the driver is playing frames.
            _ = self.waitForTelemetryEvent(
                in: directory, name: TelemetryName.readerEntered,
                count: entered + 1, timeout: 60)
            if hitch {
                FileManager.default.createFile(atPath: trigger.path, contents: Data())
            }
            _ = self.waitForTelemetryEvent(
                in: directory, name: TelemetryName.benchmarkDone,
                count: done + 1, timeout: 180)
            try? FileManager.default.removeItem(at: trigger)
            app.terminate()
        }
        let events = telemetryEvents(in: directory)
        let failed = events.filter { $0.event == TelemetryName.benchmarkFailed }
        XCTAssertTrue(
            failed.isEmpty,
            "the probe driver failed: \(failed.first?.fields["reason"] ?? "unknown")"
        )
        XCTAssertTrue(
            events.contains { $0.event == TelemetryName.benchmarkDone },
            "the probe driver did not complete"
        )
        if hitch {
            XCTAssertTrue(
                events.contains { $0.event == "debug.hitch" },
                "the app never consumed the hitch trigger; a zero hitch value proves nothing"
            )
        }
    }

    private func attachTelemetry(in directory: URL) {
        let url = directory.appendingPathComponent(TelemetryLog.defaultFileName)
        guard let data = try? Data(contentsOf: url) else { return }
        let raw = XCTAttachment(data: data, uniformTypeIdentifier: "public.jsonl")
        raw.name = "hitch-probe-telemetry.jsonl"
        raw.lifetime = .keepAlways
        XCTContext.runActivity(named: "hitch probe telemetry") { activity in
            activity.add(raw)
        }
    }

    private func telemetryEvents(in directory: URL) -> [TelemetryEvent] {
        let url = directory.appendingPathComponent(TelemetryLog.defaultFileName)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)
        else { return [] }
        return Self.decode(text)
    }

    /// Polls the telemetry file until `name` has been recorded at least
    /// `count` times. Returns false on timeout; the caller decides what
    /// that means (inside a measure block it only bounds the window).
    private func waitForTelemetryEvent(
        in directory: URL, name: String, count: Int, timeout: TimeInterval
    ) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            let seen = telemetryEvents(in: directory).filter { $0.event == name }.count
            if seen >= count { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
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

    /// Plain env vars do not reliably reach the UI-test runner from
    /// `xcodebuild`; the workflow also sets `TESTRUNNER_`-prefixed copies,
    /// which xcodebuild forwards (prefixed or stripped, by version). Read
    /// both spellings so either convention lands.
    private static func environment(_ name: String) -> String? {
        for key in [name, "TESTRUNNER_" + name] {
            let value = ProcessInfo.processInfo.environment[key]
            if value?.isEmpty == false { return value }
        }
        return nil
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
