import ReadLaterUI
import XCTest

/// Extraction journey: a page that repeats its title as the first paragraph.
///
/// The seed is built by the real extractor and plan builder, so the reader
/// shows exactly what extraction produced: the title header, the first real
/// paragraph, and a spoken word count with no phantom words.
/// Expected copy for the seeded journey. These literals are the assertion, so
/// a change to the app fixture fails the journey instead of moving with it.
private enum TitleRepeatExpectation {
    static let title = "The bench, the model"
    static let repeated = "The bench, the model."
    static let firstParagraph = "A slow bench tells the truth about a model. Train three seeds, write down every number, and let the table carry the weight it was built to carry."
    static let secondParagraph = "The reader should meet the first paragraph, not the title again. A page that repeats itself costs a reader their place."
    static let spokenWords = (firstParagraph + " " + secondParagraph)
        .split(whereSeparator: { $0.isWhitespace })
        .count
}

final class TitleRepeatTests: XCTestCase {
    func test_firstParagraphRepeatingTheTitleIsNotShownOrSpoken() throws {
        let app = AppLauncher.launch(extraArguments: ["--debug.article=title-repeat-fixture"])
        defer { app.terminate() }

        let library = app.buttons[AccessibilityID.entryLibrary]
        XCTAssertTrue(library.waitForExistence(timeout: Waits.screen), "entry screen did not appear")
        JourneySteps.tap(app, library)

        let row = app.buttons.containing(.staticText, identifier: TitleRepeatExpectation.title).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: Waits.screen), "seeded article is not in the library")
        JourneySteps.tap(app, row)

        let header = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(header.waitForExistence(timeout: Waits.screen), "reader header is missing")
        XCTAssertEqual(JourneySteps.displayed(header), TitleRepeatExpectation.title)

        // The reader body is one text view, so read the whole tree by label and
        // value. Finding the first paragraph proves the body is exposed; the
        // repeated title then has to be absent from the same text.
        let body = readerText(app, until: TitleRepeatExpectation.firstParagraph)
        XCTAssertTrue(body.contains(TitleRepeatExpectation.firstParagraph), "the first real paragraph is missing")
        XCTAssertFalse(body.contains(TitleRepeatExpectation.repeated), "the first paragraph repeats the title")

        // Speech starts at word 0 of the remaining body: no phantom word and
        // no sentence from the dropped block ahead of the first paragraph.
        let progress = app.descendants(matching: .any)[AccessibilityID.readerProgress]
        XCTAssertTrue(progress.waitForExistence(timeout: Waits.screen), "progress is missing")
        let atStart = try XCTUnwrap(progress.value as? String, "the progress element has no value")
        XCTAssertTrue(
            atStart.hasSuffix("0/\(TitleRepeatExpectation.spokenWords)"),
            "speech should start at 0 of \(TitleRepeatExpectation.spokenWords), got \(atStart)"
        )

        JourneySteps.tap(app, app.buttons[AccessibilityID.readerPlayPause])
        let started = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", atStart),
            object: progress
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [started], timeout: Waits.state),
            .completed,
            "playback did not start at the first real paragraph"
        )
    }

    /// Every label and value in the app, until `needle` appears or time runs out.
    private func readerText(_ app: XCUIApplication, until needle: String) -> String {
        let deadline = Date().addingTimeInterval(Waits.screen)
        var all = ""
        repeat {
            all = app.descendants(matching: .any).allElementsBoundByIndex
                .map { "\($0.label) \(($0.value as? String) ?? "")" }
                .joined(separator: "\n")
            if all.contains(needle) { return all }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < deadline
        return all
    }
}
