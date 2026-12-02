#if os(macOS)
import AppKit
import Foundation

/// Throwaway probe for #102. Never ships.
enum _Probe {
    private nonisolated(unsafe) static var started = false

    static func log(_ line: String) {
        let text = "\(Date().timeIntervalSince1970) \(line)\n"
        guard let data = text.data(using: .utf8) else { return }
        let url = URL(fileURLWithPath: "/tmp/readlater-102-probe.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    static func start() {
        guard !started else { return }
        started = true
        log("probe.start")
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
            let window = event.window ?? NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first
            guard let window, let content = window.contentView else {
                log("event type=\(event.type.rawValue) no window")
                return event
            }
            let point = content.convert(event.locationInWindow, from: nil)
            var chain: [String] = []
            var view: NSView? = content.hitTest(point)
            while let current = view {
                chain.append(String(describing: type(of: current)))
                view = current.superview
            }
            log(
                "event type=\(event.type.rawValue) windowPt=\(event.locationInWindow) "
                    + "contentPt=\(point) chain=\(chain.joined(separator: " < "))"
            )
            return event
        }
    }
}
#endif

#if os(macOS)
final class _ProbeButton: NSButton {
    override func mouseDown(with event: NSEvent) {
        _Probe.log("marker.mouseDown")
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        _Probe.log("marker.mouseUp")
        super.mouseUp(with: event)
    }
}
#endif
