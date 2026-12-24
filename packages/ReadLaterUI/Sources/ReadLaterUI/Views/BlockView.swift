import ReadLaterCore
import SwiftUI

public struct BlockView: View {
    private let block: ReadLaterCore.Block
    private let washCursor: BlockWashState
    private let playback: PlaybackState
    private let selectedWordIndex: Int?
    private let slots: [WordSlot]
    private let footnote: FootnoteAttachment?
    private let autoScroll: Bool
    private let onTapWord: (Int, WordSlot?, String) -> Void
    private let onTapNote: (Int) -> Void
    private let onOpenOriginal: (() -> Void)?
    @State private var showsTableHint = false

    public init(
        block: ReadLaterCore.Block,
        washCursor: BlockWashState,
        playback: PlaybackState,
        selectedWordIndex: Int? = nil,
        slots: [WordSlot],
        footnote: FootnoteAttachment? = nil,
        autoScroll: Bool = false,
        onTapWord: @escaping (Int, WordSlot?, String) -> Void,
        onTapNote: @escaping (Int) -> Void,
        onOpenOriginal: (() -> Void)? = nil
    ) {
        self.block = block
        self.washCursor = washCursor
        self.playback = playback
        self.selectedWordIndex = selectedWordIndex
        self.slots = slots
        self.footnote = footnote
        self.autoScroll = autoScroll
        self.onTapWord = onTapWord
        self.onTapNote = onTapNote
        self.onOpenOriginal = onOpenOriginal
    }

    public var body: some View {
        blockContent
    }

    @ViewBuilder
    private var blockContent: some View {
        switch block.kind {
        case .footnoteMarker, .footnoteBody:
            EmptyView()
        case .code:
            SkipShell(label: BlockKind.code.skipChipLabel) { codeBody }
        case .table:
            tableBody
        case .figure, .image:
            if block.isTrackingPixel {
                EmptyView()
            } else {
                figureBody
            }
        case .math:
            SkipShell(label: BlockKind.math.skipChipLabel) { mathBody }
        case .embed:
            SkipShell(label: BlockKind.embed.skipChipLabel) { embedBody }
        case .pullQuote:
            if block.resolvedSpokenSentences.isEmpty {
                SkipShell(label: BlockKind.pullQuote.skipChipLabel) { pullQuoteBody }
            } else {
                pullQuoteRead
            }
        case .nav:
            SkipShell(label: BlockKind.nav.skipChipLabel) { navBody }
        case .heading:
            headingBody
        case .quote:
            if block.isSkippedByAudio {
                SkipShell(label: BlockKind.quote.skipChipLabel) { skippedProseBody }
            } else {
                quoteBody
            }
        case .list:
            if block.isSkippedByAudio {
                SkipShell(label: block.kind.skipChipLabel) { listBody { skippedProseBody } }
            } else {
                listBody { proseBody }
            }
        case .prose, .aside, .cjk:
            if block.isSkippedByAudio {
                SkipShell(label: block.kind.skipChipLabel) { skippedProseBody }
            } else {
                proseBody
            }
        }
    }

    private func listBody<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: Theme.inlineGap) {
            if let marker = listMarker(for: block) {
                Text(marker)
                    .font(Theme.body())
                    .monospacedDigit()
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(
                        minWidth: ReaderMetrics.listMarkerGutter,
                        minHeight: ReaderMetrics.bodyLineHeight,
                        alignment: .bottomTrailing
                    )
                    .accessibilityHidden(true)
            }
            content()
        }
    }

    private var spokenSlots: [WordSlot] { slots }

    private func tap(_ slot: WordSlot?, _ word: String) {
        onTapWord(block.id, slot, word)
    }

    private var proseBody: some View {
        WashableText(
            text: block.text,
            slots: spokenSlots,
            washCursor: washCursor,
            playback: playback,
            selectedWordIndex: selectedWordIndex,
            marker: footnote?.marker,
            autoScroll: autoScroll
        ) { slot, word in
            tap(slot, word)
        } onTapMarker: {
            if let footnote { onTapNote(footnote.noteIndex) }
        }
    }

    private var headingBody: some View {
        WashableText(
            text: block.text,
            slots: spokenSlots,
            washCursor: washCursor,
            playback: playback,
            selectedWordIndex: selectedWordIndex,
            style: .heading,
            marker: footnote?.marker,
            autoScroll: autoScroll
        ) { slot, word in
            tap(slot, word)
        } onTapMarker: {
            if let footnote { onTapNote(footnote.noteIndex) }
        }
    }

    private var quoteBody: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Theme.brand)
                .frame(width: ReaderMetrics.quoteBorder)
            WashableText(
                text: block.text,
                slots: spokenSlots,
                washCursor: washCursor,
                    playback: playback,
                selectedWordIndex: selectedWordIndex,
                marker: footnote?.marker
            ) { slot, word in
                tap(slot, word)
            } onTapMarker: {
                if let footnote { onTapNote(footnote.noteIndex) }
            }
            .padding(.leading, ReaderMetrics.quoteInset)
        }
    }

    private var skippedProseBody: some View {
        WashableText(text: block.text, slots: [], washCursor: BlockWashState(), playback: PlaybackState(), tone: .skip) { _, word in
            tap(nil, word)
        }
    }

    private var codeBody: some View {
        Text(block.text)
            .font(Theme.code())
            .foregroundStyle(Theme.inkSecondary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tableBody: some View {
        let display = tableDisplay(caption: block.caption, rows: tableRows())
        return VStack(alignment: .leading, spacing: 8) {
            if !display.rows.isEmpty {
                gridBody(rows: display.rows)
            }
            if let caption = display.caption {
                let slots = captionSlots(spokenSlots, caption: caption, blockText: block.text)
                WashableText(
                    text: caption,
                    slots: slots,
                    washCursor: washCursor,
                            playback: playback,
                    style: .small,
                    tone: .meta
                ) { slot, word in
                    tap(slot, word)
                }
                .accessibilityIdentifier(AccessibilityID.tableCaption)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(BlockKind.table.skipChipLabel ?? "Table")
    }

    private struct TableWidths: PreferenceKey, Equatable {
        static var defaultValue: TableWidths { TableWidths() }
        var content: CGFloat?
        var viewport: CGFloat?
        static func reduce(value: inout TableWidths, nextValue: () -> TableWidths) {
            let next = nextValue()
            if next.content != nil { value.content = next.content }
            if next.viewport != nil { value.viewport = next.viewport }
        }
    }

    private func gridBody(rows: [[String]]) -> some View {
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    HStack(spacing: 0) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            WashableText(
                                text: cell,
                                slots: [],
                                washCursor: BlockWashState(),
                                playback: PlaybackState(),
                                style: .small,
                                tone: .skip,
                                alignment: .center
                            ) { _, word in
                                tap(nil, word)
                            }
                            .frame(width: 120)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        }
                    }
                    .background(rowIndex == 0 ? Theme.chipSurface : Color.clear)
                    .fontWeight(rowIndex == 0 ? .bold : .regular)
                    if rowIndex < rows.count - 1 {
                        Divider()
                    }
                }
            }
            .padding(.horizontal, Theme.screenGutter)
            .background {
                GeometryReader { geo in
                    Color.clear.preference(
                        key: TableWidths.self,
                        value: TableWidths(content: geo.size.width, viewport: nil)
                    )
                }
            }
        }
        .padding(.horizontal, -Theme.screenGutter)
        .background {
            GeometryReader { geo in
                Color.clear.preference(key: TableWidths.self, value: TableWidths(content: nil, viewport: geo.size.width))
            }
        }
        .onPreferenceChange(TableWidths.self) { widths in
            if let content = widths.content, let viewport = widths.viewport {
                showsTableHint = tableContentOverflows(contentWidth: content, viewportWidth: viewport)
            }
        }
        .overlay(alignment: .trailing) {
            if showsTableHint {
                LinearGradient(
                    colors: [.clear, Theme.inkSecondary.opacity(0.14)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 24)
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Theme.line, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier(AccessibilityID.tableScroll)
    }

    private var figureBody: some View {
        FigureImageView(
            imageURL: block.imageURL,
            alt: block.alt,
            caption: block.text,
            pixelHint: block.pixelHint
        ) { word in
            tap(nil, word)
        }
    }

    private var mathBody: some View {
        Text(block.text)
            .font(Theme.body())
            .foregroundStyle(Theme.inkSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    private var embedBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(block.text) · audio skips")
                .font(Theme.caption())
                .foregroundStyle(Theme.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onOpenOriginal {
                Button("Open original ↗", action: onOpenOriginal)
                    .buttonStyle(SecondaryActionButtonStyle())
                    .frame(minHeight: Theme.minTarget)
                    .accessibilityIdentifier(AccessibilityID.embedOpen)
            }
        }
    }

    private var pullQuoteBody: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Theme.inkSecondary)
                .frame(width: ReaderMetrics.quoteBorder)
            Text(block.text)
                .font(.system(size: 16, weight: .regular, design: .serif).italic())
                .foregroundStyle(Theme.inkSecondary)
                .padding(.leading, 10)
        }
    }

    private var pullQuoteRead: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Theme.brand)
                .frame(width: ReaderMetrics.quoteBorder)
            WashableText(
                text: block.text,
                slots: spokenSlots,
                washCursor: washCursor,
                    playback: playback,
                marker: footnote?.marker
            ) { slot, word in
                tap(slot, word)
            } onTapMarker: {
                if let footnote { onTapNote(footnote.noteIndex) }
            }
            .padding(.leading, ReaderMetrics.quoteInset)
        }
    }

    private var navBody: some View {
        Text(block.text)
            .font(Theme.caption())
            .foregroundStyle(Theme.inkSecondary)
    }

    public var accessibleImageLabel: String {
        guard let alt = block.alt, !alt.isEmpty else { return "Image" }
        return alt
    }

    public func tableRows() -> [[String]] {
        let sources: [String]
        if block.children.isEmpty {
            sources = block.text.components(separatedBy: .newlines)
        } else {
            sources = block.children.map(\.text)
        }
        return sources.compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            if trimmed.contains("\t") {
                return trimmed.components(separatedBy: "\t")
            }
            if trimmed.contains("|") {
                var inner = Substring(trimmed)
                if inner.hasPrefix("|") { inner = inner.dropFirst() }
                if inner.hasSuffix("|") { inner = inner.dropLast() }
                return inner.split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
            }
            return [trimmed]
        }
    }
}

struct SkipShell<Content: View>: View {
    var label: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle()
                .fill(Theme.line)
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(.leading, 16)
        }
        .overlay(alignment: .topLeading) {
            Image(systemName: "speaker.slash")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.inkSecondary)
                .frame(width: 20, height: 20)
                .background(Theme.paper)
                .clipShape(Circle())
                .overlay(Circle().stroke(Theme.line, lineWidth: 1))
                .offset(x: -10)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label ?? "Skipped by audio")
        .accessibilityIdentifier(AccessibilityID.skipShell)
    }
}
