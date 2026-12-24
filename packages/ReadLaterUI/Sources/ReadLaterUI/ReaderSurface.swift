import Foundation
import ReadLaterCore

public enum WordEmphasis: Sendable, Hashable {
    case none
    case current
    case paused
    case selected
    case coincide

    public var isMarked: Bool { self != .none }
}

public extension BlockKind {
    var skipChipLabel: String? {
        switch self {
        case .heading: return nil
        case .code: return "Code block · skipped by audio"
        case .table: return "Table · skipped by audio"
        case .image: return "Image · skipped by audio"
        case .figure: return "Image · skipped by audio"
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
    var isSkippedByAudio: Bool {
        resolvedSpokenSentences.isEmpty && kind != .footnoteMarker && kind != .footnoteBody
    }

    var isNote: Bool { kind == .footnoteBody }

    var isTrackingPixel: Bool {
        ArticleImageFilter.isTrackingPixel(url: imageURL, alt: alt, pixelHint: pixelHint)
    }
}

public extension Document {
    var bodyBlocks: [Block] {
        readingOrder.filter { !$0.isNote }
    }

    var noteBlocks: [Block] {
        readingOrder.filter { $0.isNote }
    }

    var spokenWordCount: Int {
        effectiveBlocks(readingOrder).reduce(0) { total, block in
            total + block.spoken.reduce(0) { $0 + SpokenWordNumbering.wordRanges(in: $1.text, base: 0).count }
        }
    }

    var skippedRegionCount: Int {
        let audioSkipped: Set<BlockKind> = [.code, .table, .image, .figure, .math, .embed, .nav]
        return effectiveBlocks(plan.blocks).filter { block in
            guard block.kind != .footnoteMarker, block.kind != .footnoteBody else { return false }
            if audioSkipped.contains(block.kind) { return true }
            return block.spoken.isEmpty
        }.count
    }
}

public func figureEnlargeLabel(alt: String?) -> String {
    guard let alt, !alt.isEmpty else { return "Enlarge image" }
    return "Enlarge image: \(alt)"
}

public func figureDialogHeight(viewportHeight: CGFloat) -> CGFloat {
    min(viewportHeight * 0.88, 700)
}

public func tableContentOverflows(contentWidth: CGFloat, viewportWidth: CGFloat) -> Bool {
    contentWidth > viewportWidth + 1
}

public struct BlockRoles: Sendable {
    public let readableBlocks: [Block]
    public let noteBlocks: [Block]
    public let footnotes: [Int: FootnoteAttachment]
    public let spokenWordCount: Int
    public let skippedRegionCount: Int

    public init(document: Document) {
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
        self.spokenWordCount = document.spokenWordCount
        self.skippedRegionCount = document.skippedRegionCount
    }
}

public struct ReaderSeed: Sendable {
    public let document: Document
    public let spoken: SpokenWordNumbering
    public let blockRoles: BlockRoles
    public let startWord: Int?
    public let entryKey: String
    public let markedDone: Bool

    public init(
        document: Document,
        savedWordIndex: Int?,
        entryKey: String = "",
        markedDone: Bool = false
    ) {
        let spoken = effectiveSpokenWordNumbering(plan: document.plan)
        self.document = document
        self.spoken = spoken
        self.blockRoles = BlockRoles(document: document)
        self.entryKey = entryKey
        self.markedDone = markedDone
        if let saved = savedWordIndex, spoken.totalWords > 0 {
            self.startWord = min(max(saved, 0), spoken.totalWords - 1)
        } else {
            self.startWord = nil
        }
    }
}
