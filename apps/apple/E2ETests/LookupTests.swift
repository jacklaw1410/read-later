import ReadLaterUI
import XCTest

/// Feature: Lookup
/// Ticket: [e2e] Tap a word and read its lookup card
///
/// Scenario: Tap a word in the rendered text
///   Given the sample article is showing
///   When I tap a word inside a rendered paragraph
///   Then the lookup card names a word from that paragraph
///   And a hit card also shows a gloss with a Chinese character
final class LookupTests: XCTestCase {
    func test_tapWordShowsLookupCard() throws {
        let app = AppLauncher.launch()
        JourneySteps.openSample(app)

        XCTAssertTrue(
            app.scrollViews[AccessibilityID.readerWash].waitForExistence(timeout: Waits.screen),
            "the reader body did not appear"
        )

        // SwiftUI exposes `.accessibilityElement(children: .contain)` as a
        // group on macOS and as an other element on iOS.
        #if os(macOS)
        let hitCard = app.groups[AccessibilityID.lookupCard]
        let missCard = app.groups[AccessibilityID.missCard]
        #else
        let hitCard = app.otherElements[AccessibilityID.lookupCard]
        let missCard = app.otherElements[AccessibilityID.missCard]
        #endif

        /// The words the paragraph actually renders. The card must name one of
        /// them, so the test proves the tap resolved the text it landed on.
        func words(in text: String) -> Set<String> {
            Set(
                text.lowercased()
                    .split { !$0.isLetter && $0 != "-" && $0 != "'" && $0 != "’" }
                    .map(String.init)
            )
        }

        func tap(_ point: CGVector, in element: XCUIElement) {
            JourneySteps.front(app)
            let coordinate = element.coordinate(withNormalizedOffset: point)
            #if os(macOS)
            coordinate.click()
            #else
            coordinate.tap()
            #endif
        }

        // Paragraph centres, not a fixed grid aimed at one word. Any word the
        // reader resolves opens one of the two cards; the assertions branch on
        // which card appeared.
        let points = [
            CGVector(dx: 0.5, dy: 0.5),
            CGVector(dx: 0.4, dy: 0.5),
            CGVector(dx: 0.6, dy: 0.5),
            CGVector(dx: 0.5, dy: 0.3),
            CGVector(dx: 0.5, dy: 0.7),
        ]

        var opened = false
        for paragraph in app.textViews.allElementsBoundByIndex where paragraph.isHittable {
            let rendered = words(in: JourneySteps.displayed(paragraph))
            guard rendered.count >= 8 else { continue }

            for point in points {
                tap(point, in: paragraph)

                if hitCard.waitForExistence(timeout: 1) {
                    let word = JourneySteps.texts(app, id: AccessibilityID.lookupWord)
                    XCTAssertTrue(
                        word.waitForExistence(timeout: Waits.state),
                        "the hit card does not name the word"
                    )
                    let shown = JourneySteps.displayed(word)
                    XCTAssertTrue(
                        rendered.contains(shown.lowercased()),
                        "the hit card names \(shown), which the tapped paragraph does not render"
                    )

                    let gloss = JourneySteps.texts(app, id: AccessibilityID.lookupGloss)
                    XCTAssertTrue(
                        gloss.waitForExistence(timeout: Waits.state),
                        "the hit card carries no gloss"
                    )
                    XCTAssertNotNil(
                        JourneySteps.displayed(gloss).range(of: "\\p{Han}", options: .regularExpression),
                        "the gloss has no Chinese character: \(JourneySteps.displayed(gloss))"
                    )
                    Artefacts.capture(app, name: "lookup-hit", in: self)

                    let pronounce = app.buttons[AccessibilityID.lookupPronounce]
                    XCTAssertTrue(pronounce.exists, "the hit card has no pronounce control")
                    JourneySteps.tap(app, pronounce)
                    XCTAssertTrue(hitCard.exists, "pronounce closed the card; it must leave the card open")

                    opened = true
                    break
                }

                if missCard.exists {
                    let word = JourneySteps.texts(app, id: AccessibilityID.missWord)
                    XCTAssertTrue(
                        word.waitForExistence(timeout: Waits.state),
                        "the miss card does not name the word"
                    )
                    let shown = JourneySteps.displayed(word)
                    XCTAssertFalse(shown.isEmpty, "the miss card names no word")
                    XCTAssertTrue(
                        rendered.contains(shown.lowercased()),
                        "the miss card names \(shown), which the tapped paragraph does not render"
                    )
                    Artefacts.capture(app, name: "lookup-miss", in: self)

                    opened = true
                    break
                }
            }

            if opened { break }
        }

        XCTAssertTrue(opened, "no tapped word opened a lookup card")
    }
}
