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
