#if DEBUG
import ReadLaterCore
import Testing

@testable import ReadLaterUI

/// The journey seed must exercise the rule it claims to. This pins the plan the
/// E2E reads, so a fixture that stops dropping the repeat fails here first.
@Test func titleRepeatFixtureDropsTheRepeat() throws {
    let document = try #require(TitleRepeatFixture.makeDocument())

    #expect(document.title == TitleRepeatFixture.title)
    #expect(document.plan.diagnostics?["title-repeat-drop"] == 1)
    #expect(document.plan.blocks.first?.text == TitleRepeatFixture.firstParagraph)
    #expect(!document.plan.blocks.contains { $0.text == TitleRepeatFixture.repeated })
    #expect(document.plan.spokenWords == TitleRepeatFixture.spokenWords)
}
#endif
