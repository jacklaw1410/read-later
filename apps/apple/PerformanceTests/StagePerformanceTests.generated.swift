import XCTest

final class StagePerformanceTests: StagePerformanceHarness {
    func testExtract() throws {
        try measure(.extract, fixture: "long-article-480")
    }

    func testPlan() throws {
        try measure(.plan, fixture: "long-article-480")
    }

    func testInvariant() throws {
        try measure(.invariant, fixture: "long-article-480")
    }

    func testSha256() throws {
        try measure(.sha256, fixture: "long-article-480")
    }

    func testSave() throws {
        try measure(.save, fixture: "long-article-480")
    }

    func testSeed() throws {
        try measure(.seed, fixture: "long-article-480")
    }

    func testLibrary() throws {
        try measure(.library, fixture: "long-article-480")
    }

    func testRecord() throws {
        try measure(.record, fixture: "long-article-480")
    }

    func testRead() throws {
        try measure(.read, fixture: "long-article-480")
    }
}

final class JourneySegmentsPerformanceTests: JourneySegmentsPerformanceHarness {
    func testJourneyLongArticle480() throws {
        try measureJourney(fixture: "long-article-480")
    }
}
