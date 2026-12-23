import ReadLaterCore
import SwiftUI

public struct MissCardView: View {
    private let telemetry: TelemetryHub
    private let word: String
    private let kind: MissKind
    private let packInstalled: Bool
    private let isOnline: Bool
    private let offerDeclined: Bool
    private let isInstalling: Bool
    private let wasPlayingBeforeLookup: Bool
    private let wordIndex: Int?
    private let onPronounce: () -> Void
    private let linkURL: URL?
    private let onOpenLink: (() -> Void)?
    private let onInstall: () -> Void
    private let onNotNow: () -> Void
    private let onClose: () -> Void
    private let onSearchWeb: () -> Void
    @State private var didLogShown = false

    public init(
        telemetry: TelemetryHub,
        word: String,
        kind: MissKind,
        packInstalled: Bool,
        isOnline: Bool,
        offerDeclined: Bool,
        isInstalling: Bool,
        wasPlayingBeforeLookup: Bool,
        wordIndex: Int?,
        onPronounce: @escaping () -> Void,
        linkURL: URL? = nil,
        onOpenLink: (() -> Void)? = nil,
        onInstall: @escaping () -> Void,
        onNotNow: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onSearchWeb: @escaping () -> Void
    ) {
        self.telemetry = telemetry
        self.word = word
        self.kind = kind
        self.packInstalled = packInstalled
        self.isOnline = isOnline
        self.offerDeclined = offerDeclined
        self.isInstalling = isInstalling
        self.wasPlayingBeforeLookup = wasPlayingBeforeLookup
        self.wordIndex = wordIndex
        self.onPronounce = onPronounce
        self.linkURL = linkURL
        self.onOpenLink = onOpenLink
        self.onInstall = onInstall
        self.onNotNow = onNotNow
        self.onClose = onClose
        self.onSearchWeb = onSearchWeb
    }

    private var showsOffer: Bool {
        MissCard.showsOffer(kind: kind, packInstalled: packInstalled, isOnline: isOnline, offerDeclined: offerDeclined)
    }

    private var showsSearch: Bool {
        MissCard.showsSearch(kind: kind, packInstalled: packInstalled, isOnline: isOnline, offerDeclined: offerDeclined)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(word)
                    .font(Theme.lookupWord())
                    .foregroundStyle(Theme.ink)
                    .accessibilityIdentifier(AccessibilityID.missWord)
                IconButton(systemName: "speaker.wave.2", label: "Pronounce \(word)", action: onPronounce)
                    .equatable()
                    .accessibilityIdentifier(AccessibilityID.missPronounce)
                    .padding(.vertical, -10)
                    .padding(.leading, -2)
                    .padding(.trailing, -12)
            }
            Text(LookupOutcome.miss(kind).label)
                .font(Theme.caption())
                .foregroundStyle(Theme.inkSecondary)
                .padding(.top, 2)
                .padding(.bottom, 12)

            Divider()

            if showsOffer {
                VStack(alignment: .leading, spacing: 2) {
                    Text(CardCopy.offerTitle)
                        .font(Theme.player().weight(.semibold))
                        .foregroundStyle(Theme.ink)
                    Text(CardCopy.offerMeta)
                        .font(Theme.caption())
                        .foregroundStyle(Theme.inkSecondary)
                    Text(CardCopy.offerWayBack)
                        .font(Theme.caption())
                        .foregroundStyle(Theme.inkSecondary)
                }
                .padding(.vertical, 12)

                Divider()
            }

            Text(CardCopy.missSourceLine(packInstalled: packInstalled))
                .font(Theme.caption())
                .foregroundStyle(Theme.inkSecondary)
                .padding(.vertical, 8)

            if let linkURL, let onOpenLink {
                LinkChip(url: linkURL, onOpen: onOpenLink)
                    .padding(.top, 8)
            }

            Divider()

            Text(CardCopy.pauseLine(wasPlayingBeforeLookup: wasPlayingBeforeLookup, wordIndex: wordIndex))
                .font(Theme.caption())
                .foregroundStyle(Theme.inkSecondary)
                .padding(.top, 8)

            footer
                .padding(.top, 8)
        }
        .padding(Theme.screenGutter)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.missCard)
        .onAppear {
            DispatchQueue.main.async {
                guard !didLogShown else { return }
                didLogShown = true
                telemetry.record(
                    TelemetryName.cardShown,
                    fields: ["word": word, "kind": "miss"]
                )
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if showsOffer {
            HStack(spacing: 8) {
                Button(isInstalling ? CardCopy.installing : CardCopy.install, action: onInstall)
                    .buttonStyle(PrimaryActionButtonStyle())
                    .disabled(isInstalling)
                    .accessibilityIdentifier(AccessibilityID.missInstall)
                Button(CardCopy.notNow, action: onNotNow)
                    .buttonStyle(SecondaryActionButtonStyle())
                    .accessibilityIdentifier(AccessibilityID.missNotNow)
            }
        } else if showsSearch {
            HStack(spacing: 8) {
                Button(CardCopy.close, action: onClose)
                    .buttonStyle(SecondaryActionButtonStyle())
                    .accessibilityIdentifier(AccessibilityID.missClose)
                Button(CardCopy.searchWeb, action: onSearchWeb)
                    .buttonStyle(SecondaryActionButtonStyle())
                    .accessibilityIdentifier(AccessibilityID.missSearch)
            }
        } else {
            Button(CardCopy.close, action: onClose)
                .buttonStyle(SecondaryActionButtonStyle())
                .accessibilityIdentifier(AccessibilityID.missClose)
        }
    }
}
