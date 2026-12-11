#if DEBUG || DEVELOPER
import Foundation
import ReadLaterCore
#if os(macOS)
import AppKit
#endif

/// The whole Debug- and Developer-only benchmark surface. This file is the
/// only place the app learns about `--debug.telemetryDir`,
/// `--debug.benchmarkExit` and `--debug.interactions` beyond `LaunchOptions`,
/// and nothing here compiles into Production Release.
///
/// Two call sites: `ReadLaterApp.init` arms the launch exit, and `RootView`
/// starts the interaction driver once.
@MainActor
enum DebugBenchmark {
    /// Applies the benchmark launch flags and arms the launch exit. Called
    /// once from `ReadLaterApp.init`, after the stock `configure()`; the
    /// directory override here is the last call, so it wins.
    static func prepare(telemetry: TelemetryHub) {
        if let dir = DebugLaunch.options.telemetryDirectory {
            telemetry.configure(directory: URL(fileURLWithPath: dir, isDirectory: true))
        }
        #if os(macOS)
        armExit(telemetry: telemetry)
        #endif
    }

    #if os(macOS)
    /// Starts the interaction driver when the flag is set. `iterations`
    /// counts warmups.
    static func runIfRequested(app: AppModel, telemetry: TelemetryHub) async {
        guard let count = DebugLaunch.options.interactionIterations, count > 0,
              !SnapshotHarness.isEnabled
        else { return }
        await run(app: app, telemetry: telemetry, iterations: count)
    }


    static var warmupIterations: Int { DebugLaunch.options.warmupIterations }
    /// The `FrameCounter` tap window caps at 120 frames, about 2 s at 60 Hz.
    /// Wait past that so a stuck window reports `missing` instead of racing
    /// the next tap.
    private static let frameTimeout: TimeInterval = 3

    /// `iterations` counts warmups: the harness passes samples + warmups.
    private static func run(app: AppModel, telemetry: TelemetryHub, iterations: Int) async {
        guard iterations > warmupIterations else {
            await finishRun(
                telemetry,
                fields: ["reason": "iterations must exceed \(warmupIterations)"],
                failed: true)
            return
        }
        let voice = voiceName
        // Let the entry surface settle, then open the seeded article through
        // the same library door the resume offer uses.
        try? await Task.sleep(nanoseconds: 500_000_000)
        let enteredSince = lastT(telemetry)
        if app.session == nil {
            // The off-main ingest refactor made the open async.
            await app.openLatestSavedPlace()
        }
        guard let session = app.session else {
            await finishRun(telemetry, fields: ["reason": "no session"], failed: true)
            return
        }
        // ReaderView marks reader.entered one main-loop turn after it appears.
        guard await waitForEvent(
            TelemetryName.readerEntered, telemetry: telemetry, after: enteredSince, timeout: 5)
        else {
            await finishRun(telemetry, fields: ["reason": "no reader"], failed: true)
            return
        }
        try? await Task.sleep(nanoseconds: 200_000_000)

        for index in 0 ..< iterations {
            if Task.isCancelled { return }
            let warmup = index < warmupIterations
            let prefix = [
                "iteration": String(index),
                "warmup": warmup ? "1" : "0",
                "voice": voice,
                "pace": voicePace,
            ]

            // Capture the mark before the tap: a stale window from the previous
            // iteration must not satisfy the wait, or the next tap lands while
            // the monitor is still armed and the windows coalesce.
            let playSince = lastT(telemetry)
            await measure(
                "play", prefix: prefix, telemetry: telemetry,
                frameWindow: TelemetryName.frameTapWindow, frameSince: playSince
            ) { since in
                session.togglePlay()
                return await waitForEvent(
                    "speech.speaking", telemetry: telemetry, after: since, timeout: 2)
            }

            // Steady playback carries no interaction of its own, so the run
            // measures one fixed interval of frames while the voice speaks.
            let playbackSince = lastT(telemetry)
            DebugFrameMonitor.shared.notePlaybackWindow()
            let playbackFrame = await waitForEvent(
                TelemetryName.framePlaybackWindow, telemetry: telemetry, after: playbackSince,
                timeout: 3)
            if !playbackFrame {
                await finishRun(telemetry, fields: ["reason": "playback"], failed: true)
                return
            }

            // One scripted speed change while playing. The handler is timed
            // directly; the window shows the frames around the new rate.
            let speedSince = lastT(telemetry)
            // Both values are on the product ladder, and every iteration
            // changes the rate, so the handler never no-ops.
            let speed: Float = index.isMultiple(of: 2) ? 1.3 : 0.7
            let speedStart = ProcessInfo.processInfo.systemUptime
            session.setSpeed(speed)
            let speedMs = (ProcessInfo.processInfo.systemUptime - speedStart) * 1000
            let speedFrame = await waitForEvent(
                TelemetryName.frameSpeedWindow, telemetry: telemetry, after: speedSince,
                timeout: frameTimeout)
            var speedFields = prefix
            speedFields["kind"] = "speed.apply"
            speedFields["ms"] = String(format: "%.3f", speedMs)
            speedFields["outcome"] = "ok"
            speedFields["frame"] = speedFrame ? "present" : "missing"
            telemetry.record(TelemetryName.benchmarkInteraction, fields: speedFields)
            // The new rate restarts the utterance; let that settle so the
            // pause tap below sees its own state change, not the restart.
            try? await Task.sleep(nanoseconds: 200_000_000)

            let pauseSince = lastT(telemetry)
            await measure(
                "pause", prefix: prefix, telemetry: telemetry,
                frameWindow: TelemetryName.frameTapWindow, frameSince: pauseSince
            ) { since in
                session.togglePlay()
                return await waitForEvent(
                    "speech.paused", telemetry: telemetry, after: since, timeout: 2)
            }

            // Hold the drag for a few frames so `frame.scrub_window` has a
            // window: begin and finish in one runloop produce none. Only the
            // release handler is timed; the window is the frame metric.
            let scrubSince = lastT(telemetry)
            session.beginScrubbing()
            try? await Task.sleep(nanoseconds: 300_000_000)
            let scrubStart = ProcessInfo.processInfo.systemUptime
            session.scrub(toFraction: 0.5)
            let scrubMs = (ProcessInfo.processInfo.systemUptime - scrubStart) * 1000
            session.finishScrubbing()
            let scrubFrame = await waitForEvent(
                TelemetryName.frameScrubWindow, telemetry: telemetry, after: scrubSince,
                timeout: frameTimeout)
            var scrubFields = prefix
            scrubFields["kind"] = "scrub"
            scrubFields["ms"] = String(format: "%.3f", scrubMs)
            scrubFields["outcome"] = "ok"
            scrubFields["frame"] = scrubFrame ? "present" : "missing"
            telemetry.record(TelemetryName.benchmarkInteraction, fields: scrubFields)

            // A card resumes the voice only when one was live at open.
            if !session.playbackState.isPlaying {
                let resumeSince = lastT(telemetry)
                session.togglePlay()
                let resumed = await waitForEvent(
                    "speech.speaking", telemetry: telemetry, after: resumeSince, timeout: 2)
                guard resumed else {
                    await finishRun(telemetry, fields: ["reason": "resume"], failed: true)
                    return
                }
            }

            let hitSince = lastT(telemetry)
            await measure("lookup.hit", prefix: prefix, telemetry: telemetry) { since in
                session.lookup.tap(slot: nil, word: "out-argues")
                return await waitForEvent(
                    TelemetryName.lookupHit, telemetry: telemetry, after: since, timeout: 2)
            }
            _ = await waitForEvent(
                TelemetryName.cardShown, telemetry: telemetry, after: hitSince, timeout: 2)
            let closeSince = lastT(telemetry)
            session.lookup.closeCard()
            _ = await waitForEvent(
                "speech.speaking", telemetry: telemetry, after: closeSince, timeout: 2)

            let missSince = lastT(telemetry)
            await measure("lookup.miss", prefix: prefix, telemetry: telemetry) { since in
                session.lookup.tap(slot: nil, word: "zzzznotaword")
                return await waitForEvent(
                    TelemetryName.lookupMiss, telemetry: telemetry, after: since, timeout: 2)
            }
            _ = await waitForEvent(
                TelemetryName.cardShown, telemetry: telemetry, after: missSince, timeout: 2)
            session.lookup.closeCard()

            // Leave the reader paused for the next iteration.
            if session.playbackState.isPlaying { session.togglePlay() }
        }

        let warmups = min(warmupIterations, iterations)
        await finishRun(telemetry, fields: [
            "iterations": String(iterations),
            "warmup": String(warmups),
            "measured": String(iterations - warmups),
            "voice": voice,
            "pace": voicePace,
        ], failed: false)
    }

    /// Times `body`, then waits for its frame window and records one row. The
    /// row is written after the window wait so the `frame` field is honest;
    /// `ms` covers only the intent, never the wait.
    private static func measure(
        _ kind: String,
        prefix: [String: String],
        telemetry: TelemetryHub,
        frameWindow: String? = nil,
        frameSince: Double = 0,
        _ body: (Double) async -> Bool
    ) async {
        let start = ProcessInfo.processInfo.systemUptime
        let since = lastT(telemetry)
        let ok = await body(since)
        let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
        var fields = prefix
        fields["kind"] = kind
        fields["ms"] = String(format: "%.3f", ms)
        fields["outcome"] = ok ? "ok" : "timeout"
        if let frameWindow {
            let seen = await waitForEvent(
                frameWindow, telemetry: telemetry, after: frameSince, timeout: frameTimeout)
            fields["frame"] = seen ? "present" : "missing"
        }
        telemetry.record(TelemetryName.benchmarkInteraction, fields: fields)
    }

    private static var voicePace: String {
        switch DebugLaunch.options.voice {
        case .system:
            return "system"
        case let .scripted(millisecondsPerWord):
            return String(millisecondsPerWord)
        }
    }

    private static var voiceName: String {
        switch DebugLaunch.options.voice {
        case .system: return "system"
        case .scripted: return "scripted"
        }
    }

    private static func finishRun(_ telemetry: TelemetryHub, fields: [String: String], failed: Bool) async {
        var fields = fields
        fields["outcome"] = failed ? "failed" : "ok"
        telemetry.record(
            failed ? TelemetryName.benchmarkFailed : TelemetryName.benchmarkDone, fields: fields)
        telemetry.flush()
        // Give the flush a turn before terminating.
        try? await Task.sleep(nanoseconds: 200_000_000)
        NSApp.terminate(nil)
    }

    private static func lastT(_ telemetry: TelemetryHub) -> Double {
        telemetry.telemetryLog.tail(1).last?.t ?? 0
    }

    /// True when an event with this name is newer than `after`. Telemetry `t`
    /// is process-relative; the caller takes the last event's `t` before the
    /// intent, so a synchronous event still counts as new.
    ///
    /// The check runs before each wait, so an event recorded synchronously by
    /// the handler is seen with no added delay. The scan is non-copying and
    /// runs once per main-loop turn.
    private static func waitForEvent(
        _ name: String,
        telemetry: TelemetryHub,
        after: Double = 0,
        timeout: TimeInterval
    ) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if Task.isCancelled { return false }
            if telemetry.telemetryLog.contains(event: name, atOrAfter: after) {
                return true
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return false
    }

    // MARK: - Launch exit

    /// A launch that never reaches the mark is a failed sample, not a hang.
    private static let timeout: TimeInterval = 15

    static func armExit(telemetry: TelemetryHub) {
        guard DebugLaunch.options.benchmarkExit == .firstFrame else { return }
        Task { @MainActor in
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while ProcessInfo.processInfo.systemUptime < deadline {
                if telemetry.telemetryLog.tail(500).contains(where: { $0.event == TelemetryName.firstFrame }) {
                    await finishLaunch(telemetry, reason: nil)
                    return
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            await finishLaunch(telemetry, reason: "first_frame timeout")
        }
    }

    private static func finishLaunch(_ telemetry: TelemetryHub, reason: String?) async {
        if let reason {
            telemetry.record(TelemetryName.benchmarkFailed, fields: ["reason": reason])
        }
        telemetry.flush()
        // One turn for the flush before the process goes away.
        try? await Task.sleep(nanoseconds: 200_000_000)
        NSApp.terminate(nil)
    }
    #endif
}
#endif
