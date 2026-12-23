import Foundation

public enum BlockKind: String, Codable, Sendable, CaseIterable {
    case prose
    case code
    case table
    case figure
    case image
    case math
    case embed
    case quote
    case heading
    case aside
    case nav
    case list
    case cjk
    case pullQuote = "pull-quote"
    case footnoteMarker = "footnote-marker"
    case footnoteBody = "footnote-body"
}

public struct Sentence: Codable, Sendable, Hashable {
    public var offset: Int
    public var length: Int
    public var text: String

    public init(offset: Int, length: Int, text: String) {
        self.offset = max(0, offset)
        self.length = max(0, length)
        self.text = text
    }

    private enum CodingKeys: String, CodingKey {
        case offset, length, text
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        offset = max(0, try c.decodeIfPresent(Int.self, forKey: .offset) ?? 0)
        length = max(0, try c.decodeIfPresent(Int.self, forKey: .length) ?? 0)
        text = try c.decode(String.self, forKey: .text)
    }
}

public struct Block: Codable, Sendable, Identifiable, Hashable {
    public var id: Int
    public var kind: BlockKind
    public var confidence: Double
    public var reason: String
    public var text: String
    public var children: [Block]
    public var spoken: [Sentence]
    public var lowConfidence: Bool
    public var imageURL: String?
    public var alt: String?
    public var marks: [InlineMark]?
    public var urls: [String]?
    public var ordinal: Int?
    public var caption: String?
    public var anchorID: String?
    public var pixelHint: PixelHint?
    public var embedURL: String?

    public init(
        id: Int,
        kind: BlockKind,
        confidence: Double,
        reason: String,
        text: String,
        children: [Block] = [],
        spoken: [Sentence] = [],
        lowConfidence: Bool? = nil,
        imageURL: String? = nil,
        alt: String? = nil,
        marks: [InlineMark]? = nil,
        urls: [String]? = nil,
        ordinal: Int? = nil,
        caption: String? = nil,
        anchorID: String? = nil,
        pixelHint: PixelHint? = nil,
        embedURL: String? = nil
    ) {
        self.id = max(0, id)
        self.kind = kind
        self.confidence = confidence.isNaN ? 0 : min(max(confidence, 0), 1)
        self.reason = reason
        self.text = text
        self.children = children
        self.spoken = spoken
        self.lowConfidence = (lowConfidence ?? (self.confidence < 0.8)) && (self.confidence < 0.8)
        self.imageURL = imageURL
        self.alt = alt
        self.marks = marks
        self.urls = urls
        self.ordinal = ordinal
        self.caption = caption
        self.anchorID = anchorID
        self.pixelHint = pixelHint
        self.embedURL = embedURL
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, confidence, reason, text, children, spoken, lowConfidence
        case imageURL = "image_url"
        case alt, marks, urls, ordinal, caption
        case anchorID = "anchor_id"
        case pixelHint = "pixel_hint"
        case embedURL = "embed_url"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = max(0, try c.decodeIfPresent(Int.self, forKey: .id) ?? 0)
        kind = try c.decode(BlockKind.self, forKey: .kind)
        let rawConfidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0
        confidence = rawConfidence.isNaN ? 0 : min(max(rawConfidence, 0), 1)
        reason = try c.decode(String.self, forKey: .reason)
        text = try c.decode(String.self, forKey: .text)
        children = try c.decodeIfPresent([Block?].self, forKey: .children)?.compactMap { $0 } ?? []
        spoken = try c.decodeIfPresent([Sentence?].self, forKey: .spoken)?.compactMap { $0 } ?? []
        lowConfidence = (try c.decodeIfPresent(Bool.self, forKey: .lowConfidence) ?? (confidence < 0.8)) && (confidence < 0.8)
        imageURL = try c.decodeIfPresent(String.self, forKey: .imageURL)
        alt = try c.decodeIfPresent(String.self, forKey: .alt)
        marks = try c.decodeIfPresent([InlineMark].self, forKey: .marks)
        urls = try c.decodeIfPresent([String].self, forKey: .urls)
        ordinal = try c.decodeIfPresent(Int.self, forKey: .ordinal)
        caption = try c.decodeIfPresent(String.self, forKey: .caption)
        anchorID = try c.decodeIfPresent(String.self, forKey: .anchorID)
        pixelHint = try c.decodeIfPresent(PixelHint.self, forKey: .pixelHint)
        embedURL = try c.decodeIfPresent(String.self, forKey: .embedURL)
    }
}

public struct PixelHint: Codable, Sendable, Hashable {
    public var width: Int?
    public var height: Int?
    public var ariaHidden: Bool?
    public var hidden: Bool?

    public init(width: Int? = nil, height: Int? = nil, ariaHidden: Bool? = nil, hidden: Bool? = nil) {
        self.width = width
        self.height = height
        self.ariaHidden = ariaHidden
        self.hidden = hidden
    }

    private enum CodingKeys: String, CodingKey {
        case width, height
        case ariaHidden = "aria_hidden"
        case hidden
    }
}

public struct InlineMark: Codable, Sendable, Hashable {
    public var kind: MarkKind
    public var offset: Int
    public var length: Int
    public var href: String?
    public var title: String?

    public init(kind: MarkKind, offset: Int, length: Int, href: String? = nil, title: String? = nil) {
        self.kind = kind
        self.offset = offset
        self.length = length
        self.href = href
        self.title = title
    }
}

public enum MarkKind: String, Codable, Sendable, CaseIterable {
    case emphasis
    case strong
    case code
    case sub
    case sup
    case link
    case abbr
}

public struct SkippedBlock: Codable, Sendable, Hashable {
    public var blockID: Int
    public var kind: BlockKind
    public var confidence: Double
    public var reason: String
    public var words: Int

    public init(blockID: Int, kind: BlockKind, confidence: Double, reason: String, words: Int) {
        self.blockID = max(0, blockID)
        self.kind = kind
        self.confidence = confidence.isNaN ? 0 : min(max(confidence, 0), 1)
        self.reason = reason
        self.words = max(0, words)
    }

    private enum CodingKeys: String, CodingKey {
        case blockID = "block_id"
        case kind, confidence, reason, words
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blockID = max(0, try c.decodeIfPresent(Int.self, forKey: .blockID) ?? 0)
        kind = try c.decode(BlockKind.self, forKey: .kind)
        let rawConfidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0
        confidence = rawConfidence.isNaN ? 0 : min(max(rawConfidence, 0), 1)
        reason = try c.decode(String.self, forKey: .reason)
        words = max(0, try c.decodeIfPresent(Int.self, forKey: .words) ?? 0)
    }
}

public struct FootnoteCounts: Sendable, Hashable {
    public var orphanMarkers: Int
    public var orphanBodies: Int
    public var ambiguous: Int

    public init(orphanMarkers: Int = 0, orphanBodies: Int = 0, ambiguous: Int = 0) {
        self.orphanMarkers = orphanMarkers
        self.orphanBodies = orphanBodies
        self.ambiguous = ambiguous
    }

    public var diagnostics: [String: Int] {
        [
            "footnote-orphan-marker": orphanMarkers,
            "footnote-orphan-body": orphanBodies,
            "footnote-ambiguous": ambiguous,
        ]
    }
}

public struct BlockPlan: Codable, Sendable, Hashable {
    public var schemaVersion: Int
    public var extractorVersion: Int
    public var source: String
    public var sourceSHA256: String
    public var sentenceCount: Int
    public var spokenWords: Int
    public var validationFailures: Int
    public var blocks: [Block]
    public var skipped: [SkippedBlock]
    public var diagnostics: [String: Int]?

    public init(
        schemaVersion: Int = 1,
        extractorVersion: Int = 0,
        source: String,
        sourceSHA256: String,
        sentenceCount: Int = 0,
        spokenWords: Int = 0,
        validationFailures: Int = 0,
        blocks: [Block],
        skipped: [SkippedBlock] = [],
        diagnostics: [String: Int]? = nil
    ) {
        self.schemaVersion = min(max(schemaVersion, 1), Self.currentVersion)
        self.extractorVersion = max(0, extractorVersion)
        self.source = source
        self.sourceSHA256 = sourceSHA256
        self.sentenceCount = max(0, sentenceCount)
        self.spokenWords = max(0, spokenWords)
        self.validationFailures = max(0, validationFailures)
        self.blocks = blocks
        self.skipped = skipped
        self.diagnostics = diagnostics
    }

    public static let currentVersion = 1

    public static let currentExtractorVersion = 1

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaFromNew = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
        let schemaFromLegacy = try container.decodeIfPresent(Int.self, forKey: .version)
        schemaVersion = schemaFromNew ?? schemaFromLegacy ?? 1
        let schemaKey: CodingKeys = schemaFromNew != nil ? .schemaVersion : .version
        extractorVersion = max(0, try container.decodeIfPresent(Int.self, forKey: .extractorVersion) ?? 0)
        guard schemaVersion >= 1 else {
            throw DecodingError.dataCorruptedError(
                forKey: schemaKey, in: container,
                debugDescription: "plan schema version \(schemaVersion) is older than supported version 1")
        }
        guard schemaVersion <= Self.currentVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: schemaKey, in: container,
                debugDescription: "plan schema version \(schemaVersion) is newer than supported version \(Self.currentVersion)")
        }
        source = try container.decode(String.self, forKey: .source)
        sourceSHA256 = try container.decode(String.self, forKey: .sourceSHA256)
        sentenceCount = max(0, try container.decodeIfPresent(Int.self, forKey: .sentenceCount) ?? 0)
        spokenWords = max(0, try container.decodeIfPresent(Int.self, forKey: .spokenWords) ?? 0)
        validationFailures = max(0, try container.decodeIfPresent(Int.self, forKey: .validationFailures) ?? 0)
        blocks = try container.decodeIfPresent([Block?].self, forKey: .blocks)?.compactMap { $0 } ?? []
        skipped = try container.decodeIfPresent([SkippedBlock?].self, forKey: .skipped)?.compactMap { $0 } ?? []
        diagnostics = try container.decodeIfPresent([String: Int].self, forKey: .diagnostics)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case version, source
        case extractorVersion = "extractor_version"
        case sourceSHA256 = "source_sha256"
        case sentenceCount = "sentence_count"
        case spokenWords = "spoken_words"
        case validationFailures = "validation_failures"
        case blocks, skipped, diagnostics
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(schemaVersion, forKey: .version)
        try container.encode(extractorVersion, forKey: .extractorVersion)
        try container.encode(source, forKey: .source)
        try container.encode(sourceSHA256, forKey: .sourceSHA256)
        try container.encode(sentenceCount, forKey: .sentenceCount)
        try container.encode(spokenWords, forKey: .spokenWords)
        try container.encode(validationFailures, forKey: .validationFailures)
        try container.encode(blocks, forKey: .blocks)
        try container.encode(skipped, forKey: .skipped)
        try container.encodeIfPresent(diagnostics, forKey: .diagnostics)
    }
}

public enum PageClass: String, Codable, Sendable, CaseIterable {
    case usable
    case walled
    case unrendered
    case notAnArticle = "not-an-article"
    case failed
}

public struct ExtractionResult: Sendable {
    public var pageClass: PageClass
    public var blocks: [Block]
    public var reason: String
    public var title: String
    public var footnoteCounts: FootnoteCounts
    public var titleRepeatDrops: Int

    public init(pageClass: PageClass, blocks: [Block] = [], reason: String, title: String = "", footnoteCounts: FootnoteCounts = FootnoteCounts(), titleRepeatDrops: Int = 0) {
        self.pageClass = pageClass
        self.blocks = blocks
        self.reason = reason
        self.title = title
        self.footnoteCounts = footnoteCounts
        self.titleRepeatDrops = titleRepeatDrops
    }

    public var diagnostics: [String: Int] {
        var counts = footnoteCounts.diagnostics
        counts["title-repeat-drop"] = titleRepeatDrops
        return counts
    }

    public var isUsable: Bool { pageClass == .usable }
}

public enum ExtractionError: Error, Sendable, Equatable {
    case badURL
    case emptyDocument
    case notAnArticle(reason: String)
    case walled(reason: String)
    case unrendered(reason: String)
}

public struct Document: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var url: URL?
    public var originalURL: URL?
    public var title: String
    public var plan: BlockPlan
    public var addedAt: Date

    public init(id: UUID = UUID(), url: URL?, originalURL: URL? = nil, title: String, plan: BlockPlan, addedAt: Date = .now) {
        self.id = id
        self.url = url
        self.originalURL = originalURL
        self.title = title
        self.plan = plan
        self.addedAt = addedAt
    }

    public var readingOrder: [Block] {
        plan.blocks.flatMap { block -> [Block] in [block] + flatten(block.children) }
    }

    private func flatten(_ blocks: [Block]) -> [Block] {
        blocks.flatMap { [$0] + flatten($0.children) }
    }

    public var spokenSentences: [(blockID: Int, sentence: Sentence)] {
        readingOrder.flatMap { block in block.spoken.map { (block.id, $0) } }
    }
}

public struct Phrase: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var word: String
    public var gloss: String
    public var source: String
    public var createdAt: Date

    public init(id: UUID = UUID(), word: String, gloss: String, source: String, createdAt: Date = .now) {
        self.id = id
        self.word = word
        self.gloss = gloss
        self.source = source
        self.createdAt = createdAt
    }
}

public struct SyncOplogEntry: Codable, Sendable, Hashable {
    public var seq: Int64
    public var device: String
    public var at: Date
    public var op: String
    public var payload: String

    public init(seq: Int64, device: String, at: Date, op: String, payload: String) {
        self.seq = seq
        self.device = device
        self.at = at
        self.op = op
        self.payload = payload
    }
}
