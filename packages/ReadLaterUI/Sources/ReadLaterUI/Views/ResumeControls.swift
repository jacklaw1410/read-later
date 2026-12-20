import SwiftUI

/// Strip above the player during playback while auto-scroll is held. One
/// pill, one button.
public struct HoldResumeControl: View, Equatable {
    private let isHeld: Bool
    private let isPlaying: Bool
    private let onResume: () -> Void

    public init(isHeld: Bool, isPlaying: Bool, onResume: @escaping () -> Void) {
        self.isHeld = isHeld
        self.isPlaying = isPlaying
        self.onResume = onResume
    }

    /// Data-only: the action closure is ignored in equality, so a parent that
    /// re-evaluates for another reason does not re-run this control. Call sites
    /// apply `.equatable()`.
    nonisolated public static func == (lhs: HoldResumeControl, rhs: HoldResumeControl) -> Bool {
        lhs.isHeld == rhs.isHeld && lhs.isPlaying == rhs.isPlaying
    }

    public var body: some View {
        if isHeld && isPlaying {
            Button(action: onResume) {
                HStack(spacing: 8) {
                    Image(systemName: "pause.fill")
                    Text("Auto-scroll held")
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(Theme.holdBorder)
                        .frame(width: 1, height: 16)
                    Text("Resume")
                        .fontWeight(.semibold)
                }
                .font(Theme.chip())
                .tracking(Theme.chipTracking)
                .foregroundStyle(Theme.holdInk)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Theme.holdSurface)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Theme.holdBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Auto-scroll held — resume")
            .padding(.vertical, 8)
            .padding(.horizontal, Theme.screenGutter)
            .frame(maxWidth: .infinity)
            .background(Theme.surface)
            .overlay(alignment: .top) {
                Theme.line.frame(height: 1)
            }
        }
    }
}

/// Quiet wash resume control. Shown whenever the wash is off-screen while
/// playback is paused; the Hold resume control covers the held case during
/// playback. Same surface, ink, edge and chip type as the Hold resume
/// control, so the two read as one control. The tap is the explicit user
/// action that scrolls back; play alone never yanks.
public struct WashResumeControl: View, Equatable {
    private let onReturn: () -> Void

    public init(onReturn: @escaping () -> Void) {
        self.onReturn = onReturn
    }

    /// No data: every instance is identical. The parent gates visibility, so
    /// the control itself never distinguishes a re-evaluation. Call sites apply
    /// `.equatable()`.
    nonisolated public static func == (lhs: WashResumeControl, rhs: WashResumeControl) -> Bool {
        true
    }

    public var body: some View {
        Button(action: onReturn) {
            HStack(spacing: 8) {
                Image(systemName: "location.fill")
                Text("Wash off-screen")
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(Theme.holdBorder)
                    .frame(width: 1, height: 16)
                Text("Return")
                    .fontWeight(.semibold)
            }
            .font(Theme.chip())
            .tracking(Theme.chipTracking)
            .foregroundStyle(Theme.holdInk)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Theme.holdSurface)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Theme.holdBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Wash off-screen — return to wash")
        .padding(.vertical, 8)
        .padding(.horizontal, Theme.screenGutter)
        .frame(maxWidth: .infinity)
        .background(Theme.surface)
        .overlay(alignment: .top) {
            Theme.line.frame(height: 1)
        }
    }
}
