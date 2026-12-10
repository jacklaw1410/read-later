import XCTest

/// One journey test per corpus fixture (#153). Each journey runs extract,
/// plan, sha256, save and seed in order on one fixture, with one signpost
/// metric per segment; the journey total is derived downstream from those
/// segment rows. The stage arm tests stay as they are.
final class JourneyPerformanceTests: StagePerformanceHarness {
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
