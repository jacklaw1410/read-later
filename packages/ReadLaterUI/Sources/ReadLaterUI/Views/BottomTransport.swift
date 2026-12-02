import SwiftUI

/// Play and sentence chevrons for the bottom bar. The chevrons point left and
/// right for previous and next sentence. The identifiers are the canonical
/// rail IDs, so each control keeps one identifier for the tests.
///
/// No `Equatable`: after the wash moved to per-block cursors, a wash tick no
/// longer re-evaluates the reader screen, so this view is not on the tick path
/// and the old conformance only claimed a skip it did not perform.
public struct BottomTransport: View {
    private let isPlaying: Bool
    private let isFinished: Bool
    private let onPlayPause: () -> Void
    private let onStepUtterance: (Int) -> Void

    public init(
        isPlaying: Bool,
        isFinished: Bool,
        onPlayPause: @escaping () -> Void,
        onStepUtterance: @escaping (Int) -> Void
    ) {
        self.isPlaying = isPlaying
        self.isFinished = isFinished
        self.onPlayPause = onPlayPause
        self.onStepUtterance = onStepUtterance
    }

    public var body: some View {
        let _ = ReaderBodyProbe.hit("transport")
        HStack(spacing: 0) {
            IconButton(systemName: "chevron.left", label: "Previous sentence") { onStepUtterance(-1) }
                .accessibilityIdentifier(AccessibilityID.railPrevSentence)
            IconButton(systemName: playGlyph, label: playLabel, variant: .circle, action: onPlayPause)
                .accessibilityIdentifier(AccessibilityID.railPlayPause)
            IconButton(systemName: "chevron.right", label: "Next sentence") { onStepUtterance(1) }
                .accessibilityIdentifier(AccessibilityID.railNextSentence)
        }
    }

    private var playGlyph: String {
        if isFinished { return "arrow.counterclockwise" }
        return isPlaying ? "pause.fill" : "play.fill"
    }

    private var playLabel: String {
        if isFinished { return "Replay" }
        return isPlaying ? "Pause" : "Play"
    }
}
