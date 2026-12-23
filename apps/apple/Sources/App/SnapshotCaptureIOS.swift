#if os(iOS) && (DEBUG || DEVELOPER)
import Darwin
import Foundation
import ReadLaterCore
import ReadLaterUI
import UIKit

/// UIKit capture adapter for `SnapshotHarness`. The iPhone simulator has a fixed
/// screen, so the harness captures the real app window at its native bounds and
/// scale instead of pinning a macOS-style content frame. A presented SwiftUI
/// sheet lives in the same window and is rendered with it.
@MainActor
enum SnapshotCapture {
    private static var interfaceStyle: UIUserInterfaceStyle {
        switch SnapshotHarness.appearance {
        case .dark:
            return .dark
        case .light:
            return .light
        case .system:
            return .unspecified
        }
    }

    static func configureAppearance() {
        // Snapshot captures must observe settled frames. UIKit sheet
        // presentation still animates with a spring even when SwiftUI motion
        // is disabled, so stop it for the snapshot process.
        UIView.setAnimationsEnabled(false)
        applyAppearance()
    }

    /// The simulator screen fixes the window size. Wait for the scene window so
    /// its appearance override is in place before the first capture; there is
    /// no content frame to pin on iOS.
    static func pinWindowSize() async {
        for _ in 0 ..< 40 {
            if let window = mainWindow() {
                applyAppearance(to: window)
                return
            }
            await SnapshotHarness.pause(0.05)
        }
    }

    static func windowMetrics() -> (scale: Double, width: Int, height: Int)? {
        guard let window = mainWindow(), window.bounds.width > 0, window.bounds.height > 0 else {
            return nil
        }
        let scale = window.screen.scale
        let pixels = pixelSize(for: window.bounds.size, scale: scale)
        return (Double(scale), pixels.width, pixels.height)
    }

    static func hasDrawableWindow() -> Bool {
        guard let window = mainWindow() else { return false }
        return window.bounds.width > 0 && window.bounds.height > 0
    }

    static func isSheetPresented() -> Bool {
        guard let window = mainWindow(), let root = window.rootViewController else {
            return false
        }
        var stack = [root]
        var seen = Set<ObjectIdentifier>()
        while let controller = stack.popLast() {
            guard seen.insert(ObjectIdentifier(controller)).inserted else { continue }
            if let presented = controller.presentedViewController,
                !presented.isBeingDismissed,
                !presented.isBeingPresented {
                return true
            }
            stack.append(contentsOf: controller.children)
        }
        return false
    }

    /// UIKit has no public in-process event injection for a SwiftUI button, so
    /// invoke the same sample-document path the entry screen's Open button
    /// takes. This is the iOS counterpart of the macOS synthetic click.
    static func triggerPrimaryAction(app: AppModel, name: String) async throws {
        guard mainWindow() != nil else {
            throw SnapshotError.missingWindow(name)
        }
        app.open(ArticleLibrary.demo, source: .sample)
    }

    static func capture(name: String, surface: SnapshotSurface) async throws -> SnapshotCaptureResult {
        guard let window = mainWindow() else {
            throw SnapshotError.missingWindow(name)
        }
        applyAppearance(to: window)
        guard window.bounds.width > 0, window.bounds.height > 0 else {
            throw SnapshotError.emptyContent(name)
        }
        switch surface {
        case .window:
            break
        case .sheet:
            guard isSheetPresented() else {
                throw SnapshotError.missingSheet(name)
            }
        }
        let bounds = window.bounds
        let scale = window.screen.scale
        let pixels = pixelSize(for: bounds.size, scale: scale)
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: format)
        var drew = false
        let image = renderer.image { _ in
            drew = window.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        guard drew else {
            throw SnapshotError.captureFailed(name, "window drawHierarchy failed")
        }
        guard let cgImage = image.cgImage else {
            throw SnapshotError.captureFailed(name, "no raster image")
        }
        if cgImage.width != pixels.width || cgImage.height != pixels.height {
            throw SnapshotError.pixelSizeMismatch(
                name,
                "\(cgImage.width)x\(cgImage.height)",
                "\(pixels.width)x\(pixels.height)"
            )
        }
        guard let data = image.pngData() else {
            throw SnapshotError.captureFailed(name, "PNG encoding failed")
        }
        return SnapshotCaptureResult(
            pngData: data,
            scale: Double(scale),
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height
        )
    }

    /// Wait until the visible scroll geometry stops changing so a capture
    /// cannot land one animation frame early.
    static func waitForScrollToSettle(timeout: Double = 3) async {
        guard let window = mainWindow(), let scrollView = findScrollView(in: window) else {
            await SnapshotHarness.pause(0.1)
            return
        }
        let deadline = Date().addingTimeInterval(timeout)
        func signature() -> String {
            String(
                format: "%.3f/%.3f/%.3f",
                Double(scrollView.contentOffset.y),
                Double(scrollView.contentSize.height),
                Double(scrollView.bounds.height)
            )
        }
        var last = signature()
        var stable = 0
        while Date() < deadline {
            await SnapshotHarness.pause(0.05)
            let now = signature()
            if now == last {
                stable += 1
                if stable >= 3 { return }
            } else {
                stable = 0
                last = now
            }
        }
    }

    private static func findScrollView(in view: UIView?) -> UIScrollView? {
        guard let view else { return nil }
        if let scrollView = view as? UIScrollView { return scrollView }
        for subview in view.subviews {
            if let found = findScrollView(in: subview) { return found }
        }
        return nil
    }

    static func terminate() {
        exit(0)
    }

    private static func applyAppearance() {
        for window in allWindows() {
            applyAppearance(to: window)
        }
    }

    private static func applyAppearance(to window: UIWindow) {
        window.overrideUserInterfaceStyle = interfaceStyle
        window.rootViewController?.overrideUserInterfaceStyle = interfaceStyle
    }

    private static func allWindows() -> [UIWindow] {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
    }

    private static func mainWindow() -> UIWindow? {
        let windows = allWindows().filter { $0.rootViewController != nil }
        if let key = windows.first(where: { $0.isKeyWindow && !$0.isHidden }) {
            return key
        }
        if let visible = windows.first(where: { !$0.isHidden && $0.bounds.width > 0 && $0.bounds.height > 0 }) {
            return visible
        }
        return windows.first { !$0.isHidden }
    }

    private static func pixelSize(for size: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        (
            width: Int((size.width * scale).rounded()),
            height: Int((size.height * scale).rounded())
        )
    }
}
#endif
