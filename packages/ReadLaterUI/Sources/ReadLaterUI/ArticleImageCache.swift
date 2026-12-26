import Foundation
import ReadLaterCore

#if canImport(CryptoKit)
import CryptoKit
#endif

public enum ArticleImageFilter {
    public static let cacheTTL: TimeInterval = 7 * 24 * 60 * 60

    static let pixelTokens = ["trans_1x1", "trans1x1", "spacer", "pixel", "beacon", "1x1"]

    public static func shouldFetch(url urlString: String?, alt: String?, pixelHint: PixelHint? = nil) -> Bool {
        guard let raw = urlString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return false }
        return !isTrackingPixel(url: raw, alt: alt, pixelHint: pixelHint)
    }

    public static func isTrackingPixel(url urlString: String?, alt: String?, pixelHint: PixelHint? = nil) -> Bool {
        if let hint = pixelHint {
            if hint.hidden == true || hint.ariaHidden == true { return true }
            if hint.width == 1 && hint.height == 1 { return true }
        }
        let haystack = ((urlString ?? "") + " " + (alt ?? "")).lowercased()
        return pixelTokens.contains(where: { haystack.contains($0) })
    }
}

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
