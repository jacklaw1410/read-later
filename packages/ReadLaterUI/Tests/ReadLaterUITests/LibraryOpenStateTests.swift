import ReadLaterCore
import Testing
@testable import ReadLaterUI

@MainActor
private final class OpenProbe {
    var calls = 0
    var indicatorAtStart = false
    var indicatorAfterDelay = false
}

private func libraryRow(_ key: String) -> LibraryRow {
    LibraryRow(
        entryKey: key,
        contentHash: "hash-\(key)",
        title: key,
        wordIndex: 0,
        totalWords: 700,
        finished: false,
        saved: false
    )
}

@Test("Fast open never flashes the indicator")
@MainActor
func fastOpenNeverShowsTheIndicator() async {
    let state = LibraryOpenState(indicatorDelay: .milliseconds(200))
    let row = libraryRow("fast")
    let probe = OpenProbe()

    let result = await state.open(row) {
        probe.indicatorAtStart = state.indicatorVisible(for: row)
        return true
    }

    #expect(result == .opened)
    #expect(!probe.indicatorAtStart)
    #expect(!state.isOpening)
    #expect(!state.indicatorVisible(for: row))
}

@Test("Slow open shows the row indicator after the threshold")
@MainActor
func slowOpenShowsTheDelayedIndicator() async {
    let state = LibraryOpenState(indicatorDelay: .milliseconds(30))
    let row = libraryRow("slow")
    let probe = OpenProbe()

    let result = await state.open(row) {
        probe.indicatorAtStart = state.indicatorVisible(for: row)
        try? await Task.sleep(for: .milliseconds(250))
        probe.indicatorAfterDelay = state.indicatorVisible(for: row)
        return false
    }

    #expect(result == .failed)
    #expect(!probe.indicatorAtStart)
    #expect(probe.indicatorAfterDelay)
    #expect(!state.isOpening)
    #expect(!state.indicatorVisible(for: row))
}

@Test("Rapid double tap starts exactly one open")
@MainActor
func rapidDoubleTapStartsOneOpen() async {
    let state = LibraryOpenState(indicatorDelay: .milliseconds(200))
    let row = libraryRow("double")
    let probe = OpenProbe()

    let first = Task { @MainActor in
        await state.open(row) {
            probe.calls += 1
            try? await Task.sleep(for: .milliseconds(150))
            return true
        }
    }
    try? await Task.sleep(for: .milliseconds(30))
    let second = await state.open(row) {
        probe.calls += 1
        return true
    }
    let firstResult = await first.value

    #expect(second == .busy)
    #expect(firstResult == .opened)
    #expect(probe.calls == 1)
    #expect(!state.isOpening)
}

@Test("Failed open clears the flight and re-enables rows")
@MainActor
func failedOpenReEnablesRows() async {
    let state = LibraryOpenState(indicatorDelay: .milliseconds(20))
    let row = libraryRow("failed")
    let probe = OpenProbe()

    let failed = await state.open(row) {
        try? await Task.sleep(for: .milliseconds(80))
        return false
    }
    #expect(failed == .failed)
    #expect(!state.isOpening)
    #expect(!state.indicatorVisible(for: row))

    let retried = await state.open(row) {
        probe.calls += 1
        return true
    }
    #expect(retried == .opened)
    #expect(probe.calls == 1)
}
