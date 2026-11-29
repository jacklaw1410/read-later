#if canImport(SwiftUI)

import ReadLaterCore
import SwiftUI

/// The bottom card container. A `ZStack` layer: scrim plus a card anchored
/// above the player bar. Never a `.sheet` or a popover.
public struct CardSheet<Content: View>: View {
    private let onDismiss: () -> Void
    private let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(onDismiss: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.onDismiss = onDismiss
        self.content = content()
    }

    public var body: some View {
        ZStack {
            Theme.scrim
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)
            VStack {
                Spacer(minLength: 0)
                VStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.line)
                        .frame(width: 36, height: 4)
                        .padding(.top, 8)
                    content
                }
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
                .shadow(color: Color.black.opacity(0.18), radius: 40, x: 0, y: 12)
                .padding(.horizontal, 12)
                .padding(.bottom, 58)
            }
        }
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }
}

#endif
