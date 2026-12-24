import Foundation

public struct Utterance: Sendable, Hashable {
    public var utteranceIndex: Int
    public var blockID: Int
    public var text: String
    public var firstWordIndex: Int
    public var wordCount: Int

    public init(utteranceIndex: Int, blockID: Int, text: String, firstWordIndex: Int, wordCount: Int) {
        self.utteranceIndex = utteranceIndex
        self.blockID = blockID
        self.text = text
        self.firstWordIndex = firstWordIndex
        self.wordCount = wordCount
    }
}

public struct SpeechQueue: Sendable {
    public let utterances: [Utterance]
    private let index: SpokenWordNumbering
    private let sentenceBases: [Int]
    private let relativeRanges: [[NSRange]]

    public static let prefetch = 2

    public var totalWords: Int { utterances.reduce(0) { $0 + $1.wordCount } }

    public init(index: SpokenWordNumbering, blocks: [Block]) {
        var utterances: [Utterance] = []
        var bases: [Int] = []
        var ranges: [[NSRange]] = []
        var utteranceIndex = 0
        for block in SpokenWordNumbering.flatten(blocks) {
            guard !block.spoken.isEmpty else { continue }
            for sentence in block.spoken {
                let base = SpokenWordNumbering.utf16Offset(ofCharacterOffset: sentence.offset, in: block.text)
                let words = SpokenWordNumbering.wordRanges(in: sentence.text, base: 0)
                let first: Int
                if utteranceIndex < index.firstWordOfUtterance.count {
                    first = index.firstWordOfUtterance[utteranceIndex]
                } else {
                    first = utterances.last.map { $0.firstWordIndex + $0.wordCount } ?? 0
                }
                utterances.append(Utterance(
                    utteranceIndex: utteranceIndex,
                    blockID: block.id,
                    text: sentence.text,
                    firstWordIndex: first,
                    wordCount: words.count
                ))
                bases.append(base)
                ranges.append(words)
                utteranceIndex += 1
            }
        }
        self.utterances = utterances
        self.index = index
        self.sentenceBases = bases
        self.relativeRanges = ranges
    }

    public init(sentences: [(blockID: Int, sentence: Sentence)]) {
        let blocks = Self.regroup(sentences: sentences)
        self.init(index: SpokenWordNumbering(blocks: blocks), blocks: blocks)
    }

    public func utterance(forWord index: Int) -> Utterance? {
        guard index >= 0 else { return nil }
        for utterance in utterances
            where index >= utterance.firstWordIndex
            && index < utterance.firstWordIndex + utterance.wordCount
        {
            return utterance
        }
        return nil
    }

    public func startPosition(forWord index: Int) -> (utterance: Utterance, characterOffset: Int)? {
        guard let utterance = utterance(forWord: index),
              let position = utterances.firstIndex(of: utterance)
        else { return nil }
        let local = index - utterance.firstWordIndex
        guard local >= 0, local < relativeRanges[position].count else { return nil }
        return (utterance, relativeRanges[position][local].location)
    }

    public func wordIndex(reportedRange range: NSRange, in utterance: Utterance) -> Int? {
        guard let position = utterances.firstIndex(of: utterance) else { return nil }
        let length = (utterance.text as NSString).length
        guard range.location >= 0, range.location < length else { return nil }
        var match: Int?
        for (local, word) in relativeRanges[position].enumerated() {
            if range.location >= word.location {
                match = local
            } else {
                break
            }
        }
        guard let local = match else { return nil }
        return utterance.firstWordIndex + local
    }

    public func spokenWordRange(reportedRange range: NSRange, in utterance: Utterance) -> SpokenWordRange? {
        guard let global = wordIndex(reportedRange: range, in: utterance),
              let slot = index.word(at: global),
              let position = utterances.firstIndex(of: utterance)
        else { return nil }
        return SpokenWordRange(
            range: slot.range,
            utteranceIndex: utterance.utteranceIndex,
            sentenceOffset: sentenceBases[position]
        )
    }

    public func slot(at globalIndex: Int) -> WordSlot? {
        index.word(at: globalIndex)
    }

    public func shouldEnqueueNext(afterFinished _: Int, enqueuedAhead: Int) -> Bool {
        enqueuedAhead < Self.prefetch
    }

    private static func regroup(sentences: [(blockID: Int, sentence: Sentence)]) -> [Block] {
        var order: [Int] = []
        var groups: [Int: [Sentence]] = [:]
        for (blockID, sentence) in sentences {
            if groups[blockID] == nil {
                order.append(blockID)
                groups[blockID] = []
            }
            groups[blockID]?.append(sentence)
        }
        return order.map { blockID in
            let spoken = groups[blockID] ?? []
            var text = ""
            var cursor = 0
            for sentence in spoken {
                let gap = max(0, sentence.offset - cursor)
                if gap > 0 {
                    text += String(repeating: " ", count: gap)
                }
                cursor = sentence.offset + sentence.text.count
                text += sentence.text
            }
            return Block(
                id: blockID,
                kind: .prose,
                confidence: 1.0,
                reason: "regrouped speech sentences",
                text: text,
                spoken: spoken
            )
        }
    }
}
