import ReadLaterCore
import SwiftUI

/// Renders one block. Spoken prose-family blocks wash; every other kind
/// renders the skip shell. Words in skipped text stay tappable for lookup
/// but carry no `WordSlot`, so the caller passes nil and the raw word.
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
    /// Opens the embed's original page. Nil until the caller supplies an
    /// opener: the shell then stays inert calm type. The caller passes a
    /// closure only when the block carries an `embedURL`, so the button
    /// never shows for a shell with nowhere to go.
    private let onOpenOriginal: (() -> Void)?
    /// Table scroll hint. True only when the grid overflows its viewport,
    /// measured by paired width preferences in `gridBody`.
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
            // The grid scrolls in place with its caption below. No
            // shell box and no chip — the scroll region's accessibility
            // label carries the skipped-by-audio mark keeping order.
            tableBody
        case .figure, .image:
            // Tracking pixels draw nothing at all. A real image gets the
            // tappable placeholder with its caption below. No shell.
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

    /// Hanging indent for list items. The marker lives in a gutter outside
    /// the spoken block text, so slot offsets and the spoken-slice invariant
    /// stay untouched. Voice already speaks the ordinal and stays silent for
    /// the bullet, so the marker is hidden from accessibility.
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
                        alignment: .trailing
                    )
                    .accessibilityHidden(true)
            }
            content()
        }
    }

    // MARK: - Spoken bodies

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

    // MARK: - Skip shell bodies

    private var skippedProseBody: some View {
        WashableText(text: block.text, slots: [], washCursor: BlockWashState(), playback: PlaybackState(), tone: .skip) { _, word in
            tap(nil, word)
        }
    }

    private var codeBody: some View {
        // Wrapped, not horizontally scrolled. A scroll view with hidden
        // indicators hides code with no cue that more exists, and the reader
        // is on a 430 pt window. Line breaks inside a string are visible; a
        // line that is silently cut is not.
        //
        // reader presentation: label order: the label order (figcaption, then aria-label,
        // then language class like "language-python" → "Python code", else
        // the fallback "code block") is extractor business — no `Block`
        // field carries the caption source today.
        Text(block.text)
            .font(Theme.code())
            .foregroundStyle(Theme.inkSecondary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tableBody: some View {
        // The grid first, the caption below it and OUTSIDE the scroll
        // area, so media meets the eye before the meta line. The caption
        // ships inside the table text (slice invariant), so the grid would
        // repeat it: `tableDisplay` prefers the `caption` field and drops
        // the duplicate row. Figure captions keep the same contract in
        // `figureBody`.
        let display = tableDisplay(caption: block.caption, rows: tableRows())
        return VStack(alignment: .leading, spacing: 8) {
            if !display.rows.isEmpty {
                gridBody(rows: display.rows)
            }
            if let caption = display.caption {
                // The plan maps caption sentences into block-text offsets.
                // This view shows the caption alone, so the slots shift to
                // caption coordinates; the wash and the tap stay correct.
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

    /// Width keys for the trailing-edge scroll hint. The grid reports
    /// its width, the viewport reports its own; the hint shows only when
    /// the grid overflows.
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
        // Wide tables scroll INSIDE the reader, never enlarge (tables scroll, never enlarge). Cells keep a floor width so a wide grid
        // overflows into the scroll view instead of crushing. The scroll
        // view bleeds to the screen edges (negative gutter padding, content
        // padding restored inside) and a trailing gradient hints at more.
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
        // reader presentation keeps the calm type; the open-original action appears only
        // once the extractor supplies an embed target URL through
        // `onOpenOriginal` — no seam today.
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

    /// Pull quote under the read-twice policy: the quote visual (brand rule,
    /// ink type), washed like a blockquote. Same shape as `quoteBody` minus
    /// its own branch, so the two quote kinds cannot drift apart in feel.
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

    // MARK: - Table rows

    /// Spoken label for the grey placeholder. The alt text when the element
    /// carried one, else the generic marker. The caption well below still
    /// reads the block text; this only names the box to accessibility.
    ///
    /// Public for the unit tests: the alt-to-label contract is the whole
    /// placeholder naming rule until the reader presentation revamp.
    public var accessibleImageLabel: String {
        guard let alt = block.alt, !alt.isEmpty else { return "Image" }
        return alt
    }

    /// Splits table text into rows and cells. Child blocks are rows when
    /// present; otherwise non-empty lines are rows. Cells split on tabs,
    /// then on markdown pipes, then stay whole.
    ///
    /// Public for the unit tests: grid parsing is render logic, and the
    /// extractor's comma-joined fallback must keep working through it.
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

/// Marker drawn in the gutter beside one list item, or nil for every other
/// kind. Ordered items number from the stored one-based `ordinal`; unordered
/// items draw a bullet. Voice speaks the ordinal and stays silent for the
/// bullet, so the marker is visual only.
public func listMarker(for block: Block) -> String? {
    guard block.kind == .list else { return nil }
    if let ordinal = block.ordinal { return "\(ordinal)." }
    return "•"
}

/// A skip shell: transparent ghost indent, not a box. One solid 2 pt hairline
/// on the leading edge, content 16 pt in, and a 20 pt stroked mute badge
/// sitting on the hairline that carries the skip — so the text stays clean
/// with no uppercase chip. The `label` names the skip to accessibility.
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
