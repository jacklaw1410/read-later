#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import ReadLaterCore

struct SentenceAnchor: Equatable {
    var hash: String
    var head: String

    static let none = SentenceAnchor(hash: "", head: "")
}

enum AnchorResolver {
    static let rewriteThreshold = 0.25
    static let minHeadWords = 3

    static let headWords = 5
    static let headWindow = 12

    private static func field(old: ReadingPosition, newPlan: BlockPlan)
        -> (newTotal: Int, candidates: [(words: [String], firstWord: Int)], hits: [(words: [String], firstWord: Int)])?
    {
        let index = SpokenWordNumbering(plan: newPlan)
        let newTotal = index.totalWords
        guard newTotal > 0, old.totalWords > 0 else { return nil }
        let sentences = plannedSentences(newPlan)
        #if DEBUG
        if sentences.count != index.firstWordOfUtterance.count {
            assertionFailure("sentences (\(sentences.count)) vs index (\(index.firstWordOfUtterance.count))")
        }
        #endif
        guard sentences.count == index.firstWordOfUtterance.count else { return nil }
        let candidates = zip(sentences, index.firstWordOfUtterance).map { sentence, firstWord in
            (words: normalizedWords(sentence.text), firstWord: firstWord)
        }
        let hits = old.anchorHash.isEmpty ? [] : candidates.filter { anchor(words: $0.words).hash == old.anchorHash }
        return (newTotal, candidates, hits)
    }

    static func resolveDetailed(old: ReadingPosition, newPlan: BlockPlan)
        -> (start: Int, rewrote: Bool, exactHits: Int?, total: Int, hitSpan: Range<Int>?)
    {
        guard let (newTotal, candidates, hits) = field(old: old, newPlan: newPlan) else {
            return (0, false, nil, 0, nil)
        }
        if hits.count == 1 {
            let hitStart = hits[0].firstWord
            let after = candidates.first(where: { $0.firstWord > hitStart })?.firstWord ?? newTotal
            return (hitStart, false, 1, newTotal, hitStart..<max(after, hitStart))
        }

        let ratio = min(max(Double(max(old.wordIndex, 0)) / Double(old.totalWords), 0), 1)
        let proportional = Int(ratio * Double(newTotal))
        let clampedProportional = min(max(proportional, 0), newTotal - 1)

        if let nearest = hits.min(by: {
            abs($0.firstWord - clampedProportional) < abs($1.firstWord - clampedProportional)
        }) {
            return (nearest.firstWord, false, hits.count, newTotal, nil)
        }

        guard !old.anchorHash.isEmpty else { return (clampedProportional, false, 0, newTotal, nil) }

        let delta = Double(abs(newTotal - old.totalWords)) / Double(old.totalWords)
        guard delta < rewriteThreshold else { return (0, true, 0, newTotal, nil) }

        let head = old.anchorHead.split(separator: " ").map(String.init)
        if head.count >= minHeadWords {
            let matches = candidates.filter { headMatches(head, in: $0.words) }
            if matches.count == 1 {
                return (matches[0].firstWord, false, 0, newTotal, nil)
            }
        }

        return (clampedProportional, false, 0, newTotal, nil)
    }

    static func resolve(old: ReadingPosition, newPlan: BlockPlan) -> (start: Int, rewrote: Bool) {
        let detailed = resolveDetailed(old: old, newPlan: newPlan)
        return (detailed.start, detailed.rewrote)
    }

    static func resolveWordIndex(old: ReadingPosition, newPlan: BlockPlan) -> Int {
        resolve(old: old, newPlan: newPlan).start
    }

    static func isRewrite(old: ReadingPosition, newPlan: BlockPlan) -> Bool {
        resolve(old: old, newPlan: newPlan).rewrote
    }

    static func anchor(wordIndex: Int, index: SpokenWordNumbering, plan: BlockPlan) -> SentenceAnchor {
        guard index.totalWords > 0 else { return .none }
        let sentences = plannedSentences(plan)
        let utteranceIndex = index.utteranceIndex(forWord: wordIndex)
        guard sentences.indices.contains(utteranceIndex) else { return .none }
        return anchor(words: normalizedWords(sentences[utteranceIndex].text))
    }

    static func normalizedWords(_ text: String) -> [String] {
        var words: [String] = []
        var token = ""
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.value == 0x2018 || scalar.value == 0x2019 {
                token.unicodeScalars.append(Unicode.Scalar(0x27))
            } else if scalar.properties.isAlphabetic {
                token.unicodeScalars.append(scalar)
            } else if scalar.properties.numericValue != nil || scalar.value == 0x27 {
                token.unicodeScalars.append(scalar)
            } else if !token.isEmpty {
                words.append(token.lowercased())
                token = ""
            }
        }
        if !token.isEmpty {
            words.append(token.lowercased())
        }
        return words
    }

    static func anchor(words: [String]) -> SentenceAnchor {
        guard !words.isEmpty else { return .none }
        let digest = SHA256.hash(data: Data(words.joined(separator: " ").utf8))
        let hash = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return SentenceAnchor(hash: hash, head: words.prefix(headWords).joined(separator: " "))
    }

    static func headMatches(_ head: [String], in words: [String]) -> Bool {
        guard !head.isEmpty else { return false }
        var next = 0
        for word in words.prefix(headWindow) where word == head[next] {
            next += 1
            if next == head.count { return true }
        }
        return false
    }

    static func plannedSentences(_ plan: BlockPlan) -> [Sentence] {
        SpokenWordNumbering.flatten(plan.blocks).flatMap(\.spoken)
    }
}
