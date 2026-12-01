import Combine
import Foundation
import ReadLaterCore

/// One fetch per block appearance. States: placeholder → loading (still the
/// placeholder, never a spinner) → image or back to placeholder on failure.
/// Image load never blocks the wash: the view renders calm type first and
/// swaps in the image only if bytes arrive.
@MainActor
public final class ArticleImageLoader: ObservableObject {
    @Published public private(set) var imageData: Data?
    @Published public private(set) var isLoading = false

    private let cache: ArticleImageCache
    private let fetch: @Sendable (URL) async throws -> Data
    private var attemptedURL: String?

    public init(
        cache: ArticleImageCache = .shared,
        fetch: @escaping @Sendable (URL) async throws -> Data = { url in
            try await URLSession.shared.data(from: url).0
        }
    ) {
        self.cache = cache
        self.fetch = fetch
    }

    /// Fetch once for this URL. Repeat calls with the same URL are no-ops;
    /// a pixel/missing URL never attempts. Offline serves the cache, else
    /// the placeholder stays. A failed attempt clears the dedup mark, so a
    /// later view appearance retries once the network returns.
    ///
    /// The disk read and write run off the main actor. A large cached image
    /// must never hold the wash or the reader's first frame.
    public func load(url urlString: String?, alt: String?, pixelHint: PixelHint? = nil) {
        guard ArticleImageFilter.shouldFetch(url: urlString, alt: alt, pixelHint: pixelHint),
              let urlString, let url = URL(string: urlString)
        else { return }
        guard attemptedURL != urlString else { return }
        attemptedURL = urlString
        isLoading = true
        Task {
            let cache = self.cache
            let cached = await Task.detached(priority: .utility) {
                cache.data(for: urlString)
            }.value
            if let cached {
                self.imageData = cached
                self.isLoading = false
                return
            }
            do {
                let data = try await self.fetch(url)
                try? await Task.detached(priority: .utility) {
                    try cache.store(data, for: urlString)
                }.value
                self.imageData = data
            } catch {
                // Offline or dead src: the cache had its chance above.
                // The placeholder stays; alt names it for accessibility.
                // Clear the mark so a later appearance can retry.
                self.imageData = nil
                self.attemptedURL = nil
            }
            self.isLoading = false
        }
    }
}
