#if DEBUG || DEVELOPER
import Foundation
import QuartzCore
import ReadLaterCore
#if os(macOS)
import AppKit
#endif

/// Debug- and Developer-only display-frame recorder for M1 (tap pixel side), M5 (scrub), the
/// scripted speed change, and sustained playback.
///
/// The whole file compiles out of Production Release, so shipping behavior cannot
/// change. The driver feeds vsync times (`targetTimestamp`, the time the
/// frame will display) into the `FrameCounter` accumulator and writes one
/// telemetry event per window:
///
/// - Tap window (`frame.tap_window`): opened at handler entry, closed a short
///   tail after the state change. M1 counts frames from tap to state change
///   against the one-frame gate.
/// - Scrub window (`frame.scrub_window`): opened when the drag starts, closed
///   on release. M5 reads `fps` and `longestGapMs` straight off the event.
/// - Speed window (`frame.speed_window`): opened at the speed handler, closed
///   a short tail after the new rate is in effect.
/// - Playback window (`frame.playback_window`): a fixed interval of steady
///   playback, closed by elapsed frame time.
///
/// Every window carries its ordered frame gaps and a `framesToState` count
/// when a state change exists. Timestamps use `ProcessInfo.systemUptime`, the
/// same basis as the telemetry log clock, so `tapToStateMs` lines up with the
/// `play`/`pause` events.
@MainActor
final class DebugFrameMonitor: NSObject {
    static let shared = DebugFrameMonitor()

    private enum Mode: Equatable {
        case idle
        case tap
        case scrub
        case speed
        case playback
    }

    /// Frames kept after the state change, so the window shows the changed
    /// icon actually reached the screen.
    private static let tapTailFrames = 5
    /// Safety cap when no state change ever arrives (failed press). The
    /// window still closes and reports `state: missing`.
    private static let tapCapFrames = 120
    /// Frames kept after the new rate is in effect, so the window shows the
    /// change reaching the screen.
    private static let speedTailFrames = 10
    /// Sustained playback is measured over one second.
    private static let playbackInterval: TimeInterval = 1.0
    /// Safety cap if the display link stalls before the interval elapses.
    private static let playbackCapFrames = 240

    private var link: CADisplayLink?
    private var counter = ReadLaterCore.FrameCounter()
    private var mode = Mode.idle
    private var windowStamp: TimeInterval = 0
    private var stateStamp: TimeInterval?
    private var closeAtCount: Int?

    private func ensureLink() {
        guard link == nil else { return }
        #if os(macOS)
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        #else
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        #endif
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    /// Call at tap handler entry (`ReaderSession.togglePlay`).
    func noteTap() {
        guard mode != .scrub else { return }
        begin(.tap)
    }

    /// Call when the speech state lands (`ReaderSession.speechStateChanged`).
    func noteStateChange() {
        guard mode == .tap, stateStamp == nil else { return }
        stateStamp = ProcessInfo.processInfo.systemUptime
        closeAtCount = counter.count + Self.tapTailFrames
    }

    /// Call when the scrub drag starts (`isScrubbing` turns true).
    func noteScrubBegan() {
        begin(.scrub)
    }

    /// Call when the drag releases. Emits `frame.scrub_window`.
    func noteScrubEnded() {
        guard mode == .scrub else { return }
        mode = .idle
        stopLink()
        guard let summary = counter.summary() else { return }
        let extra = [
            "state": "committed",
            "framesToState": String(counter.count),
        ]
        TelemetryHub.shared.record(TelemetryName.frameScrubWindow, fields: summary.fields(extra: extra))
    }

    /// Call at speed handler entry (`ReaderSession.setSpeed`).
    func noteSpeedChange() {
        guard mode != .scrub else { return }
        begin(.speed)
    }

    /// Call once the new rate is in effect (`ReaderSession.setSpeed`).
    func noteSpeedApplied() {
        guard mode == .speed, stateStamp == nil else { return }
        stateStamp = ProcessInfo.processInfo.systemUptime
        closeAtCount = counter.count + Self.speedTailFrames
    }

    /// Start a fixed-interval sustained-playback window while playing.
    func notePlaybackWindow() {
        guard mode != .scrub else { return }
        begin(.playback)
    }

    // TEMPORARY CALIBRATION (#184 stage B2, remove before final head):
    // like notePlaybackWindow, but never resets a window already open,
    // so a periodic caller cannot wipe a freeze gap mid-window.
    func notePlaybackWindowIfIdle() {
        guard mode == .idle else { return }
        begin(.playback)
    }

    private func begin(_ next: Mode) {
        counter.reset()
        mode = next
        windowStamp = ProcessInfo.processInfo.systemUptime
        stateStamp = nil
        closeAtCount = nil
        ensureLink()
    }

    @objc private func tick(_ link: CADisplayLink) {
        let stamp = link.targetTimestamp != 0 ? link.targetTimestamp : link.timestamp
        counter.record(at: stamp)
        switch mode {
        case .idle, .scrub:
            return
        case .tap:
            if closed() || counter.count >= Self.tapCapFrames {
                emitTapWindow()
            }
        case .speed:
            if closed() || counter.count >= Self.tapCapFrames {
                emitSpeedWindow()
            }
        case .playback:
            if counter.count >= Self.playbackCapFrames
                || (counter.summary()?.duration ?? 0) >= Self.playbackInterval {
                emitPlaybackWindow()
            }
        }
    }

    private func closed() -> Bool {
        closeAtCount.map { counter.count >= $0 } ?? false
    }

    private func emitTapWindow() {
        let summary = finish()
        guard let summary else { return }
        var extra: [String: String] = [:]
        if let state = stateStamp {
            extra["tapToStateMs"] = FrameWindowSummary.ms(state - windowStamp)
            extra["framesToState"] = String(counter.frames(through: state))
            extra["state"] = "changed"
        } else {
            extra["state"] = "missing"
        }
        TelemetryHub.shared.record(TelemetryName.frameTapWindow, fields: summary.fields(extra: extra))
    }

    private func emitSpeedWindow() {
        let summary = finish()
        guard let summary else { return }
        var extra: [String: String] = [:]
        if let state = stateStamp {
            extra["applyToStateMs"] = FrameWindowSummary.ms(state - windowStamp)
            extra["framesToState"] = String(counter.frames(through: state))
            extra["state"] = "applied"
        } else {
            extra["state"] = "missing"
        }
        TelemetryHub.shared.record(TelemetryName.frameSpeedWindow, fields: summary.fields(extra: extra))
    }

    private func emitPlaybackWindow() {
        let summary = finish()
        guard let summary else { return }
        let extra = [
            "state": "playing",
            "framesToState": "0",
        ]
        TelemetryHub.shared.record(TelemetryName.framePlaybackWindow, fields: summary.fields(extra: extra))
    }

    /// Closes the window and returns its summary.
    private func finish() -> FrameWindowSummary? {
        mode = .idle
        stopLink()
        return counter.summary()
    }
}
#endif
