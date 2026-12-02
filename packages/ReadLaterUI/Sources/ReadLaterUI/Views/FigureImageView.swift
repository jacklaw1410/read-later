import ReadLaterCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Fetch-on-view figure. Placeholder first (calm type, alt-named), image
/// only if bytes arrive. Image load never blocks the wash: the loader runs
/// async and the caption below is tappable from the first frame.
///
/// The short placeholder is a tappable button with a zoom-in
/// affordance; the figcaption sits below it. Tap enlarges into a fixed-height
/// dialog (viewport 88%, capped at 700 pt) with layout-width zoom — `+`/`-`
/// controls plus Close, each a 44 pt target — and a pinch gesture where the
/// platform offers one. Pixel/beacon URLs stay on the inert placeholder:
/// there is nothing to enlarge.
public struct FigureImageView: View {
    private let imageURL: String?
    private let alt: String?
    private let caption: String
    private let pixelHint: PixelHint?
    private let onTapCaptionWord: (String) -> Void

    @StateObject private var loader: ArticleImageLoader
    @State private var enlarged = false
    @State private var zoom: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Button zoom step and clamp. The prototype zooms 1x–3x in halves.
    private static let minZoom: CGFloat = 1
    private static let maxZoom: CGFloat = 3
    private static let zoomStep: CGFloat = 0.5

    public init(
        imageURL: String?,
        alt: String?,
        caption: String,
        pixelHint: PixelHint? = nil,
        cache: ArticleImageCache = .shared,
        onTapCaptionWord: @escaping (String) -> Void
    ) {
        self.imageURL = imageURL
        self.alt = alt
        self.caption = caption
        self.pixelHint = pixelHint
        self.onTapCaptionWord = onTapCaptionWord
        self._loader = StateObject(wrappedValue: ArticleImageLoader(cache: cache))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            placeholder
            WashableText(text: caption, slots: [], washCursor: BlockWashState(), playback: PlaybackState(), style: .note, tone: .meta) { _, word in
                onTapCaptionWord(word)
            }
        }
        .onAppear {
            // Fetch once when the block scrolls into view (§4). No
            // prefetch anywhere else; the loader dedups repeats.
            loader.load(url: imageURL, alt: alt, pixelHint: pixelHint)
        }
        .sheet(isPresented: $enlarged) {
            enlargedDialog
        }
    }

    /// True when the URL names a real image worth fetching and enlarging.
    /// Pixel/beacon URLs render the inert placeholder instead.
    private var isEnlargeable: Bool {
        ArticleImageFilter.shouldFetch(url: imageURL, alt: alt, pixelHint: pixelHint)
    }

    private var enlargeLabel: String {
        figureEnlargeLabel(alt: alt)
    }

    @ViewBuilder
    private var placeholder: some View {
        if let data = loader.imageData, let image = platformImage(from: data) {
            Button(action: { enlarged = true }) {
                image
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .bottomTrailing) { zoomBadge }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(enlargeLabel)
            .accessibilityIdentifier(AccessibilityID.figurePlaceholder)
        } else if isEnlargeable {
            Button(action: { enlarged = true }) {
                ZStack {
                    LinearGradient(
                        colors: [Theme.line, Theme.skipSurface],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "photo")
                        .font(.system(size: 28))
                        .foregroundStyle(Theme.inkSecondary)
                }
                .frame(height: 120)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) { zoomBadge }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(enlargeLabel)
            .accessibilityIdentifier(AccessibilityID.figurePlaceholder)
        } else {
            ZStack {
                LinearGradient(
                    colors: [Theme.line, Theme.skipSurface],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "photo")
                    .font(.system(size: 28))
                    .foregroundStyle(Theme.inkSecondary)
            }
            .frame(height: 120)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel(accessibleLabel)
        }
    }

    /// Zoom-in affordance: a small stroked badge pinned to the placeholder's
    /// trailing corner, so the tap target reads tappable before VoiceOver.
    private var zoomBadge: some View {
        Image(systemName: "magnifyingglass")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.inkSecondary)
            .frame(width: 28, height: 28)
            .background(Theme.paper)
            .clipShape(Circle())
            .overlay(Circle().stroke(Theme.line, lineWidth: 1))
            .padding(8)
            .allowsHitTesting(false)
    }

    private var accessibleLabel: String {
        guard let alt, !alt.isEmpty else { return "Image" }
        return alt
    }

    // MARK: - Enlarge dialog

    private var enlargedDialog: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical], showsIndicators: true) {
                    dialogFigure(viewport: geo.size)
                        .frame(
                            minWidth: geo.size.width,
                            minHeight: geo.size.height,
                            alignment: .center
                        )
                }
                // The dialog marker lives on the image area, not the outer
                // stack: an identifier on the stack shadows the zoom bar
                // buttons below it, and the three controls lose their IDs.
                .accessibilityIdentifier(AccessibilityID.figureEnlarge)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            dialogBar
        }
        .frame(height: figureDialogHeight(viewportHeight: viewportHeight))
        .padding(Theme.screenGutter)
        .transaction { $0.disablesAnimations = reduceMotion }
    }

    @ViewBuilder
    private var dialogBar: some View {
        HStack(spacing: 8) {
            Button(action: { setZoom(zoom - Self.zoomStep) }) {
                Text("−")
                    .frame(minWidth: Theme.minTarget, minHeight: Theme.minTarget)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(zoom <= Self.minZoom + 0.01)
            .accessibilityLabel("Zoom out")
            .accessibilityIdentifier(AccessibilityID.figureZoomOut)
            Button(action: { setZoom(zoom + Self.zoomStep) }) {
                Text("+")
                    .frame(minWidth: Theme.minTarget, minHeight: Theme.minTarget)
            }
            .buttonStyle(SecondaryActionButtonStyle())
            .disabled(zoom >= Self.maxZoom - 0.01)
            .accessibilityLabel("Zoom in")
            .accessibilityIdentifier(AccessibilityID.figureZoomIn)
            Spacer()
            Button("Close", action: { enlarged = false })
                .buttonStyle(SecondaryActionButtonStyle())
                .frame(minHeight: Theme.minTarget)
                .accessibilityIdentifier(AccessibilityID.figureEnlargeClose)
        }
        .padding(.top, 12)
    }

    /// Layout-width zoom: the figure's width is the viewport times the zoom,
    /// so `+`/`-` reflow the scroll area and recenter like the prototype.
    @ViewBuilder
    private func dialogFigure(viewport size: CGSize) -> some View {
        if let data = loader.imageData, let image = platformImage(from: data) {
            image
                .resizable()
                .scaledToFit()
                .frame(width: max(1, size.width * zoom))
                .accessibilityLabel(accessibleLabel)
                .figurePinch(zoom: $zoom, range: Self.minZoom ... Self.maxZoom)
        } else {
            Text(accessibleLabel)
                .font(Theme.body())
                .foregroundStyle(Theme.inkSecondary)
                .padding()
        }
    }

    private func setZoom(_ next: CGFloat) {
        let clamped = min(Self.maxZoom, max(Self.minZoom, next))
        if reduceMotion {
            zoom = clamped
        } else {
            withAnimation(.easeOut(duration: 0.18)) { zoom = clamped }
        }
    }

    /// Screen height for the fixed dialog height. Falls back to 800 pt when
    /// no screen answers (tests, previews).
    private var viewportHeight: CGFloat {
        #if canImport(UIKit)
        let height = UIScreen.main.bounds.height
        return height > 0 ? height : 800
        #elseif canImport(AppKit)
        if let height = NSScreen.main?.frame.height, height > 0 { return height }
        return 800
        #else
        return 800
        #endif
    }

    private func platformImage(from data: Data) -> Image? {
        #if canImport(UIKit)
        guard let ui = UIImage(data: data) else { return nil }
        return Image(uiImage: ui)
        #elseif canImport(AppKit)
        guard let ns = NSImage(data: data) else { return nil }
        return Image(nsImage: ns)
        #else
        return nil
        #endif
    }
}

/// Pinch-to-zoom on the enlarged figure, where the platform offers a
/// magnification gesture (iOS 18 / macOS 15 and later). Older systems keep
/// the `+`/`-` controls, so zoom is never gesture-only.
private struct FigurePinchModifier: ViewModifier {
    @Binding var zoom: CGFloat
    var range: ClosedRange<CGFloat>

    @State private var startZoom: CGFloat?

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content.gesture(
                MagnifyGesture()
                    .onChanged { value in
                        if startZoom == nil { startZoom = zoom }
                        zoom = min(range.upperBound, max(range.lowerBound, (startZoom ?? zoom) * value.magnification))
                    }
                    .onEnded { _ in startZoom = nil }
            )
        } else {
            content
        }
    }
}

private extension View {
    @ViewBuilder
    func figurePinch(zoom: Binding<CGFloat>, range: ClosedRange<CGFloat>) -> some View {
        modifier(FigurePinchModifier(zoom: zoom, range: range))
    }
}
