import ReadLaterCore
import SwiftUI

public struct PlayerBar: View {
    private let progress: PlayerProgress
    private let isPlaying: Bool
    private let onPlayPause: () -> Void
    private let onSpeed: (Float) -> Void
    private let onScrub: (Double) -> Void
    private let onPreviewScrub: (Double) -> Void
    private let onScrubbingChanged: (Bool) -> Void

    @State private var scrubFraction: Double?
    @State private var lastFire = Date.distantPast

    @AppStorage("rl-play-trailing") private var playOnTrailing = true

    public init(
        progress: PlayerProgress,
        isPlaying: Bool,
        onPlayPause: @escaping () -> Void,
        onSpeed: @escaping (Float) -> Void,
        onScrub: @escaping (Double) -> Void,
        onPreviewScrub: @escaping (Double) -> Void = { _ in },
        onScrubbingChanged: @escaping (Bool) -> Void
    ) {
        self.progress = progress
        self.isPlaying = isPlaying
        self.onPlayPause = onPlayPause
        self.onSpeed = onSpeed
        self.onScrub = onScrub
        self.onPreviewScrub = onPreviewScrub
        self.onScrubbingChanged = onScrubbingChanged
    }

    public var body: some View {
        HStack(spacing: 10) {
            if playOnTrailing {
                scrubTrack
                speedButton
                clock
                playButton
            } else {
                playButton
                scrubTrack
                speedButton
                clock
            }
        }
        .frame(height: 58)
        .padding(.horizontal, Theme.screenGutter)
        .background(Theme.surface)
        .overlay(alignment: .top) {
            Theme.line.frame(height: 1)
        }
        .contextMenu {
            Picker("Play button", selection: $playOnTrailing) {
                Text("Right").tag(true)
                Text("Left").tag(false)
            }
        }
    }

    private var clock: some View {
        Text(progress.timeLabel)
            .font(Theme.mono())
            .foregroundStyle(Theme.inkSecondary)
    }

    private var playButton: some View {
        Button(action: onPlayPause) {
            Image(systemName: playGlyph)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.actionInk)
                .frame(width: 44, height: 44)
                .background(Theme.actionFill)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playLabel)
        .accessibilityIdentifier(AccessibilityID.readerPlayPause)
    }

    private var playGlyph: String {
        if progress.isFinished { return "arrow.counterclockwise" }
        return isPlaying ? "pause.fill" : "play.fill"
    }

    private var playLabel: String {
        if progress.isFinished { return "Replay" }
        return isPlaying ? "Pause" : "Play"
    }

    private var shownFraction: Double {
        scrubFraction ?? progress.fraction
    }

    private var scrubTrack: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Theme.line)
                    .frame(height: 4)
                Capsule()
                    .fill(Theme.brand)
                    .frame(width: shownFraction * geo.size.width, height: 4)
                Circle()
                    .fill(Theme.brand)
                    .frame(width: 16, height: 16)
                    .offset(x: shownFraction * geo.size.width - 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(scrubGesture(width: geo.size.width))
            .focusable()
            .onKeyPress(phases: .down) { press in
                switch press.key {
                case .leftArrow:
                    seekStep(press.modifiers.contains(.shift) ? -10 : -1)
                    return .handled
                case .rightArrow:
                    seekStep(press.modifiers.contains(.shift) ? 10 : 1)
                    return .handled
                default:
                    return .ignored
                }
            }
            .accessibilityLabel("Reading progress")
            .accessibilityValue(progress.timeLabel)
            .accessibilityIdentifier(AccessibilityID.readerProgress)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: seekStep(1)
                case .decrement: seekStep(-1)
                @unknown default: break
                }
            }
        }
        .frame(height: 44)
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let fraction = clamped(value.location.x / max(width, 1))
                if scrubFraction == nil {
                    scrubFraction = fraction
                    onScrubbingChanged(true)
                    firePreview(fraction)
                } else {
                    scrubFraction = fraction
                    firePreviewThrottled(fraction)
                }
            }
            .onEnded { value in
                let fraction = clamped(value.location.x / max(width, 1))
                scrubFraction = nil
                onScrub(fraction)
                onScrubbingChanged(false)
            }
    }

    private func clamped(_ value: Double) -> Double {
        min(1, max(0, value))
    }

    private func firePreviewThrottled(_ fraction: Double) {
        guard Date().timeIntervalSince(lastFire) >= 0.05 else { return }
        firePreview(fraction)
    }

    private func firePreview(_ fraction: Double) {
        lastFire = Date()
        onPreviewScrub(fraction)
    }

    private func seekStep(_ delta: Int) {
        guard progress.totalWords > 0 else { return }
        let target = min(progress.totalWords, max(0, progress.wordIndex + delta))
        onScrub(Double(target) / Double(progress.totalWords))
    }

    private var speedButton: some View {
        Menu {
            Picker("Speed", selection: speedBinding) {
                ForEach(Pace.steps, id: \.self) { step in
                    Text(Pace.speedLabel(step)).tag(step)
                }
            }
        } label: {
            Text(Pace.speedLabel(progress.speed))
                .font(Theme.chip())
                .tracking(Theme.chipTracking)
                .foregroundStyle(Theme.ink)
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Speed \(String(format: "%g", progress.speed)) times")
        .accessibilityIdentifier(AccessibilityID.readerSpeed)
    }

    private var speedBinding: Binding<Float> {
        Binding(get: { progress.speed }, set: { onSpeed($0) })
    }
}
