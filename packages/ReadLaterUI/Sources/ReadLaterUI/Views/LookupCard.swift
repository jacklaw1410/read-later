import ReadLaterCore
import SwiftUI

public struct LookupCard: View {
    private let telemetry: TelemetryHub
    private let result: LookupResult
    private let wasPlayingBeforeLookup: Bool
    private let wordIndex: Int?
    private let isCurrentWashWord: Bool
    private let onPronounce: () -> Void
    private let linkURL: URL?
    private let onOpenLink: (() -> Void)?
    private let onClose: () -> Void
    @State private var didLogShown = false

    public init(
        telemetry: TelemetryHub,
        result: LookupResult,
        wasPlayingBeforeLookup: Bool,
        wordIndex: Int?,
        isCurrentWashWord: Bool,
        onPronounce: @escaping () -> Void,
        linkURL: URL? = nil,
        onOpenLink: (() -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.telemetry = telemetry
        self.result = result
        self.wasPlayingBeforeLookup = wasPlayingBeforeLookup
        self.wordIndex = wordIndex
        self.isCurrentWashWord = isCurrentWashWord
        self.onPronounce = onPronounce
        self.linkURL = linkURL
        self.onOpenLink = onOpenLink
        self.onClose = onClose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(result.word)
                    .font(Theme.lookupWord())
                    .foregroundStyle(Theme.ink)
                    .accessibilityIdentifier(AccessibilityID.lookupWord)
                IconButton(systemName: "speaker.wave.2", label: "Pronounce \(result.word)", action: onPronounce)
                    .equatable()
                    .accessibilityIdentifier(AccessibilityID.lookupPronounce)
                    .padding(.vertical, -10)
                    .padding(.leading, -2)
                    .padding(.trailing, -12)
            }
            metaLine
            if let accentVariant = result.accentVariant {
                Text(accentVariant)
                    .font(Theme.caption())
                    .foregroundStyle(Theme.inkSecondary)
            }

            Divider()
                .padding(.top, 12)

            if !result.gloss.isEmpty {
                Text(result.gloss)
                    .font(Theme.gloss())
                    .foregroundStyle(Theme.ink)
                    .padding(.vertical, 12)
                    .accessibilityIdentifier(AccessibilityID.lookupGloss)
            }

            if isCurrentWashWord {
                Text(CardCopy.coincidenceNote)
                    .font(Theme.caption())
                    .foregroundStyle(Theme.holdInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.holdSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.holdBorder, lineWidth: 1))
                    .padding(.bottom, 12)
            }

            Divider()

            Text(CardCopy.hitSourceLine(for: result))
                .font(Theme.caption())
                .foregroundStyle(Theme.inkSecondary)
                .padding(.vertical, 8)

            Divider()

            Text(CardCopy.pauseLine(wasPlayingBeforeLookup: wasPlayingBeforeLookup, wordIndex: wordIndex))
                .font(Theme.caption())
                .foregroundStyle(Theme.inkSecondary)
                .padding(.top, 8)

            if let linkURL, let onOpenLink {
                LinkChip(url: linkURL, onOpen: onOpenLink)
                    .padding(.top, 8)
            }

            Button(CardCopy.close, action: onClose)
                .buttonStyle(SecondaryActionButtonStyle())
                .padding(.top, 8)
        }
        .padding(Theme.screenGutter)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.lookupCard)
        .onAppear {
            DispatchQueue.main.async {
                guard !didLogShown else { return }
                didLogShown = true
                telemetry.record(
                    TelemetryName.cardShown,
                    fields: ["word": result.word, "kind": "hit"]
                )
            }
        }
    }

    @ViewBuilder
    private var metaLine: some View {
        let bits = [result.phonetic, result.partOfSpeech].compactMap { $0 }.filter { !$0.isEmpty }
        if !bits.isEmpty {
            Text(bits.joined(separator: " · "))
                .font(Theme.caption())
                .foregroundStyle(Theme.inkSecondary)
        }
    }
}
