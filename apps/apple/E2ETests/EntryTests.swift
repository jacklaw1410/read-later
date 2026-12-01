import ReadLaterUI
import XCTest

/// Feature: Entry
/// Ticket: [e2e] Open the sample article from the entry screen
///
/// Scenario: First run opens the sample article
///   Given the app starts with no saved state
///   And the entry screen is showing
///   And the link field holds the sample link
///   When I tap "Open in Read Later"
///   Then the sample article is showing
final class EntryTests: XCTestCase {
    func test_firstRunOpensTheSampleArticle() {
        let app = AppLauncher.launch()

        let open = app.buttons[AccessibilityID.entryOpen]
        XCTAssertTrue(open.waitForExistence(timeout: Waits.screen), "entry screen did not appear")
        XCTAssertTrue(
            app.textViews[AccessibilityID.entryLinkField].exists,
            "the link field is missing"
        )
        JourneySteps.tap(app, open)

        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(title.waitForExistence(timeout: Waits.screen), "the article did not open")
        XCTAssertEqual(JourneySteps.displayed(title), "The Quiet Power of Slow Reading")
        Artefacts.capture(app, name: "ios-article", in: self)
    }

    /// Scenario: Leaving at once still keeps the article
    ///   Given the entry screen is showing
    ///   When I open the sample article
    ///   And I go back before playing a word
    ///   Then the library lists it
    ///
    /// The save runs on the writer queue, so the open returns before the row
    /// lands. The row must still be there when the reader is left at once.
    func test_immediateBackStillListsTheArticle() {
        let app = AppLauncher.launch()

        JourneySteps.openSample(app)
        JourneySteps.tap(app, app.buttons[AccessibilityID.readerBack])
        XCTAssertTrue(
            app.buttons[AccessibilityID.entryOpen].waitForExistence(timeout: Waits.screen),
            "exit did not return to entry"
        )

        JourneySteps.tap(app, app.buttons[AccessibilityID.entryLibrary])
        let row = JourneySteps.texts(app, id: ArticleLibrary.title)
        XCTAssertTrue(
            row.waitForExistence(timeout: Waits.state),
            "an immediate back lost the library row"
        )
    }
}
