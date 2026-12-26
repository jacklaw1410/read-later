import Foundation

public enum GlossRenderer {
    public static let maxLines = 4

    public static let pointerPhrases = [
        "的變形", "的最高級", "的比較級", "的複數", "的複數形式", "的單數",
        "的過去式", "的過去時", "的過去分詞", "的現在分詞", "的現在時",
        "的將來時", "的第三人稱單數",
    ]

    static let posTags: Set<String> = [
        "abbr", "adj", "adv", "art", "aux", "conj", "inf", "int", "interj",
        "num", "past", "pl", "pp", "pref", "pres", "prep", "pron", "suf",
        "a", "n", "v", "vi", "vt",
    ]

    static let droppedTags: Set<String> = ["un", "na", "vbl"]

    static let shownTags: [String: String] = ["a": "adj"]

    public static func splitLines(_ gloss: String) -> [String] {
        gloss.replacingOccurrences(of: "\\n", with: "\n").split(separator: "\n").map(String.init)
    }

    public static func isTagged(_ line: String) -> Bool {
        let text = stripInlinePOS(line)
        guard text.hasPrefix("[") else { return false }
        guard let close = text.firstIndex(of: "]") else { return false }
        let inner = text[text.index(after: text.startIndex) ..< close]
        return !inner.isEmpty && inner.count <= 6 && !inner.contains("[")
    }

    static func tagRun(_ line: String) -> (display: String?, rest: String) {
        var rest = line[...]
        var out = ""
        while true {
            var scan = rest
            while let first = scan.first, first == " " { scan = scan.dropFirst() }
            var letters = ""
            var cursor = scan.startIndex
            while cursor < scan.endIndex, scan[cursor].isLetter {
                letters.append(scan[cursor])
                cursor = scan.index(after: cursor)
            }
            let key = letters.lowercased()
            guard !letters.isEmpty, posTags.contains(key) || droppedTags.contains(key),
                  cursor < scan.endIndex, scan[cursor] == "."
            else {
                let shown = out.trimmingCharacters(in: .whitespaces)
                return (shown.isEmpty ? nil : shown,
                        String(rest).trimmingCharacters(in: .whitespaces))
            }
            rest = scan[scan.index(after: cursor)...]
            var separator = " "
            while let first = rest.first, first == " " || first == "," || first == ";" {
                if first == "," { separator = ", " }
                if first == ";" { separator = "; " }
                rest = rest.dropFirst()
            }
            if droppedTags.contains(key) { continue }
            out += (shownTags[key] ?? letters) + "." + separator
        }
    }

    public static func stripInlinePOS(_ line: String) -> String {
        tagRun(line).rest
    }

    public static func stripGrammarParenthetical(_ line: String) -> String {
        var out = ""
        var rest = line[...]
        while let open = rest.firstIndex(where: { $0 == "(" || $0 == "（" }) {
            let closer: Character = rest[open] == "(" ? ")" : "）"
            guard let close = rest[rest.index(after: open)...].firstIndex(of: closer) else {
                break
            }
            let inner = rest[rest.index(after: open) ..< close]
            out += rest[..<open]
            if !pointerPhrases.contains(where: { inner.contains($0) }) {
                out += rest[open ... close]
            }
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        return collapseSpaces(out).trimmingCharacters(in: .whitespaces)
    }

    public static func posPrefix(_ line: String) -> String? {
        tagRun(line).display
    }

    public static func prepare(_ line: String) -> (pos: String?, text: String) {
        var text = stripGrammarParenthetical(line).trimmingCharacters(in: .whitespaces)
        let pos = posPrefix(text)
        text = stripInlinePOS(text)
        while text.hasPrefix("=") { text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces) }
        return (pos, collapseSpaces(text).trimmingCharacters(in: .whitespaces))
    }

    public static func cleanLine(_ line: String) -> String {
        prepare(line).text
    }

    public static func pointerBaseWord(in gloss: String) -> String? {
        let text = removeBracketTags(gloss).replacingOccurrences(of: "\\n", with: " ")
        guard let hit = pointerPhrases.compactMap({ text.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) else {
            return nil
        }
        var head = stripInlinePOS(String(text[..<hit.lowerBound]).trimmingCharacters(in: .whitespaces))
        while head.hasSuffix("(") || head.hasSuffix("（") || head.hasSuffix(" ") {
            head = String(head.dropLast())
        }
        var token = ""
        for scalar in head.unicodeScalars.reversed() {
            let c = Character(scalar)
            let isBaseChar = (c.isASCII && c.isLetter) || c == "'" || c == "-"
            if isBaseChar {
                token.append(c)
            } else if !token.isEmpty {
                break
            }
        }
        let base = String(token.reversed())
        return base.isEmpty ? nil : base
    }

    public static func isPointerOnly(_ gloss: String) -> Bool {
        guard pointerBaseWord(in: gloss) != nil else { return false }
        var core = removeBracketTags(gloss)
        core = removePointerParentheticals(core)
        for phrase in pointerPhrases { core = core.replacingOccurrences(of: phrase, with: "") }
        return !containsCJK(core)
    }

    public enum PointerLabel: Sendable, Equatable {
        case kind(String)
        case hide
    }

    public static func pointerLabel(pointer: String?, base: String?) -> PointerLabel {
        guard let pointer else {
            return base.map { .kind($0) } ?? .hide
        }
        guard let base else { return .kind(pointer) }
        let kinds = Set(pointer.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        })
        let baseKinds = Set(base.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        })
        return kinds == baseKinds ? .kind(pointer) : .hide
    }

    public static func renderLines(gloss: String, label: PointerLabel? = nil) -> [String] {
        let lines = splitLines(gloss).map(prepare).filter { !$0.text.isEmpty }
        let untagged = lines.filter { !isTagged($0.text) }
        let tagged = lines.filter { isTagged($0.text) }
        let seen = Set(untagged.map { senseKey($0.text) })
        let fresh = tagged.filter { !seen.contains(senseKey($0.text)) }
        let ordered = untagged.isEmpty ? tagged : untagged + fresh.prefix(1)
        let shown = ordered.prefix(maxLines).map { line in
            guard let pos = line.pos else { return line.text }
            return "\(pos) \(line.text)"
        }
        guard let label, !shown.isEmpty else { return shown }
        switch label {
        case .hide:
            return shown.map(stripInlinePOS)
        case let .kind(kind):
            return shown.enumerated().map { index, line in
                if line.hasPrefix(kind) { return line }
                let text = stripInlinePOS(line)
                return index == 0 ? "\(kind) \(text)" : text
            }
        }
    }

    static func senseKey(_ line: String) -> String {
        removeBracketTags(line)
            .filter { !$0.isWhitespace && !$0.isPunctuation }
            .lowercased()
    }

    public static func render(gloss: String, label: PointerLabel? = nil) -> String {
        renderLines(gloss: gloss, label: label).joined(separator: "\n")
    }

    static func removeBracketTags(_ text: String) -> String {
        var out = ""
        var rest = text[...]
        while let open = rest.firstIndex(of: "[") {
            guard let close = rest[rest.index(after: open)...].firstIndex(of: "]") else { break }
            out += rest[..<open]
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }

    static func removePointerParentheticals(_ text: String) -> String {
        var out = ""
        var rest = text[...]
        while let open = rest.firstIndex(where: { $0 == "(" || $0 == "（" }) {
            let closer: Character = rest[open] == "(" ? ")" : "）"
            guard let close = rest[rest.index(after: open)...].firstIndex(of: closer) else { break }
            out += rest[..<open]
            let inner = rest[rest.index(after: open) ..< close]
            if !pointerPhrases.contains(where: { inner.contains($0) }) {
                out += rest[open ... close]
            }
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        return out
    }

    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            switch $0.value {
            case 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xF900 ... 0xFAFF, 0x20000 ... 0x2A6DF:
                return true
            default:
                return false
            }
        }
    }

    static func collapseSpaces(_ text: String) -> String {
        var out = ""
        var inSpace = false
        for c in text {
            if c == " " || c == "\t" {
                if !inSpace { out.append(" ") }
                inSpace = true
            } else {
                out.append(c)
                inSpace = false
            }
        }
        return out
    }
}
