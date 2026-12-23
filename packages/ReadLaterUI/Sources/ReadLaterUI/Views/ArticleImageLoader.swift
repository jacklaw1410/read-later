import Combine
import Foundation
import ReadLaterCore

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
                self.imageData = nil
                self.attemptedURL = nil
            }
            self.isLoading = false
        }
    }
}
