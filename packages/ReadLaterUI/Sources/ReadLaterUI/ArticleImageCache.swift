import Combine
import Foundation

#if canImport(CryptoKit)
import CryptoKit
#endif

/// Fetch-on-view image support for figure/image blocks (§4).
///
/// Extract keeps `imageURL`+alt only. This file fetches once when the block
/// scrolls into view and the network is up, into a 7-day disk cache that
/// lives OUTSIDE the offline-safe assets (Application Support). Offline
/// serves the cache; a miss renders the calm placeholder, never a spinner
/// that blocks the wash. No prefetch, no srcset sweep beyond the first
/// candidate (the extractor keeps one URL).
public enum ArticleImageFilter {
    /// 7-day cache TTL, §4.
    public static let cacheTTL: TimeInterval = 7 * 24 * 60 * 60

    /// Substrings that mark a tracking/beacon image. Matched against the
    /// URL plus the alt text, lowercased.
    static let pixelTokens = ["trans_1x1", "trans1x1", "spacer", "pixel", "beacon", "1x1"]

    /// True when the block should attempt a fetch. False for a missing URL
    /// and for pixel/beacon names. Width/height (`width==1 && height==1`),
    /// `aria-hidden` and hidden CSS are NOT in `Block`, so the extractor
    /// cannot pass them yet — Q21 session input: add pixel hints to the
    /// image seam or confirm URL+alt matching is the whole filter.
    public static func shouldFetch(url urlString: String?, alt: String?) -> Bool {
        guard let raw = urlString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return false }
        let haystack = (raw + " " + (alt ?? "")).lowercased()
        return !pixelTokens.contains(where: { haystack.contains($0) })
    }
}

/// 7-day disk cache for fetched article images. One file per URL, keyed by
/// hash, with the TTL enforced on modification date. Kept in Caches, never
/// in the offline-safe asset directory, so an OS purge costs images only.
public final class ArticleImageCache: Sendable {
    public static let shared = ArticleImageCache()

    private let directory: URL
    private let ttl: TimeInterval
    private let clock: @Sendable () -> Date

    public init(
        directory: URL? = nil,
        ttl: TimeInterval = ArticleImageFilter.cacheTTL,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = base.appendingPathComponent("ReadLaterImages", isDirectory: true)
        }
        self.ttl = ttl
        self.clock = clock
    }

    /// Stable filename for a URL. SHA-256 hex on Apple platforms.
    public func cacheKey(for urlString: String) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(urlString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        var hash: UInt64 = 1469598103934665603
        for byte in urlString.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(format: "%016llx", hash)
        #endif
    }

    private func fileURL(for urlString: String) -> URL {
        directory.appendingPathComponent(cacheKey(for: urlString))
    }

    /// Cached bytes, or nil on miss/expiry. Expiry reads the file's
    /// modification date against `ttl`.
    public func data(for urlString: String) -> Data? {
        let url = fileURL(for: urlString)
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
              let modified = values.contentModificationDate,
              clock().timeIntervalSince(modified) <= ttl
        else { return nil }
        return try? Data(contentsOf: url)
    }

    public func store(_ data: Data, for urlString: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL(for: urlString), options: .atomic)
    }
}

/// One fetch per block appearance. States: placeholder → loading (still the
/// placeholder, never a spinner) → image or back to placeholder on failure.
/// Image load never blocks the wash: the view renders calm type first and
/// swaps in the image only if bytes arrive.
@MainActor
public final class ArticleImageLoader: ObservableObject {
    @Published public private(set) var imageData: Data?
    @Published public private(set) var isLoading = false

    private let cache: ArticleImageCache
    private var attemptedURL: String?

    public init(cache: ArticleImageCache = .shared) {
        self.cache = cache
    }

    /// Fetch once for this URL. Repeat calls with the same URL are no-ops;
    /// a pixel/missing URL never attempts. Offline (`notConnected` and
    /// friends) serves the cache, else the placeholder stays.
    public func load(url urlString: String?, alt: String?) {
        guard ArticleImageFilter.shouldFetch(url: urlString, alt: alt),
              let urlString, let url = URL(string: urlString)
        else { return }
        guard attemptedURL != urlString else { return }
        attemptedURL = urlString
        if let cached = cache.data(for: urlString) {
            imageData = cached
            return
        }
        isLoading = true
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                try? cache.store(data, for: urlString)
                self.imageData = data
            } catch {
                // Offline or dead src: the cache had its chance above.
                // The placeholder stays; alt names it for accessibility.
                self.imageData = nil
            }
            self.isLoading = false
        }
    }
}
