import SwiftUI

public struct HoldResumeControl: View, Equatable {
    private let isHeld: Bool
    private let isPlaying: Bool
    private let onResume: () -> Void

    public init(isHeld: Bool, isPlaying: Bool, onResume: @escaping () -> Void) {
        self.isHeld = isHeld
        self.isPlaying = isPlaying
        self.onResume = onResume
    }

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

public struct WashResumeControl: View, Equatable {
    private let onReturn: () -> Void

    public init(onReturn: @escaping () -> Void) {
        self.onReturn = onReturn
    }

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
