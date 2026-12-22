#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI

/// A request to set the platform scroll view's content offset. The token lets
/// the surface tell a new request from the previous one.
struct ReaderScrollRequest: Equatable {
    var token: Int
    var offset: CGFloat
    var animated: Bool
}

/// Viewport metrics shared with the Reader's main-actor closures. The scroll
/// coordinator writes these on every scroll tick; mutating them never
/// invalidates SwiftUI state.
final class ReaderViewportState: @unchecked Sendable {
    var width: CGFloat = 0
    var height: CGFloat = 0
    var offset: CGFloat = 0
}

#if os(macOS)
/// One AppKit scroll view owns the reader surface. The document view is a
/// SwiftUI hosting view sized to a fixed-height canvas from `ReaderLayout`, so
/// AppKit moves real frames when it scrolls instead of transforming the drawn
/// content. That keeps hit testing, accessibility frames, and drawing in one
/// coordinate space.
struct ReaderScrollSurface<Content: View>: NSViewRepresentable {
    var content: Content
    var layout: ReaderLayout?
    var washSlotID: ReaderSlotID?
    var scrollRequest: ReaderScrollRequest?
    var viewportState: ReaderViewportState
    var autoScroll: Bool
    var isScrubbing: Bool
    var onViewportChange: (CGSize, CGFloat) -> Void
    var onWindowChange: (CGFloat, ReaderScrollDirection) -> Void
    var onHold: () -> Void
    var onWashVisibilityChange: (Bool) -> Void
    var onEscape: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> ReaderScrollView {
        let scrollView = ReaderScrollView()
        // Hide the vertical scroller: the rail thumb and clock carry position.
        // Wide tables keep their own horizontal scroll indicator.
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.contentView.postsBoundsChangedNotifications = true
        // The reader body is one scrolling text element for the UI journeys:
        // a word tap is a coordinate tap inside this frame, so the tests need
        // a stable box to aim at.
        scrollView.setAccessibilityIdentifier(AccessibilityID.readerWash)

        let host = NSHostingView(rootView: content)
        // The canvas already has the layout's fixed height. Do not ask the
        // hosting view to measure the whole document intrinsically.
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = host
        let canvasHeight = host.heightAnchor.constraint(
            equalToConstant: max(layout?.contentHeight ?? 1, 1)
        )
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            host.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            canvasHeight,
        ])

        context.coordinator.install(
            scrollView: scrollView,
            host: host,
            heightConstraint: canvasHeight
        )
        return scrollView
    }

    func updateNSView(_ scrollView: ReaderScrollView, context: Context) {
        context.coordinator.update(parent: self, scrollView: scrollView)
    }

    static func dismantleNSView(_ scrollView: ReaderScrollView, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: ReaderScrollSurface
        var host: NSHostingView<Content>?
        weak var scrollView: ReaderScrollView?
        var layout: ReaderLayout?
        var washSlotID: ReaderSlotID?
        var lastRequest: ReaderScrollRequest?
        private var heightConstraint: NSLayoutConstraint?
        private var offset: CGFloat = 0
        private var viewportWidth: CGFloat = 0
        private var viewportHeight: CGFloat = 0
        private var viewportCoalescer = ReaderViewportCoalescer()
        private var scrollDirection: ReaderScrollDirection = .forward
        private var lastVisible = true
        private var holdDetector = HoldDetector()
        private var userDriving = false
        private var isProgrammaticScrolling = false
        private var isSyncing = false
        private var keyMonitor: Any?

        init(_ parent: ReaderScrollSurface) {
            self.parent = parent
            self.layout = parent.layout
            self.washSlotID = parent.washSlotID
        }

        func install(
            scrollView: ReaderScrollView,
            host: NSHostingView<Content>,
            heightConstraint: NSLayoutConstraint
        ) {
            self.scrollView = scrollView
            self.host = host
            self.heightConstraint = heightConstraint
            scrollView.onLayout = { [weak self] in self?.readMetrics() }
            scrollView.onEscape = parent.onEscape
            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(boundsChanged),
                name: NSView.boundsDidChangeNotification,
                object: scrollView.contentView
            )
            center.addObserver(
                self,
                selector: #selector(liveScrollStarted),
                name: NSScrollView.willStartLiveScrollNotification,
                object: scrollView
            )
            center.addObserver(
                self,
                selector: #selector(liveScrollEnded),
                name: NSScrollView.didEndLiveScrollNotification,
                object: scrollView
            )
            // Escape closes the open card or note wherever focus sits in the
            // reader. Clicking the text view moves AppKit's first responder, so
            // the scroll view's own `keyDown` cannot be the only path.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.keyCode == 53 else { return event }
                self.parent.onEscape()
                return nil
            }
            readMetrics()
        }

        func update(parent newParent: ReaderScrollSurface, scrollView: ReaderScrollView) {
            self.parent = newParent
            layout = newParent.layout
            washSlotID = newParent.washSlotID
            host?.rootView = newParent.content
            scrollView.onEscape = newParent.onEscape

            isSyncing = true
            updateCanvasHeight(newParent.layout?.contentHeight ?? 1)
            scrollView.layoutSubtreeIfNeeded()
            isSyncing = false

            if let request = newParent.scrollRequest,
               request.token != lastRequest?.token {
                apply(request)
            }
            readMetrics()
            refreshVisibility()
        }

        func dismantle() {
            NotificationCenter.default.removeObserver(self)
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
            scrollView?.onLayout = nil
            scrollView?.onEscape = nil
        }

        private func updateCanvasHeight(_ height: CGFloat) {
            let target = max(height, 1)
            guard let heightConstraint else { return }
            if abs(heightConstraint.constant - target) > 0.5 {
                heightConstraint.constant = target
            }
        }

        @objc private func boundsChanged() {
            readMetrics()
        }

        @objc private func liveScrollStarted() {
            userDriving = true
        }

        @objc private func liveScrollEnded() {
            userDriving = false
            holdDetector.endGesture()
        }

        private func readMetrics() {
            guard !isSyncing, let scrollView else { return }
            let clip = scrollView.contentView.bounds
            viewportWidth = clip.width
            viewportHeight = clip.height
            let nextOffset = clip.minY
            if nextOffset > offset + 0.5 {
                scrollDirection = .forward
            } else if nextOffset < offset - 0.5 {
                scrollDirection = .backward
            }
            offset = nextOffset
            parent.viewportState.width = viewportWidth
            parent.viewportState.height = viewportHeight
            parent.viewportState.offset = offset

            reportViewportIfNeeded()
            if holdDetector.scrollEvent(
                offset: offset,
                isDriving: userDriving,
                isFollowing: parent.autoScroll && !parent.isScrubbing
            ) {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onHold()
                }
            }
            updateWindowForCurrentOffset()
            refreshVisibility()
        }

        private func reportViewportIfNeeded() {
            guard viewportWidth > 0, viewportHeight > 0 else { return }
            guard viewportCoalescer.submit(
                width: viewportWidth,
                height: viewportHeight,
                offset: offset
            ) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let change = self.viewportCoalescer.take() else { return }
                self.parent.onViewportChange(
                    CGSize(width: change.width, height: change.height),
                    change.offset
                )
            }
        }

        private func updateWindowForCurrentOffset() {
            guard !isProgrammaticScrolling,
                  viewportWidth > 0,
                  viewportHeight > 0,
                  var current = layout,
                  abs(current.viewportWidth - viewportWidth) <= 0.5,
                  abs(current.viewportHeight - viewportHeight) <= 0.5 else { return }
            let previousPrepared = current.preparedRange
            current.setOffset(offset)
            layout = current
            guard current.preparedRange != previousPrepared else { return }
            let reportedOffset = offset
            let direction = scrollDirection
            DispatchQueue.main.async { [weak self] in
                self?.parent.onWindowChange(reportedOffset, direction)
            }
        }

        func refreshVisibility() {
            guard let layout else { return }
            let visible = layout.isWashVisible(
                washSlotID,
                offset: offset,
                viewportHeight: viewportHeight
            )
            guard visible != lastVisible else { return }
            lastVisible = visible
            DispatchQueue.main.async { [weak self] in
                self?.parent.onWashVisibilityChange(visible)
            }
        }

        private func apply(_ request: ReaderScrollRequest) {
            lastRequest = request
            guard let scrollView else { return }
            let clip = scrollView.contentView
            let contentHeight = layout?.contentHeight ?? scrollView.documentView?.frame.height ?? 0
            let maxY = max(0, contentHeight - viewportHeight)
            let targetY = min(max(request.offset, 0), maxY)
            let target = NSPoint(x: clip.bounds.origin.x, y: targetY)
            let currentY = clip.bounds.minY

            if request.animated, abs(targetY - currentY) > 0.5 {
                isProgrammaticScrolling = true
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.25
                    clip.animator().setBoundsOrigin(target)
                } completionHandler: { [weak self] in
                    Task { @MainActor in
                        guard let self, let scrollView = self.scrollView else { return }
                        self.isProgrammaticScrolling = false
                        scrollView.contentView.setBoundsOrigin(target)
                        scrollView.reflectScrolledClipView(scrollView.contentView)
                        self.readMetrics()
                    }
                }
            } else {
                isProgrammaticScrolling = false
                clip.setBoundsOrigin(target)
                scrollView.reflectScrolledClipView(clip)
            }
        }
    }
}

/// The AppKit scroll view the reader lives in. Escape closes the open card or
/// note when focus sits inside the reader surface.
final class ReaderScrollView: NSScrollView {
    var onLayout: (() -> Void)?
    var onEscape: (() -> Void)?

    /// The scroll view owns the reader's keyboard focus so Escape reaches
    /// `keyDown` while the reader is open.
    override var acceptsFirstResponder: Bool { true }

    /// Report the surface's real window rect. AppKit's default scroll-area
    /// frame can arrive empty when the document view is taller than the clip
    /// view, which leaves coordinate taps with no usable target.
    override func accessibilityFrame() -> NSRect {
        guard let window else { return super.accessibilityFrame() }
        return window.convertToScreen(convert(bounds, to: nil))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window.firstResponder !== self else { return }
        window.makeFirstResponder(self)
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let onEscape {
            onEscape()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if let onEscape {
            onEscape()
        } else {
            super.cancelOperation(sender)
        }
    }
}
#else
/// One `UIScrollView` owns the reader surface, exactly as AppKit owns it on
/// macOS. The document is a SwiftUI hosting controller sized to a fixed-height
/// canvas, so scrolling moves real frames; hit testing, accessibility frames
/// and drawing stay in one coordinate space on both platforms.
struct ReaderScrollSurface<Content: View>: UIViewRepresentable {
    var content: Content
    var layout: ReaderLayout?
    var washSlotID: ReaderSlotID?
    var scrollRequest: ReaderScrollRequest?
    var viewportState: ReaderViewportState
    var autoScroll: Bool
    var isScrubbing: Bool
    var onViewportChange: (CGSize, CGFloat) -> Void
    var onWindowChange: (CGFloat, ReaderScrollDirection) -> Void
    var onHold: () -> Void
    var onWashVisibilityChange: (Bool) -> Void
    var onEscape: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ReaderScrollView {
        let scrollView = ReaderScrollView()
        scrollView.alwaysBounceVertical = true
        // Hide the vertical indicator: the rail thumb and clock carry position.
        // Wide tables keep their own horizontal scroll indicator.
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        // SwiftUI already places the surface inside the safe area; automatic
        // adjustment would add a second inset and shift the document.
        scrollView.contentInsetAdjustmentBehavior = .never
        // The reader body is one scrolling text element for the UI journeys:
        // a word tap is a coordinate tap inside this frame, so the tests need
        // a stable box to aim at.
        scrollView.accessibilityIdentifier = AccessibilityID.readerWash
        context.coordinator.install(scrollView: scrollView)
        return scrollView
    }

    func updateUIView(_ scrollView: ReaderScrollView, context: Context) {
        context.coordinator.update(parent: self, scrollView: scrollView)
    }

    static func dismantleUIView(_ scrollView: ReaderScrollView, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ReaderScrollSurface
        var host: UIHostingController<Content>?
        weak var scrollView: ReaderScrollView?
        var layout: ReaderLayout?
        var washSlotID: ReaderSlotID?
        var lastRequest: ReaderScrollRequest?
        private var offset: CGFloat = 0
        private var viewportWidth: CGFloat = 0
        private var viewportHeight: CGFloat = 0
        private var viewportCoalescer = ReaderViewportCoalescer()
        private var scrollDirection: ReaderScrollDirection = .forward
        private var lastVisible = true
        private var holdDetector = HoldDetector()
        private var userDriving = false
        private var isProgrammaticScrolling = false
        private var isSyncing = false
        private var heightConstraint: NSLayoutConstraint?

        init(_ parent: ReaderScrollSurface) {
            self.parent = parent
            self.layout = parent.layout
            self.washSlotID = parent.washSlotID
        }

        func install(scrollView: ReaderScrollView) {
            self.scrollView = scrollView
            scrollView.delegate = self
            scrollView.onLayout = { [weak self] in self?.readMetrics() }
            scrollView.onEscape = parent.onEscape

            let host = UIHostingController(rootView: parent.content)
            host.view.translatesAutoresizingMaskIntoConstraints = false
            host.view.backgroundColor = .clear
            host.view.setContentHuggingPriority(.required, for: .vertical)
            scrollView.addSubview(host.view)
            let height = host.view.heightAnchor.constraint(
                equalToConstant: max(parent.layout?.contentHeight ?? 1, 1)
            )
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
                host.view.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
                host.view.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
                host.view.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
                height,
            ])
            self.host = host
            self.heightConstraint = height
            readMetrics()
        }

        func update(parent newParent: ReaderScrollSurface, scrollView: ReaderScrollView) {
            self.parent = newParent
            layout = newParent.layout
            washSlotID = newParent.washSlotID
            host?.rootView = newParent.content
            scrollView.onEscape = newParent.onEscape

            isSyncing = true
            updateCanvasHeight(newParent.layout?.contentHeight ?? 1)
            scrollView.layoutIfNeeded()
            isSyncing = false

            if let request = newParent.scrollRequest,
               request.token != lastRequest?.token {
                apply(request)
            }
            readMetrics()
            refreshVisibility()
        }

        func dismantle() {
            scrollView?.onLayout = nil
            scrollView?.onEscape = nil
            scrollView?.delegate = nil
        }

        private func updateCanvasHeight(_ height: CGFloat) {
            let target = max(height, 1)
            guard let heightConstraint else { return }
            if abs(heightConstraint.constant - target) > 0.5 {
                heightConstraint.constant = target
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            readMetrics()
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            userDriving = true
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                userDriving = false
                holdDetector.endGesture()
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            userDriving = false
            holdDetector.endGesture()
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            guard isProgrammaticScrolling else { return }
            isProgrammaticScrolling = false
            readMetrics()
        }

        private func readMetrics() {
            guard !isSyncing, let scrollView else { return }
            viewportWidth = scrollView.bounds.width
            viewportHeight = scrollView.bounds.height
            let nextOffset = scrollView.contentOffset.y
            if nextOffset > offset + 0.5 {
                scrollDirection = .forward
            } else if nextOffset < offset - 0.5 {
                scrollDirection = .backward
            }
            offset = nextOffset
            parent.viewportState.width = viewportWidth
            parent.viewportState.height = viewportHeight
            parent.viewportState.offset = offset

            reportViewportIfNeeded()
            if holdDetector.scrollEvent(
                offset: offset,
                isDriving: userDriving,
                isFollowing: parent.autoScroll && !parent.isScrubbing
            ) {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onHold()
                }
            }
            updateWindowForCurrentOffset()
            refreshVisibility()
        }

        private func reportViewportIfNeeded() {
            guard viewportWidth > 0, viewportHeight > 0 else { return }
            guard viewportCoalescer.submit(
                width: viewportWidth,
                height: viewportHeight,
                offset: offset
            ) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let change = self.viewportCoalescer.take() else { return }
                self.parent.onViewportChange(
                    CGSize(width: change.width, height: change.height),
                    change.offset
                )
            }
        }

        private func updateWindowForCurrentOffset() {
            guard !isProgrammaticScrolling,
                  viewportWidth > 0,
                  viewportHeight > 0,
                  var current = layout,
                  abs(current.viewportWidth - viewportWidth) <= 0.5,
                  abs(current.viewportHeight - viewportHeight) <= 0.5 else { return }
            let previousPrepared = current.preparedRange
            current.setOffset(offset)
            layout = current
            guard current.preparedRange != previousPrepared else { return }
            let reportedOffset = offset
            let direction = scrollDirection
            DispatchQueue.main.async { [weak self] in
                self?.parent.onWindowChange(reportedOffset, direction)
            }
        }

        func refreshVisibility() {
            guard let layout else { return }
            let visible = layout.isWashVisible(
                washSlotID,
                offset: offset,
                viewportHeight: viewportHeight
            )
            guard visible != lastVisible else { return }
            lastVisible = visible
            DispatchQueue.main.async { [weak self] in
                self?.parent.onWashVisibilityChange(visible)
            }
        }

        private func apply(_ request: ReaderScrollRequest) {
            lastRequest = request
            guard let scrollView else { return }
            let contentHeight = layout?.contentHeight ?? scrollView.contentSize.height
            let maxY = max(0, contentHeight - viewportHeight)
            let targetY = min(max(request.offset, 0), maxY)
            let currentY = scrollView.contentOffset.y

            if request.animated, abs(targetY - currentY) > 0.5 {
                isProgrammaticScrolling = true
                scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: true)
            } else {
                isProgrammaticScrolling = false
                scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
            }
        }
    }
}

/// The UIKit scroll view the reader lives in. Escape closes the open card or
/// note when a hardware keyboard sends it.
final class ReaderScrollView: UIScrollView {
    var onLayout: (() -> Void)?
    var onEscape: (() -> Void)?

    /// The scroll view owns the reader's keyboard focus so the Escape key
    /// command reaches the reader while it is open.
    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        guard onEscape != nil else { return super.keyCommands }
        return [
            UIKeyCommand(
                input: UIKeyCommand.inputEscape,
                modifierFlags: [],
                action: #selector(escapePressed)
            )
        ]
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !isFirstResponder else { return }
        becomeFirstResponder()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }

    @objc private func escapePressed() {
        onEscape?()
    }
}
#endif
