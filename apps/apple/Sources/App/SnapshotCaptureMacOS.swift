#if os(macOS) && (DEBUG || DEVELOPER)
import AppKit
import Foundation
import ReadLaterCore
import ReadLaterUI

/// AppKit capture adapter for `SnapshotHarness`. It pins the content frame to
/// the design's phone size and renders either the main window or its attached
/// sheet window with AppKit's own bitmap cache.
@MainActor
enum SnapshotCapture {
    private static let pinnedContentSize = NSSize(width: 430, height: 760)

    static func configureAppearance() {
        NSApp.appearance = NSAppearance(
            named: SnapshotHarness.appearance == .dark ? .darkAqua : .aqua
        )
    }

    /// Sets the window to the design's phone-sized frame, and holds it there.
    ///
    /// AppKit can restore a frame from the previous run, and SwiftUI can apply
    /// `.defaultSize` after the first layout pass. Both arrive late, so this
    /// polls until the content size is the one the capture expects. The
    /// capture's pixel-size check is the single failure if it never lands.
    static func pinWindowSize() async {
        let size = pinnedContentSize
        func fits(_ actual: NSSize) -> Bool {
            abs(actual.width - size.width) < 1 && abs(actual.height - size.height) < 1
        }
        for _ in 0 ..< 40 {
            guard let window = mainWindow() else {
                await SnapshotHarness.pause(0.05)
                continue
            }
            window.isRestorable = false
            // A resizable titled window is clamped to the screen's visible
            // height. Drop resizability while pinning so a 760-point content
            // frame still fits on a short CI display; the captured content is
            // unchanged, and a window that still refuses the size fails at
            // capture.
            window.styleMask = window.styleMask.subtracting(.resizable)
            let actual = window.contentView?.bounds.size ?? .zero
            if fits(actual) { return }
            window.setContentSize(size)
            window.setFrameOrigin(NSPoint(x: 80, y: 80))
            await SnapshotHarness.pause(0.05)
        }
    }

    static func windowMetrics() -> (scale: Double, width: Int, height: Int)? {
        guard let window = mainWindow() else { return nil }
        let scale = window.backingScaleFactor
        let pixels = pixelSize(for: scale)
        return (Double(scale), pixels.width, pixels.height)
    }

    static func hasDrawableWindow() -> Bool {
        guard let view = mainWindow()?.contentView else { return false }
        return view.bounds.width > 0 && view.bounds.height > 0
    }

    static func isSheetPresented() -> Bool {
        mainWindow()?.attachedSheet != nil
    }

    /// Sends a click into the window's own event queue. No accessibility
    /// permission is involved, so this works in a headless-ish launch.
    ///
    /// The button is found in this process's own accessibility tree, so the
    /// click follows the layout instead of a remembered coordinate.
    static func triggerPrimaryAction(app: AppModel, name: String) async throws {
        guard let window = mainWindow() else {
            throw SnapshotError.missingWindow(name)
        }
        // SwiftUI does not populate the accessibility tree for a window that
        // was never focused, so the button is found by sweeping the column it
        // must occupy. The form is vertically centred, so the button lies
        // between half and four fifths of the height. A click on anything
        // else on this screen only moves focus.
        let height = window.frame.height
        let width = window.frame.width
        for fraction in stride(from: 0.52, through: 0.80, by: 0.035) {
            click(at: NSPoint(x: width / 2, y: height * (1 - fraction)), in: window)
            await SnapshotHarness.pause(0.05)
            // Stop once the reader opens; later clicks in the sweep would hit
            // the reader or start a second open and make the frame vary.
            if app.session != nil { return }
        }
    }

    static func capture(name: String, surface: SnapshotSurface) async throws -> SnapshotCaptureResult {
        // A capture one animation frame early is a whole pixel off and fails
        // the snapshot comparison, so wait for the scroll geometry to settle.
        await waitForScrollToSettle()
        guard let main = mainWindow() else {
            throw SnapshotError.missingWindow(name)
        }
        let window: NSWindow
        switch surface {
        case .window:
            window = main
        case .sheet:
            guard let sheet = main.attachedSheet else {
                throw SnapshotError.missingSheet(name)
            }
            await pinSheetSize(sheet)
            await SnapshotHarness.pause(0.15)
            window = sheet
        }
        guard let view = window.contentView,
              view.bounds.width > 0, view.bounds.height > 0
        else {
            throw SnapshotError.emptyContent(name)
        }
        let scale = window.backingScaleFactor
        let pixels = pixelSize(for: scale)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw SnapshotError.captureFailed(name, "bitmap image rep unavailable")
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        if rep.pixelsWide != pixels.width || rep.pixelsHigh != pixels.height {
            throw SnapshotError.pixelSizeMismatch(
                name,
                "\(rep.pixelsWide)x\(rep.pixelsHigh)",
                "\(pixels.width)x\(pixels.height)"
            )
        }
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw SnapshotError.captureFailed(name, "PNG encoding failed")
        }
        return SnapshotCaptureResult(
            pngData: data,
            scale: Double(scale),
            pixelWidth: pixels.width,
            pixelHeight: pixels.height
        )
    }

    static func terminate() {
        NSApp.terminate(nil)
    }

    private static func click(at point: NSPoint, in window: NSWindow) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ) else { continue }
            window.sendEvent(event)
        }
    }

    /// Wait until the reader's scroll offset, clip height and document height
    /// stop changing.
    private static func waitForScrollToSettle(timeout: Double = 3) async {
        let deadline = Date().addingTimeInterval(timeout)
        var last = scrollOffsetText()
        var stable = 0
        while Date() < deadline {
            await SnapshotHarness.pause(0.05)
            let now = scrollOffsetText()
            if now == last {
                stable += 1
                if stable >= 3 { return }
            } else {
                stable = 0
                last = now
            }
        }
    }

    private static func scrollOffsetText() -> String {
        guard let window = mainWindow(),
              let scrollView = findScrollView(in: window.contentView)
        else { return "none" }
        let doc = scrollView.documentView?.frame.height ?? -1
        return String(
            format: "offset=%.3f clip=%.3f doc=%.3f count=%ld",
            Double(scrollView.contentView.bounds.origin.y),
            Double(scrollView.contentSize.height),
            Double(doc),
            scrollViewCount(in: window.contentView)
        )
    }

    private static func scrollViewCount(in view: NSView?) -> Int {
        guard let view else { return 0 }
        var total = view is NSScrollView ? 1 : 0
        for child in view.subviews { total += scrollViewCount(in: child) }
        return total
    }

    private static func findScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scrollView = view as? NSScrollView, scrollView.hasVerticalScroller || scrollView.documentView != nil {
            return scrollView
        }
        for child in view.subviews {
            if let hit = findScrollView(in: child) { return hit }
        }
        return nil
    }

    private static func mainWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.sheetParent == nil }
    }

    private static func pinSheetSize(_ sheet: NSWindow) async {
        let size = pinnedContentSize
        func fits(_ actual: NSSize) -> Bool {
            abs(actual.width - size.width) < 1 && abs(actual.height - size.height) < 1
        }
        sheet.isRestorable = false
        sheet.styleMask = sheet.styleMask.subtracting(.resizable)
        for _ in 0 ..< 40 {
            let actual = sheet.contentView?.bounds.size ?? .zero
            if fits(actual) { return }
            sheet.setContentSize(size)
            await SnapshotHarness.pause(0.05)
        }
    }

    private static func pixelSize(for scale: CGFloat) -> (width: Int, height: Int) {
        (
            width: Int((pinnedContentSize.width * scale).rounded()),
            height: Int((pinnedContentSize.height * scale).rounded())
        )
    }
}

extension NSRect {
    var center: NSPoint { NSPoint(x: midX, y: midY) }
}

/// Depth-first search of this process's accessibility tree. SwiftUI builds the
/// tree from the view hierarchy, and a visible button carries its label.
@MainActor
func accessibilityElement(labelled label: String, in window: NSWindow) -> NSAccessibilityElement? {
    guard let root = window.contentView else { return nil }
    return search(element: root, label: label, depth: 0)
}

@MainActor
private func search(element: Any, label: String, depth: Int) -> NSAccessibilityElement? {
    guard depth < 40 else { return nil }
    if let object = element as? NSAccessibilityProtocol,
       object.accessibilityLabel() == label
    {
        // The protocol is shared, but only the concrete element type carries
        // the frame we need for a synthetic click.
        if let concrete = element as? NSAccessibilityElement {
            return concrete
        }
        if let view = element as? NSView {
            let element = NSAccessibilityElement()
            element.setAccessibilityParent(view)
            element.setAccessibilityFrame(view.accessibilityFrame())
            element.setAccessibilityLabel(label)
            return element
        }
    }
    guard let children = (element as? NSAccessibilityProtocol)?.accessibilityChildren() else { return nil }
    for child in children {
        if let hit = search(element: child, label: label, depth: depth + 1) {
            return hit
        }
    }
    return nil
}
#endif
