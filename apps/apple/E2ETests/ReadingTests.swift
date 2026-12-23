import ReadLaterUI
import XCTest

final class ReadingTests: XCTestCase {
    func test_playAdvancesAndPauseHoldsThePlace() throws {
#if os(macOS)
        throw XCTSkip("reading progress value does not update under XCUI on macOS; tracked separately")
#endif
        let app = AppLauncher.launch(extraArguments: ["--debug.voice-pace=10000"])
        let play = app.buttons[AccessibilityID.readerPlayPause]
        let progress = app.descendants(matching: .any)[AccessibilityID.readerProgress]
        var start = ""

        try XCTContext.runActivity(named: "Feature: Reading") { _ in
            try XCTContext.runActivity(named: "Scenario: Pause holds the place") { _ in
                XCTContext.runActivity(named: "Given the sample article is open") { _ in
                    let open = app.buttons[AccessibilityID.entryOpen]
                    XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "entry screen did not appear")
                    JourneySteps.tap(app, open)

                    XCTAssertTrue(
                        JourneySteps.texts(app, id: AccessibilityID.readerTitle).waitForExistence(timeout: Waits.screen),
                        "the article did not open"
                    )
                }
                try XCTContext.runActivity(named: "And the reader is paused at the first word") { _ in
                    XCTAssertTrue(play.waitForExistence(timeout: Waits.screen), "the play button is missing")
                    XCTAssertEqual(play.label, "Play", "the reader did not start paused")

                    XCTAssertTrue(
                        progress.waitForExistence(timeout: Waits.screen),
                        "the reading progress element is missing"
                    )
                    start = try XCTUnwrap(progress.value as? String, "the progress element has no value")
                }
                XCTContext.runActivity(named: "When I tap play") { _ in
                    JourneySteps.tap(app, play)
                }
                XCTContext.runActivity(named: "Then the play button offers pause") { _ in
                    waitForLabel("Pause", on: play, timeout: Waits.state, "playback did not start")
                }
                XCTContext.runActivity(named: "And the reading progress advances") { _ in
                    waitForPredicate(
                        NSPredicate(format: "value != %@", start),
                        on: progress,
                        timeout: Waits.state + 5,
                        "the reading progress did not advance"
                    )
                }
                XCTContext.runActivity(named: "When I tap pause") { _ in
                    JourneySteps.tap(app, play)
                }
                XCTContext.runActivity(named: "Then the play button offers play") { _ in
                    waitForLabel("Play", on: play, timeout: Waits.state, "pause did not land")
                }
                try XCTContext.runActivity(named: "And the reading progress stays where it stopped for two seconds") { _ in
                    let held = try XCTUnwrap(progress.value as? String, "the progress element has no value")
                    let moved = XCTNSPredicateExpectation(
                        predicate: NSPredicate(format: "value != %@", held),
                        object: progress
                    )
                    moved.isInverted = true
                    let result = XCTWaiter().wait(for: [moved], timeout: 2)
                    XCTAssertTrue(result == .completed, "the progress moved while paused (was \(held))")
                    Artefacts.capture(app, name: "ios-paused", in: self)
                }
            }
        }
    }

    private func waitForLabel(
        _ expected: String,
        on element: XCUIElement,
        timeout: TimeInterval,
        _ message: String
    ) {
        waitForPredicate(
            NSPredicate(format: "label == %@", expected),
            on: element,
            timeout: timeout,
            message
        )
    }

    private func waitForPredicate(
        _ predicate: NSPredicate,
        on element: XCUIElement,
        timeout: TimeInterval,
        _ message: String
    ) {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        let result = XCTWaiter().wait(for: [expectation], timeout: timeout)
        XCTAssertTrue(result == .completed, message)
    }
}
