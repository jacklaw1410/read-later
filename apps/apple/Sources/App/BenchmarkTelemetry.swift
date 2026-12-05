import Foundation
import ReadLaterCore

/// Shared telemetry watermark and event wait for the benchmark drivers. The
/// Debug and Release drivers poll the same in-memory log, so one copy owns the
/// timing rule.
enum BenchmarkTelemetry {
    static func lastT(_ telemetry: TelemetryHub) -> Double {
        telemetry.telemetryLog.tail(1).last?.t ?? 0
    }

    /// True when an event with this name is newer than `after`. Telemetry `t`
    /// is process-relative; the caller takes the last event's `t` before the
    /// intent, so a synchronous event still counts as new.
    static func waitForEvent(
        _ name: String,
        telemetry: TelemetryHub,
        after: Double = 0,
        timeout: TimeInterval,
        pollNanoseconds: UInt64 = 1_000_000
    ) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if Task.isCancelled { return false }
            if telemetry.telemetryLog.contains(event: name, atOrAfter: after) {
                return true
            }
            try? await Task.sleep(nanoseconds: pollNanoseconds)
        }
        return false
    }
}
