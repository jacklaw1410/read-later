import ReadLaterCore
import SwiftUI

/// Renders one block. Spoken prose-family blocks wash; every other kind
/// renders the skip shell. Words in skipped text stay tappable for lookup
/// but carry no `WordSlot`, so the caller passes nil and the raw word.
public struct BlockView: View {
    private let block: ReadLaterCore.Block
    private let wash: WashState
    private let playback: PlaybackState
    private let selectedWordIndex: Int?
    private let spoken: SpokenWordNumbering
    private let footnote: FootnoteAttachment?
    private let followsWash: Bool
    private let onTapWord: (Int, WordSlot?, String) -> Void
    private let onTapNote: (Int) -> Void
    /// Opens the embed's original page. Nil until the caller supplies an
    /// opener: the shell then stays inert calm type. The caller passes a
    /// closure only when the block carries an `embedURL`, so the button
    /// never shows for a shell with nowhere to go.
    private let onOpenOriginal: (() -> Void)?
    /// Pull-quote voice policy. `.readTwice` renders the quote visual with
    /// the wash; `.neverSpoken` keeps the skip shell. One-line owner veto.
    private let pullQuotePolicy: PullQuotePolicy

    public init(
        block: ReadLaterCore.Block,
        wash: WashState,
        playback: PlaybackState,
        selectedWordIndex: Int? = nil,
        spoken: SpokenWordNumbering,
        footnote: FootnoteAttachment? = nil,
        followsWash: Bool = false,
        pullQuotePolicy: PullQuotePolicy = .default,
        onTapWord: @escaping (Int, WordSlot?, String) -> Void,
        onTapNote: @escaping (Int) -> Void,
        onOpenOriginal: (() -> Void)? = nil
    ) {
        self.block = block
        self.wash = wash
        self.playback = playback
        self.selectedWordIndex = selectedWordIndex
        self.spoken = spoken
        self.footnote = footnote
        self.followsWash = followsWash
        self.pullQuotePolicy = pullQuotePolicy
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
            SkipShell(label: BlockKind.table.skipChipLabel) { tableBody }
        case .figure, .image:
            SkipShell(label: BlockKind.figure.skipChipLabel) { figureBody }
        case .math:
            SkipShell(label: BlockKind.math.skipChipLabel) { mathBody }
        case .embed:
            SkipShell(label: BlockKind.embed.skipChipLabel) { embedBody }
        case .pullQuote:
            if block.resolvedSpokenSentences(policy: pullQuotePolicy).isEmpty {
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
        case .prose, .list, .aside, .cjk:
            if block.isSkippedByAudio {
                SkipShell(label: block.kind.skipChipLabel) { skippedProseBody }
            } else {
                proseBody
            }
        }
    }

    // MARK: - Spoken bodies

    private var spokenSlots: [WordSlot] {
        spoken.byBlock[block.id] ?? []
    }

    private func tap(_ slot: WordSlot?, _ word: String) {
        onTapWord(block.id, slot, word)
    }

    private var proseBody: some View {
        WashableText(
            text: block.text,
            slots: spokenSlots,
            wash: wash,
            playback: playback,
            selectedWordIndex: selectedWordIndex,
            marker: footnote?.marker,
            followsWash: followsWash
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
            wash: wash,
            playback: playback,
            selectedWordIndex: selectedWordIndex,
            style: .heading,
            marker: footnote?.marker,
            followsWash: followsWash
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
                wash: wash,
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
        WashableText(text: block.text, slots: [], wash: WashState(), playback: PlaybackState(), tone: .skip) { _, word in
            tap(nil, word)
        }
    }

    private var codeBody: some View {
        // Wrapped, not horizontally scrolled. A scroll view with hidden
        // indicators hides code with no cue that more exists, and the reader
        // is on a 430 pt window. Line breaks inside a string are visible; a
        // line that is silently cut is not.
        //
        // Q21 session input: the label order (figcaption, then aria-label,
        // then language class like "language-python" → "Python code", else
        // the fallback "code block") is extractor business — no `Block`
        // field carries the caption source today.
        Text(block.text)
            .font(Theme.code())
            .foregroundStyle(Theme.skipInk)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tableBody: some View {
        // The caption ships inside the table text (slice invariant), so the
        // grid would repeat it. `tableDisplay` prefers the `caption` field
        // and drops the duplicate row; the caption renders once above the
        // grid, washed when spoken (caption sentences carry slots), tappable
        // for lookup either way. Figure captions keep the same contract in
        // `figureBody`.
        let display = tableDisplay(caption: block.caption, rows: tableRows())
        return VStack(alignment: .leading, spacing: 8) {
            if let caption = display.caption {
                WashableText(
                    text: caption,
                    slots: spokenSlots,
                    wash: wash,
                    style: .small,
                    tone: spokenSlots.isEmpty ? .skip : .ink
                ) { slot, word in
                    tap(slot, word)
                }
            }
            if !display.rows.isEmpty {
                gridBody(rows: display.rows)
            }
        }
    }

    private func gridBody(rows: [[String]]) -> some View {
        // Wide tables scroll INSIDE the shell, never the reader (§6, Q21:
        // tables scroll, never enlarge). Cells keep a floor width so a wide
        // grid overflows into the scroll view instead of crushing.
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    HStack(spacing: 0) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            WashableText(text: cell, slots: [], wash: WashState(), playback: PlaybackState(), style: .small, tone: .skip) { _, word in
                                tap(nil, word)
                            }
                            .frame(minWidth: 88, alignment: .leading)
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
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .background(rowIndex == 0 ? Theme.chipSurface : Color.clear)
                    .fontWeight(rowIndex == 0 ? .bold : .regular)
                    if rowIndex < rows.count - 1 {
                        Divider()
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var figureBody: some View {
        FigureImageView(
            imageURL: block.imageURL,
            alt: block.alt,
            caption: block.text
        ) { word in
            tap(nil, word)
        }
    }

    private var mathBody: some View {
        Text(block.text)
            .font(Theme.body())
            .foregroundStyle(Theme.skipInk)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    private var embedBody: some View {
        // Q21 keeps the calm type; the shell revamp is a design session.
        // The open-original action appears only once the extractor supplies
        // an embed target URL through `onOpenOriginal` — no seam today.
        VStack(spacing: 8) {
            Text("\(block.text) · audio skips")
                .font(Theme.caption())
                .foregroundStyle(Theme.skipInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, onOpenOriginal == nil ? 14 : 4)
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
                .fill(Theme.skipBorder)
                .frame(width: ReaderMetrics.quoteBorder)
            Text(block.text)
                .font(.system(size: 16, weight: .regular, design: .serif).italic())
                .foregroundStyle(Theme.skipInk)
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
                wash: wash,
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
    /// placeholder naming rule until the Q21 visual revamp.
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

/// Reduced-ink shell for a block the audio skips. Never plain grey and never
/// alpha-only: it keeps its own surface, border and chip.
struct SkipShell<Content: View>: View {
    var label: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let label {
                SkipChip(text: label)
            }
            content()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.skipSurface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.skipBorder, lineWidth: 1))
    }
}

struct SkipChip: View {
    var text: String

    var body: some View {
        Text(text.uppercased())
            .font(Theme.chip())
            .tracking(Theme.chipTracking)
            .foregroundStyle(Theme.chipInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Theme.chipSurface)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Theme.chipBorder, lineWidth: 1))
    }
}
