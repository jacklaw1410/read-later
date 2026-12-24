import Testing

@testable import ReadLaterCore

@Test func peekDoesNotConsumeTheStash() {
    var latch = ResumeLatch()
    #expect(latch.peek() == nil)
    latch.stash(42)
    #expect(latch.peek() == 42)
    #expect(latch.peek() == 42)
}

@Test func failedStartKeepsTheStashForTheNextPress() {
    var latch = ResumeLatch()
    latch.stash(42)
    attemptStart(&latch, started: false)
    #expect(latch.peek() == 42)
}

@Test func successfulStartClearsTheStash() {
    var latch = ResumeLatch()
    latch.stash(42)
    attemptStart(&latch, started: true)
    #expect(latch.peek() == nil)
}

private func attemptStart(_ latch: inout ResumeLatch, started: Bool) {
    guard started else { return }
    latch.clear()
}

@Test func restashOverwritesThePreviousWord() {
    var latch = ResumeLatch()
    latch.stash(10)
    latch.stash(77)
    #expect(latch.peek() == 77)
}
