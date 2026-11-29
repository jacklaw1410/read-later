#if os(macOS) && DEBUG
import AppKit
import Foundation
import ReadLaterCore

/// Drives the reader's interaction intents in a fixed order and records one
/// `benchmark.interaction` row per intent. Debug-only; it is not shipped and
/// it does not synthesize touches.
///
/// The first three iterations are warmups: the system dictionary and the pack
/// are cold, and the first lookup after launch costs ten times the steady
/// state. Warmups are recorded with `warmup=1` so the tool can drop them
/// without guessing.
///
/// `ms` is one span per kind: play and pause cover the handler through the
/// speech state, scrub covers the release handler, and lookup covers the
/// resolve. The card's `card.shown` wait is not part of a row; the tool pairs
/// the shipped events for `lookup.present`.
@MainActor
enum InteractionBenchmark {
    static let warmupIterations = 3
    /// The `FrameCounter` tap window caps at 120 frames, about 2 s at 60 Hz.
    /// Wait past that so a stuck window reports `missing` instead of racing
    /// the next tap.
    private static let frameTimeout: TimeInterval = 3

    /// `iterations` counts warmups: the harness passes samples + warmups.
    static func run(app: AppModel, telemetry: TelemetryHub, iterations: Int) async {
        guard iterations > warmupIterations else {
            await finish(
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
            app.openLatestSavedPlace()
        }
        guard let session = app.session else {
            await finish(telemetry, fields: ["reason": "no session"], failed: true)
            return
        }
        // ReaderView marks reader.entered one main-loop turn after it appears.
        guard await waitForEvent(
            TelemetryName.readerEntered, telemetry: telemetry, after: enteredSince, timeout: 5)
        else {
            await finish(telemetry, fields: ["reason": "no reader"], failed: true)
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
                    await finish(telemetry, fields: ["reason": "resume"], failed: true)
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
        await finish(telemetry, fields: [
            "iterations": String(iterations),
            "warmup": String(warmups),
            "measured": String(iterations - warmups),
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

    private static var voiceName: String {
        switch DebugLaunch.options.voice {
        case .system: return "system"
        case .scripted: return "scripted"
        }
    }

    private static func finish(_ telemetry: TelemetryHub, fields: [String: String], failed: Bool) async {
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
}
#endif
