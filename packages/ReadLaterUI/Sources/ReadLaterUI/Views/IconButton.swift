import SwiftUI

public enum IconButtonVariant: Sendable, Equatable {
    case quiet
    case filled
    case circle
}

public struct IconGlyph: View, Equatable {
    private let systemName: String
    private let variant: IconButtonVariant

    public init(systemName: String, variant: IconButtonVariant = .quiet) {
        self.systemName = systemName
        self.variant = variant
    }

    nonisolated public static func == (lhs: IconGlyph, rhs: IconGlyph) -> Bool {
        lhs.systemName == rhs.systemName && lhs.variant == rhs.variant
    }

    public var body: some View {
        Image(systemName: systemName)
            .font(Theme.icon())
            .foregroundStyle(variant.ink)
            .frame(width: Theme.minTarget, height: Theme.minTarget)
            .background { surface }
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var surface: some View {
        switch variant {
        case .quiet:
            Color.clear
        case .filled:
            RoundedRectangle(cornerRadius: Theme.buttonRadius)
                .fill(Theme.actionFill)
        case .circle:
            Circle()
                .fill(Theme.actionFill)
        }
    }
}

public struct IconButton: View, Equatable {
    private let systemName: String
    private let label: String
    private let variant: IconButtonVariant
    private let action: () -> Void

    public init(
        systemName: String,
        label: String,
        variant: IconButtonVariant = .quiet,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.label = label
        self.variant = variant
        self.action = action
    }

    nonisolated public static func == (lhs: IconButton, rhs: IconButton) -> Bool {
        lhs.systemName == rhs.systemName
            && lhs.label == rhs.label
            && lhs.variant == rhs.variant
    }

    public var body: some View {
        Button(action: action) {
            IconGlyph(systemName: systemName, variant: variant)
                .equatable()
        }
        .buttonStyle(IconButtonStyle(variant: variant))
        .accessibilityLabel(label)
    }
}

extension IconButtonVariant {
    var ink: Color {
        switch self {
        case .quiet: Theme.ink
        case .filled, .circle: Theme.actionInk
        }
    }

    var pressedOpacity: Double {
        switch self {
        case .quiet: 0.7
        case .filled, .circle: 0.82
        }
    }
}

struct IconButtonStyle: ButtonStyle {
    let variant: IconButtonVariant

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? variant.pressedOpacity : 1)
    }
}
