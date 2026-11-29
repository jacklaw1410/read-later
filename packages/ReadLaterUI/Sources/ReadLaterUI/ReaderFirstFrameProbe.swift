import ReadLaterCore
import QuartzCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Records `reader.first_frame` on the first display-link tick after the
/// Reader appears.
///
/// A transaction completion only proves the layout committed in the same turn;
/// a tick proves a frame was presented. The tick also always lands after
/// `reader.entered`, which is deferred one main-loop turn, so the two marks
/// cannot invert.
@MainActor
final class ReaderFirstFrameProbe: NSObject {
    private let telemetry: TelemetryHub
    private var link: CADisplayLink?
    private var fired = false

    init(telemetry: TelemetryHub) {
        self.telemetry = telemetry
    }

    func start() {
        guard link == nil, !fired else { return }
        #if os(macOS)
        // No window server means no frame to mark; record rather than hang.
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            finish()
            return
        }
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        #else
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        #endif
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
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
