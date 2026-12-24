import Foundation

public struct SpokenWordRange: Sendable, Hashable {
    public var range: NSRange
    public var utteranceIndex: Int
    public var sentenceOffset: Int

    public init(range: NSRange, utteranceIndex: Int, sentenceOffset: Int) {
        self.range = range
        self.utteranceIndex = utteranceIndex
        self.sentenceOffset = sentenceOffset
    }
}

public enum SpeechState: Sendable, Equatable {
    case idle
    case warming
    case speaking
    case paused
    case finished
}

@MainActor
public protocol SpeechController: AnyObject {
    var state: SpeechState { get }
    var onWord: ((SpokenWordRange) -> Void)? { get set }
    var onStateChange: ((SpeechState) -> Void)? { get set }

    func warmUp()

    func speak(sentences: [(blockID: Int, sentence: Sentence)], prefetch: Int)

    func pause()
    func holdAtWord()
    func resume()
    func stop()

    var canRestart: Bool { get }

    @discardableResult
    func restart(fromWord index: Int) -> Bool
    @discardableResult
    func restart(fromUtterance index: Int) -> Bool

    var hasLiveUtterances: Bool { get }

    var rate: Float { get set }
}

public extension SpeechController {
    func speak(sentences: [(blockID: Int, sentence: Sentence)]) {
        speak(sentences: sentences, prefetch: 2)
    }
}

public enum LookupSource: String, Codable, Sendable, CaseIterable {
    case apple = "Apple 譯典通 (built-in)"
    case pack = "English–Chinese pack"
    case cache
    case userOverride = "your entry"
    case none
}

public struct LookupResult: Codable, Sendable, Hashable {
    public var word: String
    public var gloss: String
    public var phonetic: String?
    public var partOfSpeech: String?
    public var source: LookupSource
    public var accentVariant: String?

    public init(
        word: String,
        gloss: String,
        phonetic: String? = nil,
        partOfSpeech: String? = nil,
        source: LookupSource,
        accentVariant: String? = nil
    ) {
        self.word = word
        self.gloss = gloss
        self.phonetic = phonetic
        self.partOfSpeech = partOfSpeech
        self.source = source
        self.accentVariant = accentVariant
    }
}

public enum MissKind: Sendable, Hashable {
    case notInDictionary
    case notAWord
    case noNetwork
}

public enum LookupOutcome: Sendable, Hashable {
    case hit(LookupResult)
    case miss(MissKind)

    public var label: String {
        switch self {
        case .hit: return ""
        case .miss(.notInDictionary): return "Not in dictionary."
        case .miss(.notAWord): return "This doesn't look like a word."
        case .miss(.noNetwork): return "No offline entry for this word."
        }
    }
}

public protocol LookupProvider: Sendable {
    func lookup(_ word: String) async -> LookupOutcome
}

@MainActor
public protocol CapabilityPacks: AnyObject {
    var isInstalled: Bool { get }
    var installedVersion: String? { get }
    var isInstalling: Bool { get }
    var isPaused: Bool { get }
    var failure: String? { get }
    var downloadedBytes: Int { get }
    var totalBytes: Int { get }
    var updateVersion: String? { get }
    var updateSizeBytes: Int? { get }
    var offerDeclined: Bool { get }

    func startInstall()
    func cancelInstall()
    func install() async
    func remove()
    func removePartial()
    func declineOffer()
    func checkForUpdate() async
    func lookup(_ word: String) -> LookupResult?
}

public struct LibraryRow: Sendable, Hashable, Identifiable {
    public var entryKey: String
    public var contentHash: String
    public var title: String
    public var wordIndex: Int
    public var totalWords: Int
    public var finished: Bool
    public var saved: Bool

    public var id: String { entryKey }

    public init(
        entryKey: String, contentHash: String, title: String, wordIndex: Int,
        totalWords: Int, finished: Bool, saved: Bool
    ) {
        self.entryKey = entryKey
        self.contentHash = contentHash
        self.title = title
        self.wordIndex = wordIndex
        self.totalWords = totalWords
        self.finished = finished
        self.saved = saved
    }
}

@MainActor
public protocol LibraryProvider: AnyObject {
    var rows: [LibraryRow] { get }
    var message: String? { get }

    func open(_ row: LibraryRow) async -> Bool
    func setSaved(_ row: LibraryRow, saved: Bool)
    func releaseCopy(_ row: LibraryRow)
    func forget(_ row: LibraryRow)
}

@MainActor
public protocol DiagnosticsExporting: AnyObject {
    var isEnabled: Bool { get }
    var sourcePath: String { get }
    var fileCount: Int { get }
    var pendingCount: Int { get }
    var latestEvents: [String] { get }
    var pullCommand: String { get }

    func stage() throws -> URL
}

public enum WordShape: String, Sendable {
    case word
    case notAWord
}

public enum TokenShape {
    public static func trimmed(_ token: String) -> String {
        var slice = Substring(token)
        while let first = slice.first, !first.isLetter, !first.isNumber {
            slice = slice.dropFirst()
        }
        while let last = slice.last, !last.isLetter, !last.isNumber {
            slice = slice.dropLast()
        }
        return String(slice)
    }

    public static func shape(of token: String) -> WordShape {
        let trimmed = Self.trimmed(token)
        guard !trimmed.isEmpty else { return .notAWord }
        if trimmed.contains("/") || trimmed.contains("\\") { return .notAWord }
        if trimmed.contains("://") || trimmed.contains("@") && trimmed.contains(".") { return .notAWord }
        if trimmed.contains("_") || trimmed.contains("{") || trimmed.contains("}") { return .notAWord }
        if trimmed.contains("(") || trimmed.contains(")") { return .notAWord }
        let letters = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard letters.count >= 1 else { return .notAWord }
        let alphanumerics = trimmed.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "'" || $0 == "-"
        }
        return alphanumerics.count == trimmed.unicodeScalars.count ? .word : .notAWord
    }
}

public protocol Extractor: Sendable {
    func extract(html: String, source: String, httpStatus: Int?) throws -> ExtractionResult
}

public extension Extractor {
    func extract(html: String, source: String) throws -> ExtractionResult {
        try extract(html: html, source: source, httpStatus: nil)
    }
}

public enum WallStatus {
    public static let denied: Set<Int> = [401, 403, 451]
}

public enum SpokenPlanBuilder {
    public static func build(
        blocks: [Block],
        source: String,
        sourceSHA256: String,
        diagnostics: [String: Int]? = nil
    ) -> BlockPlan {
        SpokenPlanEngine.build(blocks: blocks, source: source, sourceSHA256: sourceSHA256, diagnostics: diagnostics)
    }

    public static func sentences(in text: String) -> [Sentence] {
        SpokenPlanEngine.sentences(in: text)
    }

    public static func ordinalPrefix(for block: Block) -> String? {
        SpokenPlanEngine.ordinalPrefix(for: block)
    }

    public static func utteranceText(block: Block, sentence: Sentence) -> String {
        SpokenPlanEngine.utteranceText(block: block, sentence: sentence)
    }

    public static func utteranceText(block: Block, sentence: Sentence, previous: Block?) -> String {
        SpokenPlanEngine.utteranceText(block: block, sentence: sentence, previous: previous)
    }

    public static func definitionPrefix(for block: Block, previous: Block?) -> String? {
        SpokenPlanEngine.definitionPrefix(for: block, previous: previous)
    }
}

public struct InvariantViolation: Sendable, Hashable, CustomStringConvertible {
    public var blockID: Int
    public var sentenceOffset: Int
    public var sentenceLength: Int
    public var expected: String
    public var actual: String

    public init(blockID: Int, sentenceOffset: Int, sentenceLength: Int, expected: String, actual: String) {
        self.blockID = blockID
        self.sentenceOffset = sentenceOffset
        self.sentenceLength = sentenceLength
        self.expected = expected
        self.actual = actual
    }

    public var description: String {
        "block \(blockID) [\(sentenceOffset)..<\(sentenceOffset + sentenceLength)] expected \(expected.debugDescription) got \(actual.debugDescription)"
    }
}

public enum SpokenPlanInvariant {
    public static func violations(in blocks: [Block]) -> [InvariantViolation] {
        SpokenPlanCheck.violations(in: blocks)
    }
}
