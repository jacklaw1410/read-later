import ReadLaterUI
import XCTest

final class LifecycleTests: XCTestCase {
    func test_backgroundPausesAndReturns() throws {
#if os(iOS)
        let app = AppLauncher.launch(extraArguments: ["--debug.voice-pace=60000"])

        let open = app.buttons[AccessibilityID.entryOpen]
        XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "entry screen did not appear")
        JourneySteps.tap(app, open)

        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(title.waitForExistence(timeout: Waits.screen), "the article did not open")

        let play = app.buttons[AccessibilityID.readerPlayPause]
        XCTAssertTrue(play.waitForExistence(timeout: Waits.screen), "the play button is missing")
        JourneySteps.tap(app, play)
        waitForLabel("Pause", on: play, timeout: Waits.state, "playback did not start")

        XCUIDevice.shared.press(.home)

        app.activate()
        XCTAssertTrue(title.waitForExistence(timeout: Waits.screen), "the article did not survive background")
        waitForLabel("Play", on: play, timeout: Waits.state, "background did not pause playback")
        Artefacts.capture(app, name: "ios-background-paused", in: self)
#else
        throw XCTSkip("background pause is iOS-only; no Home button on macOS")
#endif
    }

    func test_realVoiceStateOnly() {
        let app = AppLauncher.launch(extraArguments: ["--debug.voice-pace=60000"])
        JourneySteps.openSample(app)

        let play = app.buttons[AccessibilityID.readerPlayPause]
        XCTAssertTrue(play.waitForExistence(timeout: Waits.screen), "the play button is missing")
        XCTAssertEqual(play.label, "Play", "the reader did not start paused")

        JourneySteps.tap(app, play)
        waitForLabel("Pause", on: play, timeout: Waits.state, "playback did not start")

        JourneySteps.tap(app, play)
        waitForLabel("Play", on: play, timeout: Waits.state, "pause did not land")
        Artefacts.capture(app, name: "ios-voice-state", in: self)
    }

    private func waitForLabel(
        _ expected: String,
        on element: XCUIElement,
        timeout: TimeInterval,
        _ message: String
    ) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", expected),
            object: element
        )
        let result = XCTWaiter().wait(for: [expectation], timeout: timeout)
        XCTAssertTrue(result == .completed, message)
    }
}
