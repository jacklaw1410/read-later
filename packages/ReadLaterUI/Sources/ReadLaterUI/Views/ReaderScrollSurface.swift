#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI

/// A request to centre a block in the reader viewport. The token lets the
/// surface tell a new request from the previous one.
struct ReaderScrollRequest: Equatable {
    var token: Int
    var blockID: Int
}

/// Content-space frames for every reader block, measured inside the hosted
/// document so the scroll surface can aim the return-to-wash scroll and decide
/// whether the wash is on screen.
struct ReaderBlockFrameKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] { [:] }

    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Whether the wash block sits inside the viewport. Both platforms read the
/// same frames and offsets, so the rule lives in one place.
enum ReaderWashVisibility {
    static func isVisible(
        washBlockID: Int?,
        blockFrames: [Int: CGRect],
        offset: CGFloat,
        viewportHeight: CGFloat
    ) -> Bool {
        guard let washBlockID, let frame = blockFrames[washBlockID], viewportHeight > 0 else {
            return true
        }
        let onScreen = frame.midY - offset
        return onScreen >= 0 && onScreen <= viewportHeight
    }
}

/// The coordinate space the hosted document measures its blocks in.
enum ReaderDocumentSpace {
    static let name = "readerContent"
}

/// The reader body inside the platform scroll surface. Preferences cannot
/// cross the hosting-view boundary, so the measurements the surface needs are
/// read here and written into the reader's own state.
struct ReaderDocument<Content: View>: View {
    let content: Content
    @Binding var blockFrames: [Int: CGRect]

    var body: some View {
        content
            .coordinateSpace(name: ReaderDocumentSpace.name)
            .onPreferenceChange(ReaderBlockFrameKey.self) { frames in
                DispatchQueue.main.async {
                    if frames != blockFrames { blockFrames = frames }
                }
            }
    }
}

#if os(macOS)
/// One AppKit scroll view owns the reader surface. The document view is a
/// SwiftUI hosting view sized to the content, so AppKit moves real frames when
/// it scrolls instead of transforming the drawn content. That keeps hit
/// testing, accessibility frames, and drawing in one coordinate space.
struct ReaderScrollSurface<Content: View>: NSViewRepresentable {
    var content: Content
    var blockFrames: [Int: CGRect]
    var washBlockID: Int?
    var scrollRequest: ReaderScrollRequest?
    var onOffsetChange: (CGFloat) -> Void
    var onUserDrivingChange: (Bool) -> Void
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
        host.sizingOptions = [.intrinsicContentSize]
        host.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = host
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            host.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
        ])

        context.coordinator.install(scrollView: scrollView, host: host)
        return scrollView
    }

    func updateNSView(_ scrollView: ReaderScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.host?.rootView = content
        coordinator.blockFrames = blockFrames
        coordinator.washBlockID = washBlockID
        coordinator.refreshVisibility()
        scrollView.onEscape = onEscape
        if let request = scrollRequest, request != coordinator.lastRequest {
            coordinator.lastRequest = request
            if let frame = blockFrames[request.blockID] {
                coordinator.scroll(to: frame.midY, animated: true)
            }
        }
    }

    static func dismantleNSView(_ scrollView: ReaderScrollView, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: ReaderScrollSurface
        var host: NSHostingView<Content>?
        weak var scrollView: ReaderScrollView?
        var blockFrames: [Int: CGRect] = [:]
        var washBlockID: Int?
        var lastRequest: ReaderScrollRequest?
        private var offset: CGFloat = 0
        private var viewportHeight: CGFloat = 0
        private var lastVisible = true
        private var keyMonitor: Any?

        init(_ parent: ReaderScrollSurface) {
            self.parent = parent
        }

        func install(scrollView: ReaderScrollView, host: NSHostingView<Content>) {
            self.scrollView = scrollView
            self.host = host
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

        func dismantle() {
            NotificationCenter.default.removeObserver(self)
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
            scrollView?.onLayout = nil
        }

        @objc private func boundsChanged() {
            readMetrics()
        }

        @objc private func liveScrollStarted() {
            parent.onUserDrivingChange(true)
        }

        @objc private func liveScrollEnded() {
            parent.onUserDrivingChange(false)
        }

        private func readMetrics() {
            guard let scrollView else { return }
            let clip = scrollView.contentView.bounds
            offset = clip.minY
            viewportHeight = clip.height
            // Layout runs inside SwiftUI's update pass; notifying the reader
            // there would mutate its state mid-update.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.parent.onOffsetChange(self.offset)
                self.refreshVisibility()
            }
        }

        func refreshVisibility() {
            let visible = ReaderWashVisibility.isVisible(
                washBlockID: washBlockID,
                blockFrames: blockFrames,
                offset: offset,
                viewportHeight: viewportHeight
            )
            guard visible != lastVisible else { return }
            lastVisible = visible
            parent.onWashVisibilityChange(visible)
        }

        func scroll(to contentMidY: CGFloat, animated: Bool) {
            guard let scrollView else { return }
            let clip = scrollView.contentView
            let contentHeight = scrollView.documentView?.frame.height ?? 0
            let maxY = max(0, contentHeight - clip.bounds.height)
            let y = min(max(contentMidY - clip.bounds.height / 2, 0), maxY)
            let target = NSPoint(x: clip.bounds.origin.x, y: y)
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.25
                    clip.animator().setBoundsOrigin(target)
                } completionHandler: {
                    Task { @MainActor in
                        scrollView.reflectScrolledClipView(clip)
                    }
                }
            } else {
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
/// macOS. The document is a SwiftUI hosting controller sized to its content,
/// so scrolling moves real frames; hit testing, accessibility frames and
/// drawing stay in one coordinate space on both platforms.
struct ReaderScrollSurface<Content: View>: UIViewRepresentable {
    var content: Content
    var blockFrames: [Int: CGRect]
    var washBlockID: Int?
    var scrollRequest: ReaderScrollRequest?
    var onOffsetChange: (CGFloat) -> Void
    var onUserDrivingChange: (Bool) -> Void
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
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.update(content: content)
        coordinator.blockFrames = blockFrames
        coordinator.washBlockID = washBlockID
        coordinator.refreshVisibility()
        scrollView.onEscape = onEscape
        if let request = scrollRequest, request != coordinator.lastRequest {
            coordinator.lastRequest = request
            if let frame = blockFrames[request.blockID] {
                coordinator.scroll(to: frame.midY, animated: true)
            }
        }
    }

    static func dismantleUIView(_ scrollView: ReaderScrollView, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ReaderScrollSurface
        var host: UIHostingController<Content>?
        weak var scrollView: ReaderScrollView?
        var blockFrames: [Int: CGRect] = [:]
        var washBlockID: Int?
        var lastRequest: ReaderScrollRequest?
        private var offset: CGFloat = 0
        private var viewportHeight: CGFloat = 0
        private var lastVisible = true
        private var heightConstraint: NSLayoutConstraint?
        private var lastWidth: CGFloat = 0

        init(_ parent: ReaderScrollSurface) {
            self.parent = parent
        }

        func install(scrollView: ReaderScrollView) {
            self.scrollView = scrollView
            scrollView.delegate = self
            scrollView.onLayout = { [weak self] in self?.layoutDocument() }
            scrollView.onEscape = parent.onEscape

            let host = UIHostingController(rootView: parent.content)
            host.view.translatesAutoresizingMaskIntoConstraints = false
            host.view.backgroundColor = .clear
            host.view.setContentHuggingPriority(.required, for: .vertical)
            scrollView.addSubview(host.view)
            let height = host.view.heightAnchor.constraint(equalToConstant: 1)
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

        func update(content: Content) {
            host?.rootView = content
            layoutDocument()
        }

        func dismantle() {
            scrollView?.onLayout = nil
            scrollView?.onEscape = nil
            scrollView?.delegate = nil
        }

        func layoutDocument() {
            guard let scrollView, let host else { return }
            let width = scrollView.bounds.width
            guard width > 0 else { return }
            if abs(width - lastWidth) > 0.5 {
                lastWidth = width
            }
            let height = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
            if abs((heightConstraint?.constant ?? 0) - height) > 0.5 {
                heightConstraint?.constant = max(height, 1)
            }
            readMetrics()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            readMetrics()
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            parent.onUserDrivingChange(true)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                parent.onUserDrivingChange(false)
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            parent.onUserDrivingChange(false)
        }

        private func readMetrics() {
            guard let scrollView else { return }
            offset = scrollView.contentOffset.y
            viewportHeight = scrollView.bounds.height
            // Layout runs inside SwiftUI's update pass; notifying the reader
            // there would mutate its state mid-update.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.parent.onOffsetChange(self.offset)
                self.refreshVisibility()
            }
        }

        func refreshVisibility() {
            let visible = ReaderWashVisibility.isVisible(
                washBlockID: washBlockID,
                blockFrames: blockFrames,
                offset: offset,
                viewportHeight: viewportHeight
            )
            guard visible != lastVisible else { return }
            lastVisible = visible
            parent.onWashVisibilityChange(visible)
        }

        func scroll(to contentMidY: CGFloat, animated: Bool) {
            guard let scrollView else { return }
            let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
            let y = min(max(contentMidY - scrollView.bounds.height / 2, 0), maxY)
            scrollView.setContentOffset(CGPoint(x: 0, y: y), animated: animated)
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
