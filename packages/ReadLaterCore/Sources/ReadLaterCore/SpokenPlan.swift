import Foundation

enum SpokenPlanEngine {
    static let neverSpoken: Set<BlockKind> = [
        .code, .table, .image, .figure, .math, .embed, .nav,
        .pullQuote, .aside, .footnoteMarker, .footnoteBody,
    ]

    static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "no",
        "eg", "ie", "vs", "etc", "al", "ave", "blvd", "co", "inc", "ltd",
        "dept", "gen", "rep", "sen", "gov", "lt", "col", "capt", "rd",
        "fig", "eq", "ch", "sec", "vol", "cf",
        "am", "pm", "a.m", "p.m", "e.g", "i.e", "u.s", "u.k",
    ]

    static func sentences(in text: String) -> [Sentence] {
        let chars = Array(text)
        let end = chars.count
        var out: [Sentence] = []
        var start = 0
        var i = 0

        func isBreak(_ c: Character) -> Bool {
            c == "\n" || c == "\r" || c == "\u{2028}" || c == "\u{2029}"
        }

        func emit(_ from: Int, _ to: Int) {
            var a = from
            var b = to
            while a < b && chars[a].isWhitespace { a += 1 }
            while b > a && chars[b - 1].isWhitespace { b -= 1 }
            guard a < b else { return }
            out.append(Sentence(offset: a, length: b - a, text: String(chars[a..<b])))
        }

        while i < end {
            let c = chars[i]
            if isBreak(c) {
                var j = i + 1
                while j < end && isBreak(chars[j]) { j += 1 }
                emit(start, j)
                start = j
                i = j
                continue
            }
            if c == "." || c == "!" || c == "?" || c == "…" {
                var j = i + 1
                while j < end && (chars[j] == "." || chars[j] == "!" || chars[j] == "?" || chars[j] == "…") {
                    j += 1
                }
                let protectedDot = c == "." && isProtectedDot(chars, at: i, end: end)
                var k = j
                while k < end && isCloser(chars[k]) { k += 1 }
                let boundary: Bool
                if protectedDot {
                    boundary = false
                } else if k >= end {
                    boundary = true
                } else {
                    boundary = chars[k].isWhitespace
                }
                if boundary {
                    emit(start, k)
                    start = k
                    i = k
                } else {
                    i = j
                }
                continue
            }
            i += 1
        }
        emit(start, end)
        return out
    }

    static func build(blocks: [Block], source: String, sourceSHA256: String, diagnostics: [String: Int]? = nil) -> BlockPlan {
        var filled = blocks
        for index in filled.indices {
            Self.fill(&filled[index])
        }
        var sentenceCount = 0
        var spokenWords = 0
        var skipped: [SkippedBlock] = []
        func visit(_ block: Block) {
            sentenceCount += block.spoken.count
            for sentence in block.spoken {
                spokenWords += wordCount(in: sentence.text)
            }
            if neverSpoken.contains(block.kind)
                && block.spoken.isEmpty
                && !block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                skipped.append(SkippedBlock(
                    blockID: block.id,
                    kind: block.kind,
                    confidence: block.confidence,
                    reason: block.reason,
                    words: wordCount(in: block.text)
                ))
            }
            for child in block.children { visit(child) }
        }
        for block in filled { visit(block) }
        return BlockPlan(
            schemaVersion: 1,
            extractorVersion: BlockPlan.currentExtractorVersion,
            source: source,
            sourceSHA256: sourceSHA256,
            sentenceCount: sentenceCount,
            spokenWords: spokenWords,
            validationFailures: SpokenPlanCheck.violations(in: filled).count,
            blocks: filled,
            skipped: skipped,
            diagnostics: diagnostics
        )
    }

    static func ordinalPrefix(for block: Block) -> String? {
        guard let ordinal = block.ordinal, block.kind == .list else { return nil }
        return "\(ordinal). "
    }

    static func utteranceText(block: Block, sentence: Sentence) -> String {
        utteranceText(block: block, sentence: sentence, previous: nil)
    }

    static func utteranceText(block: Block, sentence: Sentence, previous: Block?) -> String {
        let first = block.spoken.min(by: { $0.offset < $1.offset })
        let isFirst = first.map { $0.offset == sentence.offset && $0.length == sentence.length } ?? true
        if isFirst, let prefix = ordinalPrefix(for: block) {
            return prefix + sentence.text
        }
        if isFirst, let prefix = definitionPrefix(for: block, previous: previous) {
            return prefix + sentence.text
        }
        return sentence.text
    }

    static func definitionPrefix(for block: Block, previous: Block?) -> String? {
        guard block.reason == "dd", let previous, previous.reason == "dt" else { return nil }
        let term = previous.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return nil }
        return term + ": "
    }

    static func fill(_ block: inout Block) {
        for index in block.children.indices {
            fill(&block.children[index])
        }
        if neverSpoken.contains(block.kind) {
            if block.kind == .table, let spoken = captionSentences(for: block) {
                block.spoken = spoken
                return
            }
            block.spoken = []
            return
        }
        if block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            block.spoken = []
            return
        }
        block.spoken = sentences(in: block.text)
    }

    static func wordCount(in text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    static func captionSentences(for block: Block) -> [Sentence]? {
        guard let caption = block.caption, !caption.isEmpty else { return nil }
        guard let range = block.text.range(of: caption) else { return nil }
        let base = block.text.distance(from: block.text.startIndex, to: range.lowerBound)
        return sentences(in: caption).map { s in
            Sentence(offset: base + s.offset, length: s.length, text: s.text)
        }
    }

    static func slice(_ text: String, offset: Int, length: Int) -> String? {
        guard offset >= 0, length > 0, offset + length <= text.count else { return nil }
        let a = text.index(text.startIndex, offsetBy: offset)
        let b = text.index(a, offsetBy: length)
        return String(text[a..<b])
    }

    static func isCloser(_ c: Character) -> Bool {
        c == "\"" || c == "'" || c == "\u{201C}" || c == "\u{201D}"
            || c == "\u{2018}" || c == "\u{2019}" || c == ")" || c == "]" || c == "}"
    }

    static func isProtectedDot(_ chars: [Character], at index: Int, end: Int) -> Bool {
        let prev: Character? = index > 0 ? chars[index - 1] : nil
        let next: Character? = index + 1 < end ? chars[index + 1] : nil
        if let p = prev, let n = next, p.isNumber && n.isNumber { return true }
        var t = index - 1
        while t >= 0 && (chars[t].isLetter || chars[t] == ".") { t -= 1 }
        let token = String(chars[(t + 1)..<index]).lowercased()
        guard !token.isEmpty else { return false }
        if token.count == 1 { return true }
        guard abbreviations.contains(token) else { return false }
        if token.contains(".") {
            var k = index + 1
            while k < end && (chars[k] == " " || chars[k] == "\t") { k += 1 }
            if k >= end { return false }
            let d = chars[k]
            if d == "\n" || d == "\r" || d == "\u{2028}" || d == "\u{2029}" { return false }
            return !d.isUppercase
        }
        return true
    }
}
