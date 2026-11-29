import ReadLaterCore
import QuartzCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Records `reader.first_frame` on the first display-link tick after the
/// Reader's layout commits.
///
/// The commit flag is set by a nested `CATransaction` completion, so the
/// enclosing SwiftUI transaction keeps its own completion block. Waiting for a
/// tick after that flag means the marked frame contains the Reader, not just
/// that a runloop turn passed. Two ticks is the fallback for a path that never
/// receives a completion, and still guarantees one full frame.
@MainActor
final class ReaderFirstFrameProbe: NSObject {
    private let telemetry: TelemetryHub
    /// Last event stamp before this open. `reader.entered` for this open is
    /// newer than it, so an older mark cannot satisfy the ordering guard.
    private let since: Double
    private var link: CADisplayLink?
    private var committed = false
    private var ticks = 0
    private var fired = false

    init(telemetry: TelemetryHub, since: Double) {
        self.telemetry = telemetry
        self.since = since
    }

    func start() {
        guard link == nil, !fired else { return }
        #if os(macOS)
        // No window server means no frame to mark. An invented mark would be
        // indistinguishable from a real one.
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        #else
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        #endif
        link.add(to: .main, forMode: .common)
        self.link = link
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            self?.committed = true
        }
        CATransaction.commit()
    }

    /// The Reader closed before a frame landed. Do not record a paint that
    /// never happened.
    func stop() {
        fired = true
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        ticks += 1
        guard committed || ticks >= 2 else { return }
        // Ordering guard: a paint cannot be recorded before the intent mark
        // for this open.
        guard telemetry.telemetryLog.contains(
            event: TelemetryName.readerEntered, atOrAfter: since) else { return }
        finish()
    }

    private func finish() {
        guard !fired else { return }
        fired = true
        link?.invalidate()
        link = nil
        telemetry.record(TelemetryName.readerFirstFrame)
    }
}
