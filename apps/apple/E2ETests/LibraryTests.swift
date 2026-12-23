import ReadLaterUI
import XCTest

final class LibraryTests: XCTestCase {
    func test_saveRefreshRemove() {
        XCTContext.runActivity(named: "Feature: Library") { _ in
            XCTContext.runActivity(named: "Scenario: Save keeps, refresh keeps, remove drops") { _ in
                let app = AppLauncher.launch()
                let title = ArticleLibrary.title
                XCTContext.runActivity(named: "Given the sample article is open") { _ in
                    JourneySteps.openSample(app)
                }
                XCTContext.runActivity(named: "When I exit to the entry screen") { _ in
                    JourneySteps.tap(app, app.buttons[AccessibilityID.readerBack])
                    XCTAssertTrue(
                        app.buttons[AccessibilityID.entryOpen].waitForExistence(timeout: Waits.screen),
                        "exit did not return to entry"
                    )
                }
                XCTContext.runActivity(named: "And I open the library") { _ in
                    JourneySteps.tap(app, app.buttons[AccessibilityID.entryLibrary])
                    let actions = app.descendants(matching: .any)[AccessibilityID.libraryActions]
                    XCTAssertTrue(actions.waitForExistence(timeout: Waits.screen), "the library did not open")
                }
                let row = JourneySteps.texts(app, id: title)
                XCTContext.runActivity(named: "And I save the article") { _ in
                    let actions1 = app.descendants(matching: .any)[AccessibilityID.libraryActions]
                    JourneySteps.tap(app, actions1)
                    let save = app.descendants(matching: .any)[AccessibilityID.librarySave]
                    XCTAssertTrue(save.waitForExistence(timeout: Waits.state), "the save item did not appear")
                    JourneySteps.tap(app, save)
                }
                XCTContext.runActivity(named: "Then the row is showing") { _ in
                    XCTAssertTrue(row.waitForExistence(timeout: Waits.state), "the saved row is missing")
                }
                XCTContext.runActivity(named: "When I refresh the article") { _ in
                    let actions2 = app.descendants(matching: .any)[AccessibilityID.libraryActions]
                    JourneySteps.tap(app, actions2)
                    let refresh = app.descendants(matching: .any)[AccessibilityID.libraryRefresh]
                    XCTAssertTrue(refresh.waitForExistence(timeout: Waits.state), "the refresh item did not appear")
                    JourneySteps.tap(app, refresh)
                }
                XCTContext.runActivity(named: "Then the row is still showing") { _ in
                    XCTAssertTrue(row.waitForExistence(timeout: Waits.state), "the refreshed row is missing")
                }
                XCTContext.runActivity(named: "When I remove the article and confirm") { _ in
                    let actions3 = app.descendants(matching: .any)[AccessibilityID.libraryActions]
                    JourneySteps.tap(app, actions3)
                    let remove = app.descendants(matching: .any)[AccessibilityID.libraryRemove]
                    XCTAssertTrue(remove.waitForExistence(timeout: Waits.state), "the remove item did not appear")
                    JourneySteps.tap(app, remove)
                    let alert = app.alerts.firstMatch
                    let sheet = app.sheets.firstMatch
                    let container = alert.exists ? alert : sheet
                    XCTAssertTrue(container.waitForExistence(timeout: Waits.state), "the remove confirmation did not appear")
                    let confirm = container.buttons[LibraryCopy.remove].exists
                        ? container.buttons[LibraryCopy.remove]
                        : app.buttons[LibraryCopy.remove]
                    JourneySteps.tap(app, confirm)
                }
                XCTContext.runActivity(named: "Then the row is gone") { _ in
                    XCTAssertTrue(
                        row.waitForNonExistence(timeout: Waits.state),
                        "the removed row is still showing"
                    )
                }
                Artefacts.capture(app, name: "ios-library", in: self)
            }
        }
    }
}
