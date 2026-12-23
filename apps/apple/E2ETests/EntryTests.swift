import ReadLaterUI
import XCTest

final class EntryTests: XCTestCase {
    func test_firstRunOpensTheSampleArticle() {
        XCTContext.runActivity(named: "Feature: Entry") { _ in
            XCTContext.runActivity(named: "Scenario: First run opens the sample article") { _ in
                let app = AppLauncher.launch()
                XCTContext.runActivity(named: "Given the app starts with no saved state") { _ in }
                let open = app.buttons[AccessibilityID.entryOpen]
                XCTContext.runActivity(named: "And the entry screen is showing") { _ in
                    XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "entry screen did not appear")
                }
                XCTContext.runActivity(named: "And the link field holds the sample link") { _ in
                    XCTAssertTrue(
                        app.textViews[AccessibilityID.entryLinkField].exists,
                        "the link field is missing"
                    )
                }
                XCTContext.runActivity(named: "When I tap \"Open in Read Later\"") { _ in
                    JourneySteps.tap(app, open)
                }
                XCTContext.runActivity(named: "Then the sample article is showing") { _ in
                    let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
                    XCTAssertTrue(title.waitForExistence(timeout: Waits.screen), "the article did not open")
                    XCTAssertEqual(JourneySteps.displayed(title), "The Quiet Power of Slow Reading")
                    Artefacts.capture(app, name: "ios-article", in: self)
                }
            }
        }
    }

    func test_immediateBackStillListsTheArticle() {
        XCTContext.runActivity(named: "Feature: Entry") { _ in
            XCTContext.runActivity(named: "Scenario: Leaving at once still keeps the article") { _ in
                let app = AppLauncher.launch()
                XCTContext.runActivity(named: "Given the entry screen is showing") { _ in }
                XCTContext.runActivity(named: "When I open the sample article") { _ in
                    JourneySteps.openSample(app)
                }
                XCTContext.runActivity(named: "And I go back before playing a word") { _ in
                    JourneySteps.tap(app, app.buttons[AccessibilityID.readerBack])
                    XCTAssertTrue(
                        app.buttons[AccessibilityID.entryOpen].waitForExistence(timeout: Waits.screen),
                        "exit did not return to entry"
                    )
                }
                XCTContext.runActivity(named: "Then the library lists it") { _ in
                    JourneySteps.tap(app, app.buttons[AccessibilityID.entryLibrary])
                    let row = JourneySteps.texts(app, id: ArticleLibrary.title)
                    XCTAssertTrue(
                        row.waitForExistence(timeout: Waits.state),
                        "an immediate back lost the library row"
                    )
                }
            }
        }
    }

    func test_refusedOpenShowsErrorWithoutLoadline() {
        XCTContext.runActivity(named: "Feature: Entry") { _ in
            XCTContext.runActivity(named: "Scenario: A refused Open shows no loadline (#193 E2)") { _ in
                let app = AppLauncher.launch()
                let field = app.textViews[AccessibilityID.entryLinkField]
                XCTContext.runActivity(named: "Given the entry field is empty") { _ in
                    XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
                    JourneySteps.clearField(field, in: app)
                }
                XCTContext.runActivity(named: "When the reader taps Open") { _ in
                    let open = app.buttons[AccessibilityID.entryOpen]
                    JourneySteps.tap(app, open)
                }
                let error = app.descendants(matching: .any)[AccessibilityID.entryError]
                XCTContext.runActivity(named: "Then the error box shows") { _ in
                    XCTAssertTrue(
                        error.waitForExistence(timeout: Waits.state),
                        "a refused Open showed no error"
                    )
                }
                XCTContext.runActivity(named: "And no Fetch / Clean / Ready step is rendered") { _ in
                    XCTAssertFalse(
                        app.descendants(matching: .any)[AccessibilityID.entryLoadline].exists,
                        "the loadline stayed rendered above the error"
                    )
                }
            }
        }
    }

    func test_keyboardLeavesChromePinned() {
        XCTContext.runActivity(named: "Feature: Entry") { _ in
            XCTContext.runActivity(named: "Scenario: The keyboard leaves the chrome pinned (#193 E1)") { _ in
                let app = AppLauncher.launch()
                let field = app.textViews[AccessibilityID.entryLinkField]
                let library = app.buttons[AccessibilityID.entryLibrary]
                let settings = app.buttons[AccessibilityID.entrySettings]
                XCTContext.runActivity(named: "Given the entry screen is showing with the keyboard down") { _ in
                    XCTAssertTrue(field.waitForExistence(timeout: Waits.state), "the entry field did not appear")
                    XCTAssertTrue(library.waitForExistence(timeout: Waits.state), "the Library chrome did not appear")
                    XCTAssertTrue(settings.waitForExistence(timeout: Waits.state), "the Settings chrome did not appear")
                }
                let libraryY = library.frame.minY
                let settingsY = settings.frame.minY
                XCTContext.runActivity(named: "When the reader focuses the link field") { _ in
#if os(iOS)
                    JourneySteps.focus(app, field)
#else
                    field.click()
#endif

                    let deadline = Date().addingTimeInterval(Waits.state)
                    var settledY = library.frame.minY
                    while Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.3)
                        let y = library.frame.minY
                        if abs(y - settledY) < 0.5 {
                            settledY = y
                            break
                        }
                        settledY = y
                    }
                }
                XCTContext.runActivity(named: "Then Library / Settings stay below the status bar, unmoved") { _ in
                    XCTAssertEqual(library.frame.minY, libraryY, accuracy: 1, "Library chrome moved when the field took focus")
                    XCTAssertEqual(settings.frame.minY, settingsY, accuracy: 1, "Settings chrome moved when the field took focus")
#if os(iOS)
                    let statusBar = app.statusBars.firstMatch
                    if statusBar.exists {
                        XCTAssertGreaterThanOrEqual(
                            library.frame.minY, statusBar.frame.maxY - 1,
                            "Library chrome sits under the status bar with the keyboard up"
                        )
                    }
#endif
                }
                XCTContext.runActivity(named: "And the focused field sits above the keyboard") { _ in
#if os(iOS)
                    let keyboard = app.keyboards.firstMatch
                    XCTAssertTrue(keyboard.exists, "the software keyboard did not appear")
                    XCTAssertLessThanOrEqual(
                        field.frame.maxY, keyboard.frame.minY + 1,
                        "the focused field is covered by the keyboard"
                    )

                    let open = app.buttons[AccessibilityID.entryOpen]
                    XCTAssertTrue(open.waitForExistence(timeout: Waits.state), "the Open button did not appear")
                    var attempts = 0
                    while !open.isHittable && attempts < 3 {
                        field.swipeUp()
                        attempts += 1
                    }
                    XCTAssertTrue(open.isHittable, "Open is not reachable with the keyboard up")

                    Artefacts.capture(app, name: "ios-entry-keyboard-focused", in: self)
                    JourneySteps.dismissKeyboardIfPresent(app)
#endif
                }
            }
        }
    }
}
