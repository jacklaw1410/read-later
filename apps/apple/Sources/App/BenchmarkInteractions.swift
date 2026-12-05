import Foundation
import ReadLaterCore

/// Release interaction driver. It waits for the seeded reader, then runs the
/// same product handlers a person reaches through the controls. It records one
/// telemetry row per intent so the benchmark runner can prove every wait
/// completed; no XCTest metric is attached here.
@MainActor
enum BenchmarkInteractions {
    private static let readerTimeout: TimeInterval = 5
    private static let stateTimeout: TimeInterval = 2
    private static let hitWord = "out-argues"
    private static let missWord = "zzzznotaword"

    static func runIfRequested(app: AppModel, telemetry: TelemetryHub) async {
        let options = BenchmarkLaunch.options
        guard options.isActive else { return }
        guard options.fixtureText != nil else {
            fail("no fixture", telemetry: telemetry)
            return
        }
        guard BenchmarkLaunch.seededDocumentID != nil else {
            fail("seed", telemetry: telemetry)
            return
        }
        guard options.iterations > 0 else {
            fail("no iterations", telemetry: telemetry)
            return
        }
        await run(
            app: app,
            telemetry: telemetry,
            warmups: options.warmups,
            iterations: options.iterations
        )
    }

    private static func run(
        app: AppModel,
        telemetry: TelemetryHub,
        warmups: Int,
        iterations: Int
    ) async {
        // Let the entry surface settle, then open the seeded article through
        // the same library door the resume offer uses. A launch that already
        // holds a session cannot produce the reader.entered mark this wait
        // needs, so refuse it instead of timing out.
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard app.session == nil else {
            fail("unexpected session", telemetry: telemetry)
            return
        }
        let enteredSince = BenchmarkTelemetry.lastT(telemetry)
        await app.openLatestSavedPlace()
        guard let session = app.session else {
            fail("no session", telemetry: telemetry)
            return
        }
        guard session.document.id == BenchmarkLaunch.seededDocumentID else {
            fail("not seeded", telemetry: telemetry)
            return
        }
        // ReaderView marks reader.entered one main-loop turn after it appears.
        guard await BenchmarkTelemetry.waitForEvent(
            TelemetryName.readerEntered, telemetry: telemetry, after: enteredSince,
            timeout: readerTimeout)
        else {
            fail("no reader", telemetry: telemetry)
            return
        }
        try? await Task.sleep(nanoseconds: 200_000_000)

        let total = warmups + iterations
        for index in 0 ..< total {
            if Task.isCancelled { return }
            let warmup = index < warmups
            let measuredIndex = warmup ? index : index - warmups
            let prefix = [
                "iteration": String(measuredIndex),
                "phase": warmup ? "warmup" : "measured",
                "voice": BenchmarkLaunch.options.voice == .scripted ? "scripted" : "system",
            ]
            guard await iteration(session: session, prefix: prefix, telemetry: telemetry) else {
                return
            }
        }

        finishRun(
            telemetry,
            fields: [
                "warmups": String(warmups),
                "iterations": String(iterations),
            ],
            failed: false)
    }

    private static func iteration(
        session: ReaderSession,
        prefix: [String: String],
        telemetry: TelemetryHub
    ) async -> Bool {
        let playSince = BenchmarkTelemetry.lastT(telemetry)
        let playStart = ProcessInfo.processInfo.systemUptime
        session.togglePlay()
        let speaking = await BenchmarkTelemetry.waitForEvent(
            "speech.speaking", telemetry: telemetry, after: playSince, timeout: stateTimeout,
            pollNanoseconds: 5_000_000)
        record(
            "play", prefix: prefix, started: playStart, outcome: speaking ? "ok" : "timeout",
            extra: ["speech": speaking ? "speaking" : "missing"], telemetry: telemetry)
        guard speaking else {
            fail("play", telemetry: telemetry)
            return false
        }

        let pauseSince = BenchmarkTelemetry.lastT(telemetry)
        let pauseStart = ProcessInfo.processInfo.systemUptime
        session.togglePlay()
        let paused = await BenchmarkTelemetry.waitForEvent(
            "speech.paused", telemetry: telemetry, after: pauseSince, timeout: stateTimeout,
            pollNanoseconds: 5_000_000)
        record(
            "pause", prefix: prefix, started: pauseStart, outcome: paused ? "ok" : "timeout",
            extra: ["speech": paused ? "paused" : "missing"], telemetry: telemetry)
        guard paused else {
            fail("pause", telemetry: telemetry)
            return false
        }

        // Hold the drag for a few frames so the release is a real commit, not
        // a begin and finish in the same runloop turn.
        let scrubSince = BenchmarkTelemetry.lastT(telemetry)
        session.beginScrubbing()
        try? await Task.sleep(nanoseconds: 300_000_000)
        let scrubStart = ProcessInfo.processInfo.systemUptime
        session.scrub(toFraction: 0.5)
        session.finishScrubbing()
        let committed = await BenchmarkTelemetry.waitForEvent(
            TelemetryName.scrubCommit, telemetry: telemetry, after: scrubSince,
            timeout: stateTimeout, pollNanoseconds: 5_000_000)
        record(
            "scrub", prefix: prefix, started: scrubStart, outcome: committed ? "ok" : "timeout",
            extra: ["commit": committed ? "present" : "missing"], telemetry: telemetry)
        guard committed else {
            fail("scrub", telemetry: telemetry)
            return false
        }

        guard await lookup(
            session: session, word: hitWord, kind: "lookup.hit",
            result: TelemetryName.lookupHit, prefix: prefix, telemetry: telemetry)
        else { return false }
        guard await lookup(
            session: session, word: missWord, kind: "lookup.miss",
            result: TelemetryName.lookupMiss, prefix: prefix, telemetry: telemetry)
        else { return false }

        return true
    }

    private static func lookup(
        session: ReaderSession,
        word: String,
        kind: String,
        result: String,
        prefix: [String: String],
        telemetry: TelemetryHub
    ) async -> Bool {
        let since = BenchmarkTelemetry.lastT(telemetry)
        let start = ProcessInfo.processInfo.systemUptime
        session.lookup.tap(slot: nil, word: word)
        let resolved = await BenchmarkTelemetry.waitForEvent(
            result, telemetry: telemetry, after: since, timeout: stateTimeout,
            pollNanoseconds: 5_000_000)
        let painted = await BenchmarkTelemetry.waitForEvent(
            TelemetryName.cardShown, telemetry: telemetry, after: since, timeout: stateTimeout,
            pollNanoseconds: 5_000_000)
        record(
            kind, prefix: prefix, started: start,
            outcome: resolved && painted ? "ok" : "timeout",
            extra: [
                "resolve": resolved ? "present" : "missing",
                "paint": painted ? "present" : "missing",
            ],
            telemetry: telemetry)
        guard resolved, painted else {
            fail(kind, telemetry: telemetry)
            return false
        }

        let closeSince = BenchmarkTelemetry.lastT(telemetry)
        let closeStart = ProcessInfo.processInfo.systemUptime
        session.lookup.closeCard()
        let closed = await BenchmarkTelemetry.waitForEvent(
            TelemetryName.cardClose, telemetry: telemetry, after: closeSince,
            timeout: stateTimeout, pollNanoseconds: 5_000_000)
        record(
            "card.close", prefix: prefix, started: closeStart,
            outcome: closed ? "ok" : "timeout",
            extra: ["lookup": kind], telemetry: telemetry)
        guard closed else {
            fail("card.close", telemetry: telemetry)
            return false
        }
        return true
    }

    private static func record(
        _ kind: String,
        prefix: [String: String],
        started: TimeInterval,
        outcome: String,
        extra: [String: String],
        telemetry: TelemetryHub
    ) {
        var out = prefix
        out["kind"] = kind
        out["outcome"] = outcome
        out["ms"] = String(
            format: "%.3f", (ProcessInfo.processInfo.systemUptime - started) * 1000)
        for (key, value) in extra {
            out[key] = value
        }
        telemetry.record(TelemetryName.benchmarkInteraction, fields: out)
    }

    private static func finishRun(
        _ telemetry: TelemetryHub,
        fields: [String: String],
        failed: Bool
    ) {
        var out = fields
        out["outcome"] = failed ? "failed" : "ok"
        telemetry.record(
            failed ? TelemetryName.benchmarkFailed : TelemetryName.benchmarkDone, fields: out)
        telemetry.flush()
    }

    private static func fail(_ reason: String, telemetry: TelemetryHub) {
        finishRun(telemetry, fields: ["reason": reason], failed: true)
    }
}
