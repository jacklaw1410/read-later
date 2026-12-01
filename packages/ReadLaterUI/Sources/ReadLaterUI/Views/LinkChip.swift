import SwiftUI

/// The lookup-first link chip (`spec/inline-content-rules.md`
/// §tap-disambiguation). Shown only when the tapped word sits in a link run:
/// the card opens first, and this secondary chip opens the run's URL in the
/// browser. The caller owns the open and the return restore (`wasPlaying`,
/// hold, `savedScrollTop`); this view only fires `onOpen`.
public struct LinkChip: View {
    private let url: URL
    private let onOpen: () -> Void

    public init(url: URL, onOpen: @escaping () -> Void) {
        self.url = url
        self.onOpen = onOpen
    }

    public var body: some View {
        Button(CardCopy.openLink) {
            onOpen()
        }
        .buttonStyle(SecondaryActionButtonStyle())
        .frame(minHeight: Theme.minTarget)
        .accessibilityIdentifier(AccessibilityID.lookupOpenLink)
        .accessibilityHint(url.host ?? url.absoluteString)
    }
}
