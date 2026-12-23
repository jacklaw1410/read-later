import ReadLaterUI
import XCTest

final class LifecycleTests: XCTestCase {
    func test_backgroundPausesAndReturns() throws {
#if os(iOS)
        XCTContext.runActivity(named: "Feature: Lifecycle") { _ in
            XCTContext.runActivity(named: "Scenario: Background pauses and return holds the place") { _ in
                let app = AppLauncher.launch(extraArguments: ["--debug.voice-pace=60000"])
                let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
                let play = app.buttons[AccessibilityID.readerPlayPause]
                XCTContext.runActivity(named: "Given the sample article is open and playing") { _ in
                    let open = app.buttons[AccessibilityID.entryOpen]
                    XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "entry screen did not appear")
                    JourneySteps.tap(app, open)

                    XCTAssertTrue(title.waitForExistence(timeout: Waits.screen), "the article did not open")

                    XCTAssertTrue(play.waitForExistence(timeout: Waits.screen), "the play button is missing")
                    JourneySteps.tap(app, play)
                    waitForLabel("Pause", on: play, timeout: Waits.state, "playback did not start")
                }
                XCTContext.runActivity(named: "When the app goes to the background and returns") { _ in
                    XCUIDevice.shared.press(.home)
                    app.activate()
                }
                XCTContext.runActivity(named: "Then the player offers Play (paused)") { _ in
                    waitForLabel("Play", on: play, timeout: Waits.state, "background did not pause playback")
                }
                XCTContext.runActivity(named: "And the article is still showing") { _ in
                    XCTAssertTrue(title.waitForExistence(timeout: Waits.screen), "the article did not survive background")
                    Artefacts.capture(app, name: "ios-background-paused", in: self)
                }
            }
        }
#else
        throw XCTSkip("background pause is iOS-only; no Home button on macOS")
#endif
    }

    func test_realVoiceStateOnly() {
        XCTContext.runActivity(named: "Feature: Lifecycle") { _ in
            XCTContext.runActivity(named: "Scenario: Voice state transitions only") { _ in
                let app = AppLauncher.launch(extraArguments: ["--debug.voice-pace=60000"])
                let play = app.buttons[AccessibilityID.readerPlayPause]
                XCTContext.runActivity(named: "Given the sample article is open") { _ in
                    JourneySteps.openSample(app)
                    XCTAssertTrue(play.waitForExistence(timeout: Waits.screen), "the play button is missing")
                    XCTAssertEqual(play.label, "Play", "the reader did not start paused")
                }
                XCTContext.runActivity(named: "When I tap play then pause") { _ in
                    JourneySteps.tap(app, play)
                    waitForLabel("Pause", on: play, timeout: Waits.state, "playback did not start")

                    JourneySteps.tap(app, play)
                    waitForLabel("Play", on: play, timeout: Waits.state, "pause did not land")
                }
                XCTContext.runActivity(named: "Then the button offers Pause then Play") { _ in }
                XCTContext.runActivity(named: "And no assertion depends on timing or pace") { _ in
                    Artefacts.capture(app, name: "ios-voice-state", in: self)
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
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", expected),
            object: element
        )
        let result = XCTWaiter().wait(for: [expectation], timeout: timeout)
        XCTAssertTrue(result == .completed, message)
    }
}
