import XCTest

final class JourneyPerformanceTests: JourneyPerformanceHarness {
    func testJourneyLongArticle480() throws {
        try measureJourney(fixture: "long-article-480")
    }
}
