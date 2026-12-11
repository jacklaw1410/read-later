// Generated from benchmarks/native/stage-rows.json by tools/benchmark. Do not edit.
import XCTest

final class StagePerformanceTests: StagePerformanceHarness {
    func testAggregateExtract() throws {
        try measure(.extract)
    }
    func testAggregatePlan() throws {
        try measure(.plan)
    }
    func testAggregateInvariant() throws {
        try measure(.invariant)
    }
    func testAggregateSha256() throws {
        try measure(.sha256)
    }
    func testAggregateSave() throws {
        try measure(.save)
    }
    func testAggregateSeed() throws {
        try measure(.seed)
    }
    func testAggregateLibrary() throws {
        try measure(.library)
    }
    func testAggregateRecord() throws {
        try measure(.record)
    }
    func testAggregateRead() throws {
        try measure(.read)
    }

    func testExtract027Hn() throws {
        try measure(.extract, fixture: "027-hn")
    }
    func testExtract095Sciencedaily() throws {
        try measure(.extract, fixture: "095-sciencedaily")
    }
    func testExtract004Averages() throws {
        try measure(.extract, fixture: "004-averages")
    }
    func testExtract005GreatWork() throws {
        try measure(.extract, fixture: "005-great-work")
    }

    func testPlan027Hn() throws {
        try measure(.plan, fixture: "027-hn")
    }
    func testPlan095Sciencedaily() throws {
        try measure(.plan, fixture: "095-sciencedaily")
    }
    func testPlan004Averages() throws {
        try measure(.plan, fixture: "004-averages")
    }
    func testPlan005GreatWork() throws {
        try measure(.plan, fixture: "005-great-work")
    }

    func testInvariant027Hn() throws {
        try measure(.invariant, fixture: "027-hn")
    }
    func testInvariant095Sciencedaily() throws {
        try measure(.invariant, fixture: "095-sciencedaily")
    }
    func testInvariant004Averages() throws {
        try measure(.invariant, fixture: "004-averages")
    }
    func testInvariant005GreatWork() throws {
        try measure(.invariant, fixture: "005-great-work")
    }

    func testSha256027Hn() throws {
        try measure(.sha256, fixture: "027-hn")
    }
    func testSha256095Sciencedaily() throws {
        try measure(.sha256, fixture: "095-sciencedaily")
    }
    func testSha256004Averages() throws {
        try measure(.sha256, fixture: "004-averages")
    }
    func testSha256005GreatWork() throws {
        try measure(.sha256, fixture: "005-great-work")
    }

    func testSave027Hn() throws {
        try measure(.save, fixture: "027-hn")
    }
    func testSave095Sciencedaily() throws {
        try measure(.save, fixture: "095-sciencedaily")
    }
    func testSave004Averages() throws {
        try measure(.save, fixture: "004-averages")
    }
    func testSave005GreatWork() throws {
        try measure(.save, fixture: "005-great-work")
    }

    func testSeed027Hn() throws {
        try measure(.seed, fixture: "027-hn")
    }
    func testSeed095Sciencedaily() throws {
        try measure(.seed, fixture: "095-sciencedaily")
    }
    func testSeed004Averages() throws {
        try measure(.seed, fixture: "004-averages")
    }
    func testSeed005GreatWork() throws {
        try measure(.seed, fixture: "005-great-work")
    }

    func testLibrary027Hn() throws {
        try measure(.library, fixture: "027-hn")
    }
    func testLibrary095Sciencedaily() throws {
        try measure(.library, fixture: "095-sciencedaily")
    }
    func testLibrary004Averages() throws {
        try measure(.library, fixture: "004-averages")
    }
    func testLibrary005GreatWork() throws {
        try measure(.library, fixture: "005-great-work")
    }

    func testRecord027Hn() throws {
        try measure(.record, fixture: "027-hn")
    }
    func testRecord095Sciencedaily() throws {
        try measure(.record, fixture: "095-sciencedaily")
    }
    func testRecord004Averages() throws {
        try measure(.record, fixture: "004-averages")
    }
    func testRecord005GreatWork() throws {
        try measure(.record, fixture: "005-great-work")
    }

    func testRead027Hn() throws {
        try measure(.read, fixture: "027-hn")
    }
    func testRead095Sciencedaily() throws {
        try measure(.read, fixture: "095-sciencedaily")
    }
    func testRead004Averages() throws {
        try measure(.read, fixture: "004-averages")
    }
    func testRead005GreatWork() throws {
        try measure(.read, fixture: "005-great-work")
    }
}

final class JourneyPerformanceTests: JourneyPerformanceHarness {
    func testJourney027Hn() throws {
        try measureJourney(fixture: "027-hn")
    }
    func testJourney095Sciencedaily() throws {
        try measureJourney(fixture: "095-sciencedaily")
    }
    func testJourney004Averages() throws {
        try measureJourney(fixture: "004-averages")
    }
    func testJourney005GreatWork() throws {
        try measureJourney(fixture: "005-great-work")
    }
}
