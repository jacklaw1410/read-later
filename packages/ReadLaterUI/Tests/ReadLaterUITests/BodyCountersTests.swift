import Foundation
import ReadLaterUI
import XCTest

/// The #184 body-counter registry: inert by default, cumulative when the
/// app target enables it, and snapshot fields in the exact shape the
/// telemetry emitter and the Rust analysis tool share.
final class BodyCountersTests: XCTestCase {
    func testDisabledRegistryStaysEmpty() {
        let registry = BodyCounterRegistry()
        registry.tick("readerScreen")
        registry.tick("block.3")
        XCTAssertTrue(registry.snapshot().isEmpty)
        XCTAssertFalse(registry.scrollEmitDue(now: 100))
    }

    func testEnabledRegistryAccumulatesPerKey() {
        let registry = BodyCounterRegistry()
        registry.enabled = true
        registry.tick("readerScreen")
        registry.tick("readerScreen")
        registry.tick("block.3")
        XCTAssertEqual(registry.snapshot(), ["readerScreen": 2, "block.3": 1])
    }

    func testBlockIDTickBuildsKeyOnlyWhenEnabled() {
        let registry = BodyCounterRegistry()
        registry.tick(blockID: 3)
        XCTAssertTrue(registry.snapshot().isEmpty)
        registry.enabled = true
        registry.tick(blockID: 3)
        registry.tick(blockID: 10)
        XCTAssertEqual(registry.snapshot(), ["block.3": 1, "block.10": 1])
    }

    func testSnapshotFieldsCarrySegmentWordAndSortedCounts() {
        let registry = BodyCounterRegistry()
        registry.enabled = true
        registry.tick("rail")
        registry.tick("block.10")
        registry.tick("block.3")
        let fields = registry.snapshotFields(segment: "scrubPreview", word: 42)
        XCTAssertEqual(fields["segment"], "scrubPreview")
        XCTAssertEqual(fields["word"], "42")
        XCTAssertEqual(fields["seq"], "1")
        XCTAssertEqual(fields["counts"], "block.10=1,block.3=1,rail=1")
        let next = registry.snapshotFields(segment: "voiceTick", word: nil)
        XCTAssertEqual(next["seq"], "2")
        XCTAssertNil(next["word"])
    }

    func testScrollEmitIsThrottled() {
        let registry = BodyCounterRegistry()
        registry.enabled = true
        XCTAssertTrue(registry.scrollEmitDue(now: 10))
        XCTAssertFalse(registry.scrollEmitDue(now: 10.05))
        // 10.25, not 10.1: 10.1 - 10 is 0.09999... in binary floating point.
        XCTAssertTrue(registry.scrollEmitDue(now: 10.25))
    }

    func testResetClearsCountsAndSequence() {
        let registry = BodyCounterRegistry()
        registry.enabled = true
        registry.tick("rail")
        _ = registry.snapshotFields(segment: "scrubPreview", word: 1)
        registry.reset()
        XCTAssertTrue(registry.snapshot().isEmpty)
        XCTAssertEqual(registry.snapshotFields(segment: "scroll", word: nil)["seq"], "1")
    }
}
