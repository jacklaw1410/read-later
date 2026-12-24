import SwiftUI

public struct PrimaryActionButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        PrimaryActionBody(configuration: configuration)
    }
}

private struct PrimaryActionBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(isEnabled ? Theme.actionInk : Theme.inkSecondary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isEnabled ? Theme.actionFill : Theme.surface)
                    .opacity(configuration.isPressed ? 0.82 : 1)
            )
            .overlay {
                if !isEnabled {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Theme.line, lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}

public struct SecondaryActionButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Theme.ghostFill)
                    .opacity(configuration.isPressed ? 0.7 : 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Theme.line, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}
