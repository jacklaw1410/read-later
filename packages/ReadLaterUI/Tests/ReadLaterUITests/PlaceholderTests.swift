import Testing
import ReadLaterCore
import ReadLaterUI
import Foundation

@MainActor
@Test func packageLinks() {
    #expect(WashState().wordIndex == nil)
}

// MARK: - Image pixel filter (§4)

@Test func normalImageURLFetches() {
    #expect(ArticleImageFilter.shouldFetch(url: "https://example.com/photo.jpg", alt: "A reader") == true)
}

@Test func missingURLNeverFetches() {
    #expect(ArticleImageFilter.shouldFetch(url: nil, alt: "A reader") == false)
    #expect(ArticleImageFilter.shouldFetch(url: "  ", alt: nil) == false)
}

@Test func beaconNamesNeverFetch() {
    for token in ["trans_1x1", "spacer", "pixel", "beacon", "1x1"] {
        #expect(
            ArticleImageFilter.shouldFetch(url: "https://example.com/\(token).gif", alt: nil) == false,
            "token \(token) must not fetch"
        )
    }
}

@Test func altBeaconNameNeverFetches() {
    #expect(ArticleImageFilter.shouldFetch(url: "https://example.com/a.gif", alt: "spacer") == false)
}

@Test func photoWordDoesNotTripPixelFilter() {
    // "pixel" is a substring risk ("pixels"); the spec tokens are whole
    // names — a plain photo URL must still fetch.
    #expect(ArticleImageFilter.shouldFetch(url: "https://example.com/photos/sunset.jpg", alt: nil) == true)
}

@Test func oneByOnePixelHintNeverFetches() {
    #expect(
        ArticleImageFilter.shouldFetch(
            url: "https://example.com/photo.jpg",
            alt: nil,
            pixelHint: PixelHint(width: 1, height: 1)
        ) == false
    )
}

@Test func ariaHiddenPixelHintNeverFetches() {
    #expect(
        ArticleImageFilter.shouldFetch(
            url: "https://example.com/photo.jpg",
            alt: nil,
            pixelHint: PixelHint(ariaHidden: true)
        ) == false
    )
}

@Test func hiddenPixelHintNeverFetches() {
    #expect(
        ArticleImageFilter.shouldFetch(
            url: "https://example.com/photo.jpg",
            alt: nil,
            pixelHint: PixelHint(hidden: true)
        ) == false
    )
}

@Test func ordinaryPixelHintStillFetches() {
    #expect(
        ArticleImageFilter.shouldFetch(
            url: "https://example.com/photo.jpg",
            alt: nil,
            pixelHint: PixelHint(width: 640, height: 480)
        ) == true
    )
}

// MARK: - Image loader: cache, offline retry, pixel hint

#if canImport(SwiftUI)

@MainActor
private func imageCache() -> ArticleImageCache {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    return ArticleImageCache(directory: dir, ttl: 60)
}

@MainActor
private func waitForImage(_ loader: ArticleImageLoader, spins: Int = 400) async {
    for _ in 0..<spins {
        if loader.imageData != nil || !loader.isLoading { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
@Test func loaderServesCacheWithoutNetwork() async throws {
    let cache = imageCache()
    let url = "https://example.com/cached.jpg"
    try cache.store(Data([1, 2, 3]), for: url)
    let loader = ArticleImageLoader(cache: cache, fetch: { _ in
        throw URLError(.badServerResponse)
    })

    loader.load(url: url, alt: nil)
    await waitForImage(loader)

    #expect(loader.imageData == Data([1, 2, 3]))
    #expect(loader.isLoading == false)
}

@MainActor
@Test func loaderRetriesAfterOfflineFailureAndServesCache() async throws {
    let cache = imageCache()
    let url = "https://example.com/offline.jpg"
    let loader = ArticleImageLoader(cache: cache, fetch: { _ in
        throw URLError(.notConnectedToInternet)
    })

    loader.load(url: url, alt: nil)
    await waitForImage(loader)
    #expect(loader.imageData == nil)

    // The failed attempt cleared its dedup mark, so a later appearance
    // can serve bytes cached after the network returned.
    try cache.store(Data([7]), for: url)
    loader.load(url: url, alt: nil)
    await waitForImage(loader)
    #expect(loader.imageData == Data([7]))
}

@MainActor
@Test func loaderSkipsPixelHintWithoutFetching() async {
    let loader = ArticleImageLoader(cache: imageCache(), fetch: { _ in
        throw URLError(.badServerResponse)
    })

    loader.load(
        url: "https://example.com/pixel.gif",
        alt: "Tracking pixel",
        pixelHint: PixelHint(width: 1, height: 1)
    )

    #expect(loader.imageData == nil)
    #expect(loader.isLoading == false)
}
#endif
