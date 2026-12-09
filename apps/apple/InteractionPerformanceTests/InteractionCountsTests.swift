import XCTest

final class InteractionCountsTests: XCTestCase {
    func test_rejectsNegativeWarmups() {
        XCTAssertThrowsError(try InteractionCounts(warmups: -1, measured: 20)) { error in
            XCTAssertEqual(error as? InteractionCounts.Error, .warmupsOutOfRange(-1))
        }
    }

    func test_rejectsZeroMeasuredSamples() {
        XCTAssertThrowsError(try InteractionCounts(warmups: 3, measured: 0)) { error in
            XCTAssertEqual(error as? InteractionCounts.Error, .measuredOutOfRange(0))
        }
    }

    func test_rejectsFewerThanFourIterations() {
        XCTAssertThrowsError(try InteractionCounts(warmups: 0, measured: 3)) { error in
            XCTAssertEqual(error as? InteractionCounts.Error, .iterationsOutOfRange(3))
        }
    }

    func test_acceptsTheReleaseRegime() throws {
        let counts = try InteractionCounts(warmups: 3, measured: 20)
        XCTAssertEqual(counts.iterations, 23)
    }
}
