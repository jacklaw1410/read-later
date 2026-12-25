#if os(macOS) && DEVELOPER
import AppKit
import Foundation
import ReadLaterCore
import ReadLaterUI

@MainActor
enum SnapshotCapture {
    private static let pinnedContentSize = NSSize(width: 430, height: 760)

    static func configureAppearance() {
        NSApp.appearance = NSAppearance(
            named: SnapshotHarness.appearance == .dark ? .darkAqua : .aqua
        )
    }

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

    static func triggerPrimaryAction(app: AppModel, name: String) async throws {
        guard let window = mainWindow() else {
            throw SnapshotError.missingWindow(name)
        }
        let height = window.frame.height
        let width = window.frame.width
        for fraction in stride(from: 0.52, through: 0.80, by: 0.035) {
            click(at: NSPoint(x: width / 2, y: height * (1 - fraction)), in: window)
            await SnapshotHarness.pause(0.05)
            if app.session != nil { return }
        }
    }

    static func capture(name: String, surface: SnapshotSurface) async throws -> SnapshotCaptureResult {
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

    private static func waitForScrollToSettle(timeout: Double = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        var last = scrollOffsetText()
        var stable = 0
        while Date() < deadline {
            await SnapshotHarness.pause(0.05)
            mainWindow()?.contentView?.layoutSubtreeIfNeeded()
            let now = scrollOffsetText()
            if now == last {
                stable += 1
                if stable >= 8 { return }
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
