import ReadLaterUI
import XCTest

/// Feature: Lookup
/// Ticket: [e2e] Tap a word and read its lookup card
///
/// Scenario: Tap the words in the fixture's linked block
///   Given the reader presentation fixture is showing
///   When I tap a word in its two-word linked block
///   Then a miss card names that word
///   And a hit card names its word and shows a gloss with a Chinese character
final class LookupTests: XCTestCase {
    private let fixtureTitle = "Reader Presentation Fixture"
    private let fixtureArgument = "--debug.article=reader-presentation-fixture"

    func test_tapWordShowsBothCards() throws {
        let app = AppLauncher.launch(extraArguments: [fixtureArgument])
        openFixture(app)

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

        // One wait covers either card, so a card that opens late is never
        // tapped through.
        let eitherCard = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier == %@ OR identifier == %@",
                AccessibilityID.lookupCard, AccessibilityID.missCard
            )
        ).firstMatch

        let block = app.textViews.matching(
            NSPredicate(format: "value CONTAINS[c] %@ OR label CONTAINS[c] %@", "zxqv", "zxqv")
        ).firstMatch
        XCTAssertTrue(
            block.waitForExistence(timeout: Waits.screen),
            "the linked-word block never surfaced"
        )
        scrollIntoView(app, element: block)
        XCTAssertTrue(block.isHittable, "the linked-word block is not hittable")

        let rendered = words(in: JourneySteps.displayed(block))
        XCTAssertTrue(rendered.contains("susurrus"), "the block does not render susurrus")
        XCTAssertTrue(rendered.contains("zxqv"), "the block does not render zxqv")

        func tap(_ point: CGVector, in element: XCUIElement) {
            JourneySteps.front(app)
            let coordinate = element.coordinate(withNormalizedOffset: point)
            #if os(macOS)
            coordinate.click()
            #else
            coordinate.tap()
            #endif
        }

        func waitForCard() -> CardState {
            guard eitherCard.waitForExistence(timeout: Waits.state) else { return .none }
            if hitCard.exists { return .hit }
            if missCard.exists { return .miss }
            XCTFail("a card is open but neither card query matches its identifier")
            return .unexpected
        }

        /// The card's scrim owns the dismiss gesture on both platforms; its
        /// buttons are not exposed as `Button` on macOS.
        func dismissCard() {
            guard eitherCard.exists else { return }
            JourneySteps.front(app)
            let wash = app.scrollViews[AccessibilityID.readerWash]
            let scrim = wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
            #if os(macOS)
            scrim.click()
            #else
            scrim.tap()
            #endif
            XCTAssertTrue(
                eitherCard.waitForNonExistence(timeout: Waits.state),
                "the card stayed open after the scrim tap, so the next tap would land on its scrim"
            )
        }

        // Both lines of the block are words the reader resolves: one hit and
        // one miss. Tap points move, so neither word needs one fixed grid
        // position; the assertions accept whichever card each point opens.
        let points = [
            CGVector(dx: 0.05, dy: 0.75),
            CGVector(dx: 0.05, dy: 0.25),
            CGVector(dx: 0.02, dy: 0.75),
            CGVector(dx: 0.02, dy: 0.25),
            CGVector(dx: 0.08, dy: 0.25),
            CGVector(dx: 0.08, dy: 0.75),
        ]

        var sawHit = false
        var sawMiss = false
        var sawNoCard = false

        for point in points where !(sawHit && sawMiss) {
            if eitherCard.exists { dismissCard() }
            tap(point, in: block)

            switch waitForCard() {
            case .hit:
                sawHit = true

                let word = JourneySteps.texts(app, id: AccessibilityID.lookupWord)
                XCTAssertTrue(
                    word.waitForExistence(timeout: Waits.state),
                    "the hit card does not name the word"
                )
                let shown = JourneySteps.displayed(word)
                XCTAssertTrue(
                    rendered.contains(shown.lowercased()),
                    "the hit card names \(shown), which the tapped block does not render"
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

            case .miss:
                sawMiss = true

                let word = JourneySteps.texts(app, id: AccessibilityID.missWord)
                XCTAssertTrue(
                    word.waitForExistence(timeout: Waits.state),
                    "the miss card does not name the word"
                )
                let shown = JourneySteps.displayed(word)
                XCTAssertFalse(shown.isEmpty, "the miss card names no word")
                XCTAssertTrue(
                    rendered.contains(shown.lowercased()),
                    "the miss card names \(shown), which the tapped block does not render"
                )
                Artefacts.capture(app, name: "lookup-miss", in: self)

            case .none:
                sawNoCard = true

            case .unexpected:
                break
            }

            dismissCard()
        }

        if !sawHit && !sawMiss {
            XCTFail(
                sawNoCard
                    ? "no card appeared for any tap point in the linked-word block"
                    : "the tap points never ran"
            )
        }
        XCTAssertTrue(sawMiss, "a hit was asserted but no miss card appeared")
        XCTAssertTrue(sawHit, "a miss was asserted but no hit card with a gloss appeared")
    }

    private func openFixture(_ app: XCUIApplication) {
        let library = app.buttons[AccessibilityID.entryLibrary]
        XCTAssertTrue(library.waitForExistence(timeout: Waits.screen), "the entry screen did not appear")
        JourneySteps.tap(app, library)

        let row = JourneySteps.texts(app, id: fixtureTitle)
        XCTAssertTrue(row.waitForExistence(timeout: Waits.screen), "the fixture is not in the library")
        JourneySteps.tap(app, row)

        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(title.waitForExistence(timeout: Waits.screen), "the fixture did not open")
        XCTAssertEqual(
            JourneySteps.displayed(title),
            fixtureTitle,
            "the reader presentation fixture is not the open article"
        )
    }

    /// Pages the outer wash until the element is hittable. The linked block
    /// sits below the first fold of the fixture.
    private func scrollIntoView(_ app: XCUIApplication, element: XCUIElement) {
        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")
        for _ in 0..<15 {
            if element.exists, element.isHittable { return }
            wash.swipeUp()
        }
    }

    /// The words a block renders. A card must name one of them, so the test
    /// proves the tap resolved the text it landed on.
    private func words(in text: String) -> Set<String> {
        Set(
            text.lowercased()
                .split { !$0.isLetter && $0 != "-" && $0 != "'" && $0 != "’" }
                .map(String.init)
        )
    }

    private enum CardState {
        case hit
        case miss
        case none
        case unexpected
    }
}
