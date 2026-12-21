@testable import ReadLaterUI
import XCTest

@MainActor
final class ReaderStateModelsTests: XCTestCase {
    func testWashEmphasisUsesPlaybackState() {
        let wash = WashState(wordIndex: 5)
        let playback = PlaybackState(status: .playing)

        XCTAssertEqual(wash.emphasis(for: 5, isPlaying: playback.isPlaying, selectedWordIndex: 5), .coincide)
        XCTAssertTrue(playback.isHeld == false)
    }

    func testWashTickMovesOnlyTheOldAndNewBlockCursors() {
        let wash = WashState()
        wash.register(blockIDs: [1, 2, 3]) { index in
            switch index {
            case 0..<5: return 1
            case 5..<10: return 2
            default: return 3
            }
        }

        wash.move(to: 4)
        XCTAssertEqual(wash.cursor(for: 1).wordIndex, 4)
        XCTAssertNil(wash.cursor(for: 2).wordIndex)
        XCTAssertNil(wash.cursor(for: 3).wordIndex)

        wash.move(to: 6)
        XCTAssertNil(wash.cursor(for: 1).wordIndex)
        XCTAssertEqual(wash.cursor(for: 2).wordIndex, 6)
        XCTAssertNil(wash.cursor(for: 3).wordIndex)
    }

    func testWashTickInsideBlockDoesNotToggleBlockPresence() {
        let wash = WashState()
        wash.register(blockIDs: [1, 2]) { index in
            index < 3 ? 1 : 2
        }
        wash.move(to: 0)
        XCTAssertTrue(wash.cursor(for: 1).containsWash)
        XCTAssertEqual(wash.cursor(for: 1).currentWordIndex, 0)
        XCTAssertFalse(wash.cursor(for: 2).containsWash)

        wash.move(to: 1)
        XCTAssertTrue(wash.cursor(for: 1).containsWash)
        XCTAssertEqual(wash.cursor(for: 1).currentWordIndex, 1)
        XCTAssertEqual(wash.cursor(for: 1).wordIndex, 1)
        XCTAssertFalse(wash.cursor(for: 2).containsWash)

        wash.move(to: 4)
        XCTAssertFalse(wash.cursor(for: 1).containsWash)
        XCTAssertNil(wash.cursor(for: 1).currentWordIndex)
        XCTAssertTrue(wash.cursor(for: 2).containsWash)
        XCTAssertEqual(wash.cursor(for: 2).currentWordIndex, 4)
    }

    func testPlaybackDefaultsToStopped() {
        let playback = PlaybackState()

        XCTAssertFalse(playback.isPlaying)
        XCTAssertFalse(playback.isFinished)
        XCTAssertFalse(playback.isScrubbing)
    }
}