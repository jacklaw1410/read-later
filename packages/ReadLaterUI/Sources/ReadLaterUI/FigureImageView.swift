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
/// Tap opens the full image (Q21: enlarge covers images/figures only —
/// tables scroll, never enlarge). The sheet is the MVP enlarge; the
/// polished zoom UX waits on the Q21 design session, which also owns the
/// shell visual revamp. Pixel/beacon URLs stay on the placeholder and are
/// inert: there is nothing to enlarge.
public struct FigureImageView: View {
    private let imageURL: String?
    private let alt: String?
    private let caption: String
    private let onTapCaptionWord: (String) -> Void

    @StateObject private var loader: ArticleImageLoader
    @State private var enlarged = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        imageURL: String?,
        alt: String?,
        caption: String,
        cache: ArticleImageCache = .shared,
        onTapCaptionWord: @escaping (String) -> Void
    ) {
        self.imageURL = imageURL
        self.alt = alt
        self.caption = caption
        self.onTapCaptionWord = onTapCaptionWord
        self._loader = StateObject(wrappedValue: ArticleImageLoader(cache: cache))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            imageBox
            WashableText(text: caption, slots: [], wash: .idle, style: .note, tone: .skip) { _, word in
                onTapCaptionWord(word)
            }
        }
        .onAppear {
            // Fetch once when the block scrolls into view (§4). No
            // prefetch anywhere else; the loader dedups repeats.
            loader.load(url: imageURL, alt: alt)
        }
        .sheet(isPresented: $enlarged) {
            enlargedImage
        }
    }

    @ViewBuilder
    private var imageBox: some View {
        if let data = loader.imageData, let image = platformImage(from: data) {
            image
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .onTapGesture { enlarged = true }
                .accessibilityLabel(accessibleLabel)
                .accessibilityIdentifier(AccessibilityID.figureImage)
                .accessibilityAddTraits(.isButton)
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

    private var accessibleLabel: String {
        guard let alt, !alt.isEmpty else { return "Image" }
        return alt
    }

    private var enlargedImage: some View {
        VStack(spacing: 12) {
            if let data = loader.imageData, let image = platformImage(from: data) {
                image
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(accessibleLabel)
            }
            Button("Close", action: { enlarged = false })
                .buttonStyle(SecondaryActionButtonStyle())
                .frame(minHeight: Theme.minTarget)
                .accessibilityIdentifier(AccessibilityID.figureEnlargeClose)
        }
        .padding(Theme.screenGutter)
        .transaction { $0.disablesAnimations = reduceMotion }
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
