import SwiftUI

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
