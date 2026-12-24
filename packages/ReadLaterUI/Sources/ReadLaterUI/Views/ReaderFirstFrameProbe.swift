import ReadLaterCore
import QuartzCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
final class ReaderFirstFrameProbe: NSObject {
    private let telemetry: TelemetryHub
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

    func stop() {
        fired = true
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        ticks += 1
        guard committed || ticks >= 2 else { return }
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
