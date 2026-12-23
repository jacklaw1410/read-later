import Foundation

public struct WordSlot: Sendable, Hashable {
    public var index: Int
    public var blockID: Int
    public var utteranceIndex: Int
    public var range: NSRange
    public var text: String

    public init(index: Int, blockID: Int, utteranceIndex: Int, range: NSRange, text: String) {
        self.index = index
        self.blockID = blockID
        self.utteranceIndex = utteranceIndex
        self.range = range
        self.text = text
    }
}

public struct SpokenWordNumbering: Sendable {
    public let words: [WordSlot]
    public let byBlock: [Int: [WordSlot]]
    public let utteranceCount: Int
    public let firstWordOfUtterance: [Int]

    public var totalWords: Int { words.count }

    public static let empty = SpokenWordNumbering(words: [], byBlock: [:], utteranceCount: 0, firstWordOfUtterance: [])

    private init(words: [WordSlot], byBlock: [Int: [WordSlot]], utteranceCount: Int, firstWordOfUtterance: [Int]) {
        self.words = words
        self.byBlock = byBlock
        self.utteranceCount = utteranceCount
        self.firstWordOfUtterance = firstWordOfUtterance
    }

    public init(blocks: [Block]) {
        var words: [WordSlot] = []
        var byBlock: [Int: [WordSlot]] = [:]
        var firstWordOfUtterance: [Int] = []
        var utteranceIndex = 0

        for block in Self.flatten(blocks) {
            guard !block.spoken.isEmpty else { continue }
            let nsText = block.text as NSString
            var blockWords: [WordSlot] = []

            for sentence in block.spoken {
                firstWordOfUtterance.append(words.count)
                let base = Self.utf16Offset(ofCharacterOffset: sentence.offset, in: block.text)
                for range in Self.wordRanges(in: sentence.text, base: base) {
                    guard NSMaxRange(range) <= nsText.length else { continue }
                    let text = nsText.substring(with: range)
                    let slot = WordSlot(
                        index: words.count,
                        blockID: block.id,
                        utteranceIndex: utteranceIndex,
                        range: range,
                        text: text
                    )
                    words.append(slot)
                    blockWords.append(slot)
                }
                utteranceIndex += 1
            }

            if !blockWords.isEmpty {
                byBlock[block.id] = blockWords
            }
        }

        self.words = words
        self.byBlock = byBlock
        self.utteranceCount = utteranceIndex
        self.firstWordOfUtterance = firstWordOfUtterance
    }

    public init(plan: BlockPlan) {
        self.init(blocks: plan.blocks)
    }

    public func word(at index: Int) -> WordSlot? {
        guard index >= 0, index < words.count else { return nil }
        return words[index]
    }

    public func utteranceIndex(forWord index: Int) -> Int {
        guard !firstWordOfUtterance.isEmpty else { return 0 }
        let clamped = min(max(index, 0), words.count - 1)
        var low = 0
        var high = firstWordOfUtterance.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if firstWordOfUtterance[mid] <= clamped {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    public func word(inBlock blockID: Int, atUTF16Index index: Int) -> WordSlot? {
        guard let slots = byBlock[blockID] else { return nil }
        for slot in slots where index >= slot.range.location && index < NSMaxRange(slot.range) {
            return slot
        }
        return nil
    }

    public func wordIndex(utteranceIndex: Int, blockRange: NSRange) -> Int? {
        guard utteranceIndex >= 0, utteranceIndex < firstWordOfUtterance.count else { return nil }
        var i = firstWordOfUtterance[utteranceIndex]
        while i < words.count, words[i].utteranceIndex == utteranceIndex {
            if words[i].range == blockRange { return i }
            i += 1
        }
        return nil
    }

    public func crossesSkippedBlock(from: Int, to: Int, blocks: [Block]) -> Bool {
        let order = Self.flatten(blocks)
        guard let a = word(at: from), let b = word(at: to), a.blockID != b.blockID else { return false }
        guard let start = order.firstIndex(where: { $0.id == a.blockID }),
              let end = order.firstIndex(where: { $0.id == b.blockID }),
              start < end
        else { return false }
        return order[(start + 1) ..< end].contains { $0.spoken.isEmpty }
    }

    public static func wordRanges(in text: String, base: Int) -> [NSRange] {
        let ns = text as NSString
        var out: [NSRange] = []
        var i = 0
        let length = ns.length
        while i < length {
            var isSpace = false
            if let scalar = Unicode.Scalar(ns.character(at: i)) {
                isSpace = CharacterSet.whitespacesAndNewlines.contains(scalar)
            }
            if isSpace {
                i += 1
                continue
            }
            var j = i
            while j < length {
                var space = false
                if let scalar = Unicode.Scalar(ns.character(at: j)) {
                    space = CharacterSet.whitespacesAndNewlines.contains(scalar)
                }
                if space { break }
                j += 1
            }
            out.append(NSRange(location: base + i, length: j - i))
            i = j
        }
        return out
    }

    static func utf16Offset(ofCharacterOffset offset: Int, in text: String) -> Int {
        guard offset > 0 else { return 0 }
        guard let stringIndex = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) else {
            return text.utf16.count
        }
        return text.utf16.distance(from: text.utf16.startIndex, to: stringIndex.samePosition(in: text.utf16) ?? text.utf16.endIndex)
    }

    public static func flatten(_ blocks: [Block]) -> [Block] {
        blocks.flatMap { block -> [Block] in [block] + flatten(block.children) }
    }
}

public enum Pace {
    public static let referenceWordsPerMinute = 140
    public static let millisecondsPerWord = 429

    public static let steps: [Float] = [0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.1, 1.2, 1.3, 1.4, 1.5]
    public static let reference: Float = 1

    public static func secondsRemaining(wordsLeft: Int, speed: Float) -> Int {
        guard wordsLeft > 0, speed > 0 else { return 0 }
        let ms = Double(wordsLeft) * Double(millisecondsPerWord) / Double(speed)
        return Int((ms / 1000).rounded(.up))
    }

    public static func speedLabel(_ speed: Float) -> String {
        let text = String(format: "%g", speed)
        return "\(text)×"
    }

    public static func next(after speed: Float) -> Float {
        guard let i = steps.firstIndex(of: speed) else { return reference }
        return steps[(i + 1) % steps.count]
    }
}

public func clockLabel(seconds: Int) -> String {
    let clamped = max(0, seconds)
    return String(format: "%02d:%02d", clamped / 60, clamped % 60)
}
