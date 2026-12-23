import ReadLaterUI
import XCTest

final class LookupTests: XCTestCase {
    private let fixtureTitle = "Reader Presentation Fixture"
    private let fixtureArgument = "--debug.article=reader-presentation-fixture"

    func test_tapWordShowsBothCards() throws {
        XCTContext.runActivity(named: "Feature: Lookup") { _ in
            XCTContext.runActivity(named: "Scenario: Tap the words in the fixture's linked block") { _ in
                let app = AppLauncher.launch(extraArguments: [fixtureArgument])
                var sawHit = false
                var sawMiss = false
                var sawNoCard = false
                XCTContext.runActivity(named: "Given the reader presentation fixture is showing") { _ in
                    openFixture(app)

                    XCTAssertTrue(
                        app.scrollViews[AccessibilityID.readerWash].waitForExistence(timeout: Waits.screen),
                        "the reader body did not appear"
                    )
                }
                XCTContext.runActivity(named: "When I tap a word in its two-word linked block") { _ in
                    #if os(macOS)
                    let hitCard = app.groups[AccessibilityID.lookupCard]
                    let missCard = app.groups[AccessibilityID.missCard]
                    #else
                    let hitCard = app.otherElements[AccessibilityID.lookupCard]
                    let missCard = app.otherElements[AccessibilityID.missCard]
                    #endif

                    let eitherCard = app.descendants(matching: .any).matching(
                        NSPredicate(
                            format: "identifier == %@ OR identifier == %@",
                            AccessibilityID.lookupCard, AccessibilityID.missCard
                        )
                    ).firstMatch

                    let block = app.textViews.matching(
                        NSPredicate(format: "value CONTAINS[c] %@ OR label CONTAINS[c] %@", "zxqv", "zxqv")
                    ).firstMatch
                    scrollIntoView(app, element: block)
                    XCTAssertTrue(block.exists && block.isHittable, "the linked-word block never surfaced")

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

                    let points = [
                        CGVector(dx: 0.05, dy: 0.75),
                        CGVector(dx: 0.05, dy: 0.25),
                        CGVector(dx: 0.02, dy: 0.75),
                        CGVector(dx: 0.02, dy: 0.25),
                        CGVector(dx: 0.08, dy: 0.25),
                        CGVector(dx: 0.08, dy: 0.75),
                    ]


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
                }
                XCTContext.runActivity(named: "Then a miss card names that word") { _ in
                    XCTAssertTrue(sawMiss, "a hit was asserted but no miss card appeared")
                }
                XCTContext.runActivity(named: "And a hit card names its word and shows a gloss with a Chinese character") { _ in
                    XCTAssertTrue(sawHit, "a miss was asserted but no hit card with a gloss appeared")
                }
            }
        }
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

    private func scrollIntoView(_ app: XCUIApplication, element: XCUIElement) {
        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(wash.waitForExistence(timeout: Waits.screen), "the reader body did not appear")
        for _ in 0..<15 {
            if element.exists, element.isHittable { return }
            wash.swipeUp()
        }
    }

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
