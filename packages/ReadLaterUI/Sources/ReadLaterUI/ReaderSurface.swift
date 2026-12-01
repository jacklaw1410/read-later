import Foundation
import ReadLaterCore

/// How one word is drawn. Four states, and the combination of two of them.
///
/// - `current`: the word the voice is saying, amber.
/// - `paused`: the word where playback stopped, grey-amber with a ring. Never
///   only a colour change: a paused wash must survive a screenshot in greyscale.
/// - `selected`: the word the reader tapped, blue.
/// - `coincide`: tapped and currently spoken, blue fill with an amber ring.
public enum WordEmphasis: Sendable, Hashable {
    case none
    case current
    case paused
    case selected
    case coincide

    public var isMarked: Bool { self != .none }
}




// MARK: - Block presentation

public extension BlockKind {
    /// The label on a reduced-ink block. Nil when the block speaks.
    /// Sentence case, never shouted: the reader presentation revamp retired the all-caps
    /// chip, so this string doubles as the shell's accessibility label —
    /// the mute badge on the hairline carries the skip visually.
    var skipChipLabel: String? {
        switch self {
        case .heading: return nil
        case .code: return "Code block · skipped by audio"
        case .table: return "Table · skipped by audio"
        case .image: return "Image · skipped by audio"
        case .figure: return "Image · skipped by audio"
        // Spec §12 names the shell FORMULA, not MATH.
        case .math: return "Formula · skipped by audio"
        case .embed: return "Embed · skipped by audio"
        case .pullQuote: return "Pull quote · skipped by audio"
        case .aside: return "Aside · skipped by audio"
        case .nav: return "Navigation · skipped by audio"
        case .footnoteBody: return "Note · not read aloud"
        case .footnoteMarker: return nil
        case .prose, .quote, .list, .cjk: return "Skipped by audio"
        }
    }
}

public extension Block {
    /// A block is skipped when it has no utterances. That is the same
    /// test the voice uses, so the ink and the audio cannot disagree.
    /// Pull quotes resolve under the policy: read-twice speaks where the
    /// block stands, never-spoken keeps the skip shell.
    var isSkippedByAudio: Bool {
        isSkippedByAudio(policy: .default)
    }

    func isSkippedByAudio(policy: PullQuotePolicy) -> Bool {
        resolvedSpokenSentences(policy: policy).isEmpty && kind != .footnoteMarker && kind != .footnoteBody
    }

    /// Notes render below the body, never inline.
    var isNote: Bool { kind == .footnoteBody }
}

// MARK: - Reading order with notes removed

public extension Document {
    /// Blocks that appear in the scrolling body, in order. Notes are lifted
    /// out because the reader shows them in a section at the end.
    var bodyBlocks: [Block] {
        readingOrder.filter { !$0.isNote }
    }

    var noteBlocks: [Block] {
        readingOrder.filter { $0.isNote }
    }

    /// Word count the voice will speak. Used by the reader subhead.
    /// Pull-quote words count under the read-twice default, matching the
    /// wash; pass `.neverSpoken` for the veto path.
    var spokenWordCount: Int {
        spokenWordCount(policy: .default)
    }

    func spokenWordCount(policy: PullQuotePolicy) -> Int {
        effectiveBlocks(readingOrder, policy: policy).reduce(0) { total, block in
            total + block.spoken.reduce(0) { $0 + SpokenWordNumbering.wordRanges(in: $1.text, base: 0).count }
        }
    }

    /// Number of reduced-ink blocks, excluding notes and markers.
    var skippedRegionCount: Int {
        skippedRegionCount(policy: .default)
    }

    func skippedRegionCount(policy: PullQuotePolicy) -> Int {
        // Count top-level body blocks only: a table's row and cell children
        // are one visual region, not one skipped region each. A caption
        // table still counts as skipped by audio even though its caption
        // speaks (`spec/inline-content-rules.md` §4: M counts tables).
        let audioSkipped: Set<BlockKind> = [.code, .table, .image, .figure, .math, .embed, .nav]
        return effectiveBlocks(plan.blocks, policy: policy).filter { block in
            guard block.kind != .footnoteMarker, block.kind != .footnoteBody else { return false }
            if audioSkipped.contains(block.kind) { return true }
            return block.spoken.isEmpty
        }.count
    }
}

// MARK: - reader presentation figure and table helpers (prototype V4, shell L)

/// Accessibility label for a tappable figure placeholder. Names the enlarge
/// action and the alt text, so the zoom affordance survives VoiceOver.
public func figureEnlargeLabel(alt: String?) -> String {
    guard let alt, !alt.isEmpty else { return "Enlarge image" }
    return "Enlarge image: \(alt)"
}

/// Fixed height of the figure enlarge dialog: the viewport's 88%, capped
/// at 700 pt. Pure so the unit tests pin the prototype's `min(88vh,700px)`.
public func figureDialogHeight(viewportHeight: CGFloat) -> CGFloat {
    min(viewportHeight * 0.88, 700)
}

/// True when a table grid is wider than its viewport, so the trailing-edge
/// scroll hint shows. One point of tolerance for rounding.
public func tableContentOverflows(contentWidth: CGFloat, viewportWidth: CGFloat) -> Bool {
    contentWidth > viewportWidth + 1
}

// MARK: - Reader metrics

/// What each block does while reading, and the counts the reader shows, for one
/// document. Computed once when the document opens. The owner of the document
/// builds it and passes it to `ReaderView`, so a view body re-run (a wash tick,
/// a scroll) reads these instead of recomputing them.
public struct BlockRoles: Sendable {
    /// Body blocks the reader lays out, without footnote markers.
    public let readableBlocks: [Block]
    /// Note bodies, in reading order. Paired with markers by order.
    public let noteBlocks: [Block]
    /// Body block ID to the marker attached to it. A block with no marker is absent.
    public let footnotes: [Int: FootnoteAttachment]
    public let spokenWordCount: Int
    public let skippedRegionCount: Int

    public init(document: Document, policy: PullQuotePolicy = .default) {
        let body = document.bodyBlocks
        let notes = document.noteBlocks
        var attachments: [Int: FootnoteAttachment] = [:]
        var markerIndex = 0
        for position in body.indices {
            guard body[position].kind == .footnoteMarker else { continue }
            defer { markerIndex += 1 }
            guard markerIndex < notes.count, position > 0 else { continue }
            let preceding = body[position - 1]
            guard preceding.kind != .footnoteMarker else { continue }
            attachments[preceding.id] = FootnoteAttachment(
                marker: body[position].text,
                noteIndex: markerIndex
            )
        }
        self.readableBlocks = body.filter { $0.kind != .footnoteMarker }
        self.noteBlocks = notes
        self.footnotes = attachments
        self.spokenWordCount = document.spokenWordCount(policy: policy)
        self.skippedRegionCount = document.skippedRegionCount(policy: policy)
    }
}

// MARK: - Reader seed

/// What a reader session starts from for one document: the spoken word order,
/// the block roles, and the word to start at. Built once per open, from the
/// stored plan and the saved word index.
public struct ReaderSeed: Sendable {
    public let document: Document
    public let spoken: SpokenWordNumbering
    public let blockRoles: BlockRoles
    /// Pull-quote voice policy for this open (read-twice default).
    public let pullQuotePolicy: PullQuotePolicy
    /// Word to start at, clamped to the spoken words. Nil when there is no
    /// saved place or no spoken word, so the wash stays empty.
    public let startWord: Int?
    /// The entry this document belongs to: canonical URL for a link, or
    /// `paste:<content_hash>` for pasted text. Empty when no entry was
    /// stored. The finished write needs it, so the seed carries identity.
    public let entryKey: String
    /// The human finished flag read from the entry at open. Seeded here with
    /// the key, so a session starts from one row, not two sources.
    public let markedDone: Bool

    public init(
        document: Document,
        savedWordIndex: Int?,
        entryKey: String = "",
        markedDone: Bool = false,
        pullQuotePolicy: PullQuotePolicy = .default
    ) {
        let spoken = effectiveSpokenWordNumbering(plan: document.plan, policy: pullQuotePolicy)
        self.document = document
        self.spoken = spoken
        self.blockRoles = BlockRoles(document: document, policy: pullQuotePolicy)
        self.entryKey = entryKey
        self.markedDone = markedDone
        self.pullQuotePolicy = pullQuotePolicy
        if let saved = savedWordIndex, spoken.totalWords > 0 {
            self.startWord = min(max(saved, 0), spoken.totalWords - 1)
        } else {
            self.startWord = nil
        }
    }
}
