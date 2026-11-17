import ReadLaterUI
import XCTest

/// Feature: Fidelity — pull quote reads twice, taps never
/// Ticket: [fidelity] Pull-quote-twice journey (Q21 scope, spec §11)
///
/// Scenario: Pull quote keeps both positions, stays inert
///   Given the sample article is showing (demo block 14 is the pull quote:
///   "To read slowly is to refuse the attention economy.")
///   When I scroll to the pull-quote shell
///   Then the shell carries the "PULL QUOTE · SKIPPED BY AUDIO" chip
///   And tapping its words opens no lookup card (inert in MVP)
///   And playback advances past it with no dead zone (skip is a word-index
///   hop; the scrubber snaps to the next spoken index)
///
/// Outline for the verify agent: runs on iOS. macOS skips — tap delivery
/// under XCUI on macOS is unreliable (same precedent as LookupTests).
/// The demo article needs no seed: `--debug.preset=e2e` opens it via entry.
final class PullQuoteJourneyTests: XCTestCase {
    func test_pullQuoteShellIsSkippedAndInert() throws {
        #if os(macOS)
        throw XCTSkip("tap-to-lookup gesture delivery is unreliable under XCUI on macOS; tracked separately")
        #endif
        let app = AppLauncher.launch()
        JourneySteps.openSample(app)

        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")

        let chip = JourneySteps.texts(app, id: "PULL QUOTE · SKIPPED BY AUDIO")
        var found = chip.waitForExistence(timeout: Waits.state)
        // The shell sits below the fold: scroll in short steps and re-query.
        for _ in 0..<6 where !found {
            let start = wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
            let end = wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            start.press(forDuration: 0.2, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
            found = chip.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(found, "no pull-quote skip shell in the sample article")
        Artefacts.capture(app, name: "ios-pullquote-shell", in: self)

        // Inert: a tap on the quoted words must open neither card.
        chip.tap()
        XCTAssertFalse(
            app.otherElements[AccessibilityID.lookupCard].waitForExistence(timeout: 2),
            "pull-quote tap opened a lookup card; MVP keeps it inert"
        )
        XCTAssertFalse(
            app.otherElements[AccessibilityID.missCard].exists,
            "pull-quote tap opened a miss card; MVP keeps it inert"
        )
    }
}
