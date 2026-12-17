import ReadLaterCore
import SwiftUI

/// Shared chrome for the Library and Settings sheets: a fixed-height eyebrow
/// header with Close, the sheet gutter, and a paper body for plain list rows.
public struct SheetChrome<Content: View>: View {
    private let title: String
    private let onClose: () -> Void
    private let content: Content

    public init(
        title: String,
        onClose: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.onClose = onClose
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            content
        }
        .background(Theme.paper)
    }

    private var header: some View {
        HStack(spacing: Theme.controlGap) {
            Text(title)
                .font(Theme.eyebrow())
                .tracking(Theme.eyebrowTracking)
                .textCase(.uppercase)
                .foregroundStyle(Theme.inkSecondary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Button(LibraryCopy.close, action: onClose)
                .font(.system(size: 13))
                .foregroundStyle(Theme.inkSecondary)
                .buttonStyle(.plain)
                .frame(minWidth: Theme.minTarget, minHeight: Theme.minTarget)
        }
        .padding(.horizontal, Theme.sheetGutter)
        .frame(height: Theme.sheetHeader)
        .background(Theme.surface)
        .overlay(Divider(), alignment: .bottom)
    }
}

/// Plain list row chrome shared by both sheets.
public extension View {
    func sheetRowChrome() -> some View {
        self
            .listRowInsets(
                EdgeInsets(
                    top: 12,
                    leading: Theme.sheetGutter,
                    bottom: 12,
                    trailing: Theme.sheetGutter
                )
            )
            .listRowSeparator(.visible)
            .listRowSeparatorTint(Theme.line)
            .listRowBackground(Theme.paper)
    }
}
