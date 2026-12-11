#if DEBUG || DEVELOPER
import Foundation
import ReadLaterCore
#if os(macOS)
import AppKit
#endif

/// Debug- and Developer-only launch support. This file is the only place
/// the app learns about `--debug.telemetryDir` and `--debug.benchmarkExit`
/// beyond `LaunchOptions`, and nothing here compiles into Production
/// Release.
///
/// Interaction measurement no longer lives in the app: XCUITest drives
/// every interaction and XCTest signpost metrics collect the intervals
/// the product emits (see `TelemetryHub.beginInteraction`). The scripted
/// voice (`--debug.voice=scripted`) stays; only the measurement loop
/// that used to drive it in-process is gone.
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
