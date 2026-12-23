import ReadLaterUI
import XCTest

final class ReadingExtendedTests: XCTestCase {
    func test_sentenceStepMovesTheWash() throws {
#if os(macOS)
        throw XCTSkip("reading progress/wash updates are unreliable under XCUI on macOS; tracked separately")
#endif
        let app = AppLauncher.launch()
        let play = app.buttons[AccessibilityID.readerPlayPause]
        let progress = app.descendants(matching: .any)[AccessibilityID.readerProgress]
        var start = ""
        try XCTContext.runActivity(named: "Feature: Reading extended") { _ in
            try XCTContext.runActivity(named: "Scenario: Sentence step moves the wash") { _ in
                XCTContext.runActivity(named: "Given the sample article is open") { _ in
                    JourneySteps.openSample(app)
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
                XCTContext.runActivity(named: "When I step forward one sentence") { _ in
                    let next = app.buttons[AccessibilityID.readerStepForward]
                    XCTAssertTrue(next.waitForExistence(timeout: Waits.screen), "the next-sentence step is missing")
                    JourneySteps.tap(app, next)
                }
                XCTContext.runActivity(named: "Then the reading progress changes") { _ in
                    waitForPredicate(
                        NSPredicate(format: "value != %@", start),
                        on: progress,
                        timeout: Waits.state,
                        "the sentence step did not move the wash"
                    )
                }
                XCTContext.runActivity(named: "And the play button still offers play") { _ in
                    XCTAssertEqual(play.label, "Play", "the player did not stay paused after the step")
                    Artefacts.capture(app, name: "ios-step", in: self)
                }
            }
        }
    }

    func test_speedSurvivesRelaunch() throws {
#if os(macOS)
        throw XCTSkip("reading progress/wash updates are unreliable under XCUI on macOS; tracked separately")
#endif
        XCTContext.runActivity(named: "Feature: Reading extended") { _ in
            XCTContext.runActivity(named: "Scenario: Speed survives a relaunch") { _ in
                let app = AppLauncher.launch(extraArguments: ["--debug.voice-pace=60000"])
                let play = app.buttons[AccessibilityID.readerPlayPause]
                XCTContext.runActivity(named: "Given the sample article is open") { _ in
                    JourneySteps.openSample(app)
                }
                XCTContext.runActivity(named: "When I set the speed to 1.2x") { _ in
                    setSpeed(app, to: "1.2×", label: "Speed 1.2 times")

                    XCTAssertTrue(play.waitForExistence(timeout: Waits.screen), "the play button is missing")
                    JourneySteps.tap(app, play)
                    waitForLabel("Pause", on: play, timeout: Waits.state, "playback did not start")
                    JourneySteps.tap(app, play)
                    waitForLabel("Play", on: play, timeout: Waits.state, "pause did not land")
                }
                XCTContext.runActivity(named: "And the app relaunches") { _ in
                    app.launchArguments += ["--debug.reset=none"]
                    AppLauncher.relaunch(app)
                }
                XCTContext.runActivity(named: "And I open the sample article again") { _ in
                    JourneySteps.openLibraryRow(app, title: "The Quiet Power of Slow Reading")
                    XCTAssertTrue(
                        JourneySteps.texts(app, id: AccessibilityID.readerTitle).waitForExistence(timeout: Waits.screen),
                        "the library row did not reopen the article"
                    )
                }
                XCTContext.runActivity(named: "Then the speed still reads 1.2x") { _ in
                    let speed = app.buttons[AccessibilityID.readerSpeed]
                    XCTAssertTrue(speed.waitForExistence(timeout: Waits.screen), "the speed control is missing")
                    XCTAssertEqual(JourneySteps.displayed(speed), "Speed 1.2 times", "the speed did not survive the relaunch")
                    Artefacts.capture(app, name: "ios-speed", in: self)
                }
            }
        }
    }

    func test_finishStateShowsReplay() throws {
#if os(macOS)
        throw XCTSkip("reading progress/wash updates are unreliable under XCUI on macOS; tracked separately")
#endif
        let app = AppLauncher.launch(extraArguments: ["--debug.voice-pace=20"])
        let play = app.buttons[AccessibilityID.readerPlayPause]
        let progress = app.descendants(matching: .any)[AccessibilityID.readerProgress]
        var start = ""
        try XCTContext.runActivity(named: "Feature: Reading extended") { _ in
            try XCTContext.runActivity(named: "Scenario: Finish offers a replay") { _ in
                try XCTContext.runActivity(named: "Given the sample article is open at the fast scripted voice") { _ in
                    JourneySteps.openSample(app)

                    XCTAssertTrue(play.waitForExistence(timeout: Waits.screen), "the play button is missing")

                    XCTAssertTrue(
                        progress.waitForExistence(timeout: Waits.screen),
                        "the reading progress element is missing"
                    )
                    start = try XCTUnwrap(progress.value as? String, "the progress element has no value")
                }
                try XCTContext.runActivity(named: "When I scrub near the end and play") { _ in
                    JourneySteps.front(app)
                    var current = start
                    for stop in [0.2, 0.4, 0.55, 0.72, 0.96, 0.5, 0.98] {
                        current = try scrub(
                            progress,
                            to: CGVector(dx: 0.5, dy: stop),
                            from: current
                        )
                        Thread.sleep(forTimeInterval: 0.5)
                    }

                    JourneySteps.tap(app, play)
                }
                XCTContext.runActivity(named: "Then the play button offers replay") { _ in
                    waitForLabel("Replay", on: play, timeout: Waits.state, "the finish state did not offer a replay")
                    waitForSettledScroll()
                    Artefacts.capture(app, name: "ios-replay", in: self)
                }
            }
        }
    }

    func test_scrubPausesAndResumesOnRelease() throws {
#if os(macOS)
        throw XCTSkip("reading progress/wash updates are unreliable under XCUI on macOS; tracked separately")
#endif
        let app = AppLauncher.launch()
        let play = app.buttons[AccessibilityID.readerPlayPause]
        let progress = app.descendants(matching: .any)[AccessibilityID.readerProgress]
        var start = ""
        try XCTContext.runActivity(named: "Feature: Reading extended") { _ in
            try XCTContext.runActivity(named: "Scenario: Scrub pauses and resumes on release") { _ in
                try XCTContext.runActivity(named: "Given the sample article is playing") { _ in
                    JourneySteps.openSample(app)

                    XCTAssertTrue(play.waitForExistence(timeout: Waits.screen), "the play button is missing")
                    JourneySteps.tap(app, play)
                    waitForLabel("Pause", on: play, timeout: Waits.state, "the play button did not start the voice")

                    XCTAssertTrue(
                        progress.waitForExistence(timeout: Waits.screen),
                        "the reading progress element is missing"
                    )
                    start = try XCTUnwrap(progress.value as? String, "the progress element has no value")
                }
                XCTContext.runActivity(named: "When I drag the rail and release") { _ in
                    JourneySteps.front(app)
                    progress
                        .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
                        .press(forDuration: 0.1, thenDragTo: progress.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
                    waitForPredicate(
                        NSPredicate(format: "value != %@", start),
                        on: progress,
                        timeout: Waits.state,
                        "the scrub did not move the wash"
                    )
                }
                XCTContext.runActivity(named: "Then the voice plays again from the released word") { _ in
                    waitForLabel("Pause", on: play, timeout: Waits.state, "the voice did not play again after release")
                }
            }
        }
    }

    func test_railControlsPresent() throws {
        XCTContext.runActivity(named: "Feature: Reading extended") { _ in
            XCTContext.runActivity(named: "Scenario: Rail controls are present") { _ in
                let app = AppLauncher.launch()
                XCTContext.runActivity(named: "Given the sample article is open") { _ in
                    JourneySteps.openSample(app)
                }
                XCTContext.runActivity(named: "Then the rail, follow dot and clock are visible") { _ in
                    for id in [
                        AccessibilityID.readerRail,
                        AccessibilityID.railSpeed,
                        AccessibilityID.railSpeedMinus,
                        AccessibilityID.railSpeedPlus,
                        AccessibilityID.railScrub,
                        AccessibilityID.railPlayPause,
                        AccessibilityID.railPrevSentence,
                        AccessibilityID.railNextSentence,
                        AccessibilityID.followDot,
                        AccessibilityID.clock,
                    ] {
                        XCTAssertTrue(
                            app.descendants(matching: .any)[id].waitForExistence(timeout: Waits.screen),
                            "missing rail control \(id)"
                        )
                    }
                    Artefacts.capture(app, name: "ios-rail", in: self)
                }
            }
        }
    }

    func test_clockCyclesMode() throws {
        XCTContext.runActivity(named: "Feature: Reading extended") { _ in
            XCTContext.runActivity(named: "Scenario: Clock cycles its format") { _ in
                let app = AppLauncher.launch()
                let clock = app.buttons[AccessibilityID.clock]
                var start = ""
                XCTContext.runActivity(named: "Given the sample article is open") { _ in
                    JourneySteps.openSample(app)

                    XCTAssertTrue(clock.waitForExistence(timeout: Waits.screen), "the clock is missing")
                    start = JourneySteps.displayedValue(clock)
                    XCTAssertTrue(start.contains("left"), "the clock did not start in time+count mode: \(start)")
                }
                XCTContext.runActivity(named: "When I tap the clock") { _ in
                    JourneySteps.tap(app, clock)
                    waitForPredicate(
                        NSPredicate(format: "value CONTAINS %@", "/"),
                        on: clock,
                        timeout: Waits.state,
                        "the clock did not switch to count mode"
                    )
                    XCTAssertFalse(JourneySteps.displayedValue(clock).contains("left"), "count mode still shows time")
                }
                XCTContext.runActivity(named: "Then the clock shows count, then percent, then time again") { _ in
                    JourneySteps.tap(app, clock)
                    waitForPredicate(
                        NSPredicate(format: "value CONTAINS %@", "%"),
                        on: clock,
                        timeout: Waits.state,
                        "the clock did not switch to percent mode"
                    )

                    JourneySteps.tap(app, clock)
                    waitForPredicate(
                        NSPredicate(format: "value == %@", start),
                        on: clock,
                        timeout: Waits.state,
                        "the clock did not cycle back to time+count"
                    )
                }
            }
        }
    }

    func test_followDotHoldsAndResumes() throws {
        XCTContext.runActivity(named: "Feature: Reading extended") { _ in
            XCTContext.runActivity(named: "Scenario: Follow dot holds and resumes") { _ in
                let app = AppLauncher.launch()
                let dot = app.buttons[AccessibilityID.followDot]
                XCTContext.runActivity(named: "Given the sample article is open") { _ in
                    JourneySteps.openSample(app)

                    XCTAssertTrue(dot.waitForExistence(timeout: Waits.screen), "the follow dot is missing")
                    XCTAssertEqual(dot.label, "Following wash, tap to hold", "the dot did not start following")
                }
                XCTContext.runActivity(named: "When I tap the follow dot") { _ in
                    JourneySteps.tap(app, dot)
                }
                XCTContext.runActivity(named: "Then the dot reports held") { _ in
                    waitForLabel("Held, tap to resume follow", on: dot, timeout: Waits.state, "the dot did not hold")
                }
                XCTContext.runActivity(named: "And tapping again reports following") { _ in
                    JourneySteps.tap(app, dot)
                    waitForLabel("Following wash, tap to hold", on: dot, timeout: Waits.state, "the dot did not resume")
                }
            }
        }
    }

    private func setSpeed(_ app: XCUIApplication, to option: String, label: String) {
        let speed = app.buttons[AccessibilityID.railSpeed]
        XCTAssertTrue(speed.waitForExistence(timeout: Waits.screen), "the speed control is missing")
        JourneySteps.tap(app, speed)
        JourneySteps.tap(app, speed)
        waitForLabel(label, on: speed, timeout: Waits.state, "the speed did not change")
    }

    private func scrub(
        _ progress: XCUIElement,
        to offset: CGVector,
        from previous: String
    ) throws -> String {
        let point = progress.coordinate(withNormalizedOffset: offset)
        #if os(macOS)
        point.click()
        #else
        point.tap()
        #endif
        waitForPredicate(
            NSPredicate(format: "value != %@", previous),
            on: progress,
            timeout: Waits.state,
            "the scrub did not move the wash"
        )
        return try XCTUnwrap(progress.value as? String, "the progress element has no value")
    }

    private func waitForSettledScroll() {
        Thread.sleep(forTimeInterval: 2)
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
