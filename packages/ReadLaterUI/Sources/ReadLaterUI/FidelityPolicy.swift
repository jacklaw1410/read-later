import Foundation
import ReadLaterCore

public extension Block {
    var resolvedSpokenSentences: [Sentence] {
        guard kind == .pullQuote else { return spoken }
        if !spoken.isEmpty { return spoken }
        return SpokenPlanBuilder.sentences(in: text)
    }

    /// The tapped word's link target, or nil when the tap is not inside a
    /// link run. Marks count Characters; the tap index counts UTF-16, so
    /// the conversion happens here, once, instead of in each caller.
    func linkURL(atUTF16Index utf16Index: Int, baseURL: URL? = nil) -> URL? {
        guard let marks, !marks.isEmpty else { return nil }
        guard utf16Index >= 0, utf16Index <= (text as NSString).length else { return nil }
        let stringIndex: String.Index
        if utf16Index == (text as NSString).length {
            stringIndex = text.endIndex
        } else {
            let utf16 = text.utf16
            guard let u16 = utf16.index(utf16.startIndex, offsetBy: utf16Index, limitedBy: utf16.endIndex),
                  let mapped = u16.samePosition(in: text)
            else { return nil }
            stringIndex = mapped
        }
        let charOffset = text.distance(from: text.startIndex, to: stringIndex)
        for mark in marks where mark.kind == .link {
            guard let href = mark.href, !href.isEmpty else { continue }
            guard charOffset >= mark.offset, charOffset < mark.offset + mark.length else { continue }
            if let url = Self.resolvedLinkURL(href, baseURL: baseURL) { return url }
        }
        return nil
    }

    static func resolvedLinkURL(_ href: String, baseURL: URL?) -> URL? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let url: URL?
        if let baseURL, let resolved = URL(string: trimmed, relativeTo: baseURL) {
            url = resolved.absoluteURL
        } else {
            url = URL(string: trimmed)
        }
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    var embedTargetURL: URL? {
        guard let raw = embedURL else { return nil }
        return Self.resolvedLinkURL(raw, baseURL: nil)
    }
}

public func effectiveBlocks(_ blocks: [Block]) -> [Block] {
    blocks.map { block in
        var resolved = block
        resolved.children = effectiveBlocks(block.children)
        if block.kind == .pullQuote {
            resolved.spoken = block.resolvedSpokenSentences
        }
        return resolved
    }
}

public func effectiveSpokenWordNumbering(plan: BlockPlan) -> SpokenWordNumbering {
    SpokenWordNumbering(blocks: effectiveBlocks(plan.blocks))
}

public func effectiveSpokenSentences(document: Document) -> [(blockID: Int, sentence: Sentence)] {
    SpokenWordNumbering.flatten(effectiveBlocks(document.plan.blocks))
        .flatMap { block in block.spoken.map { (block.id, $0) } }
}

public enum OrdinalWash {
    public static func prefixLength(for block: Block) -> Int {
        guard let prefix = SpokenPlanBuilder.ordinalPrefix(for: block) else { return 0 }
        return (prefix as NSString).length
    }

    public static func sentenceRange(forReportedRange range: NSRange, prefixLength: Int) -> NSRange? {
        guard prefixLength > 0 else { return range }
        guard range.location >= prefixLength else { return nil }
        return NSRange(location: range.location - prefixLength, length: range.length)
    }
}

public struct TableDisplay: Sendable, Hashable {
    public var caption: String?
    public var rows: [[String]]

    public init(caption: String?, rows: [[String]]) {
        self.caption = caption
        self.rows = rows
    }
}

public func captionSlots(_ slots: [WordSlot], caption: String, blockText: String) -> [WordSlot] {
    guard !slots.isEmpty,
          let range = blockText.range(of: caption)
    else { return [] }
    let base = blockText[..<range.lowerBound].utf16.count
    let end = base + caption.utf16.count
    return slots.compactMap { slot in
        let start = slot.range.location
        let slotEnd = start + slot.range.length
        guard start >= base, slotEnd <= end else { return nil }
        var shifted = slot
        shifted.range = NSRange(location: start - base, length: slot.range.length)
        return shifted
    }
}

public func listMarker(for block: Block) -> String? {
    guard block.kind == .list else { return nil }
    if let prefix = SpokenPlanBuilder.ordinalPrefix(for: block) {
        return prefix.trimmingCharacters(in: .whitespaces)
    }
    return "•"
}

public func tableDisplay(caption: String?, rows: [[String]]) -> TableDisplay {
    guard let raw = caption?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
        return TableDisplay(caption: nil, rows: rows)
    }
    var kept: [[String]] = []
    for row in rows {
        if row.count == 1 {
            let cell = row[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if cell == raw { continue }
            if cell.hasPrefix(raw) {
                let rest = cell.dropFirst(raw.count).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty { kept.append([rest]) }
                continue
            }
        } else if row.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines) == raw {
            continue
        }
        kept.append(row)
    }
    return TableDisplay(caption: raw, rows: kept)
}
