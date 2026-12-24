import SwiftUI

public struct BottomTransport: View, Equatable {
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

    nonisolated public static func == (lhs: BottomTransport, rhs: BottomTransport) -> Bool {
        lhs.isPlaying == rhs.isPlaying && lhs.isFinished == rhs.isFinished
    }

    public var body: some View {
        HStack(spacing: 0) {
            IconButton(systemName: "chevron.left", label: "Previous sentence") { onStepUtterance(-1) }
                .equatable()
                .accessibilityIdentifier(AccessibilityID.railPrevSentence)
            IconButton(systemName: playGlyph, label: playLabel, variant: .circle, action: onPlayPause)
                .equatable()
                .accessibilityIdentifier(AccessibilityID.railPlayPause)
            IconButton(systemName: "chevron.right", label: "Next sentence") { onStepUtterance(1) }
                .equatable()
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
