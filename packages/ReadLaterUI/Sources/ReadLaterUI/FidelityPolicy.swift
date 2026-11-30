import Foundation
import ReadLaterCore

/// Pull-quote voice policy (`spec/fidelity-rebuild.md` §11, active path).
///
/// The research contract (`spec/inline-content-rules.md`) says pull quotes
/// are never spoken, and `fidelity-rebuild.md` §0 says the contract wins
/// until amended. This enum is the one-line veto: the default speaks the
/// pull quote where it stands (read-twice: the body occurrence and the
/// pull-quote occurrence each read once, in document order); flipping one
/// call site to `.neverSpoken` restores the contract without touching `Core`.
public enum PullQuotePolicy: Sendable, Hashable {
    /// The pull-quote block speaks its text where it stands.
    case readTwice
    /// The pull-quote block contributes zero utterances (contract default).
    case neverSpoken

    /// The active path until the owner vetoes: read twice.
    public static let `default`: PullQuotePolicy = .readTwice
}

public extension Block {
    /// Spoken sentences under a pull-quote policy. Every other kind returns
    /// `spoken` untouched; only `.pullQuote` is policy-gated, and `Core`
    /// leaves it empty, so read-twice fills it from the block text with the
    /// public sentence splitter (offsets stay exact slices by construction).
    func resolvedSpokenSentences(policy: PullQuotePolicy) -> [Sentence] {
        guard kind == .pullQuote else { return spoken }
        switch policy {
        case .readTwice:
            if !spoken.isEmpty { return spoken }
            return SpokenPlanBuilder.sentences(in: text)
        case .neverSpoken:
            return []
        }
    }

    /// The tapped word's link target, or nil when the tap is not inside a
    /// link run. Marks count Characters; the tap index counts UTF-16, so
    /// the conversion happens here, once, instead of in each caller.
    ///
    /// `baseURL` is the document's URL. A relative href resolves against it;
    /// a fragment becomes the same page plus the anchor. Only `http` and
    /// `https` survive: a `javascript:` or `file:` mark never reaches the
    /// chip, because the system opener cannot be trusted with it.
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

    /// Resolves one href and filters the scheme. Shared by the link chip and
    /// the embed action so both refuse the same schemes.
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

    /// Embed target for the open-original action. Nil when the extractor
    /// stored none, or the scheme is not openable; the shell then stays
    /// inert (no button, no tap).
    var embedTargetURL: URL? {
        guard let raw = embedURL else { return nil }
        return Self.resolvedLinkURL(raw, baseURL: nil)
    }
}

/// The same blocks with pull-quote `spoken` resolved under a policy.
/// Recursive, so a nested pull quote resolves too.
public func effectiveBlocks(_ blocks: [Block], policy: PullQuotePolicy) -> [Block] {
    blocks.map { block in
        var resolved = block
        resolved.children = effectiveBlocks(block.children, policy: policy)
        if block.kind == .pullQuote {
            resolved.spoken = block.resolvedSpokenSentences(policy: policy)
        }
        return resolved
    }
}

/// Wash/scrub index that honours the pull-quote policy. Built from resolved
/// blocks, so read-twice visits the pull-quote position in document order
/// and never-spoken skips it exactly like `Core` does.
public func effectiveSpokenWordNumbering(plan: BlockPlan, policy: PullQuotePolicy) -> SpokenWordNumbering {
    SpokenWordNumbering(blocks: effectiveBlocks(plan.blocks, policy: policy))
}

/// Sentences the voice speaks under a policy, in document order. The speech
/// controllers take bare sentences, so this is what the session passes to
/// `speak` instead of `Document.spokenSentences`.
public func effectiveSpokenSentences(document: Document, policy: PullQuotePolicy) -> [(blockID: Int, sentence: Sentence)] {
    SpokenWordNumbering.flatten(effectiveBlocks(document.plan.blocks, policy: policy))
        .flatMap { block in block.spoken.map { (block.id, $0) } }
}

// MARK: - Ordinal wash offset

/// Maps a TTS-reported word range back past the ordered-list voice prefix.
///
/// `SpokenPlanEngine.utteranceText` prepends `"3. "` to the first
/// utterance's TTS string, but `Sentence` ranges stay exact slices of
/// `Block.text` (karaoke invariant). The synthesizer reports ranges in
/// utterance coordinates, so the adapter must shift them back before the
/// queue resolves them — otherwise every first-sentence word of an `ol`
/// item washes one word late, and the prefix itself resolves nowhere.
public enum OrdinalWash {
    /// UTF-16 length of the spoken prefix for a block, or 0 when the block
    /// carries no ordinal voice prefix.
    public static func prefixLength(for block: Block) -> Int {
        guard let prefix = SpokenPlanBuilder.ordinalPrefix(for: block) else { return 0 }
        return (prefix as NSString).length
    }

    /// Shifts a TTS-reported range (utterance coordinates, prefix included)
    /// into sentence-text coordinates. Returns nil when the range starts
    /// inside the prefix: the caller then pins the utterance's first word
    /// instead of resolving, because the prefix names the item number, not
    /// a word the wash can land on.
    public static func sentenceRange(forReportedRange range: NSRange, prefixLength: Int) -> NSRange? {
        guard prefixLength > 0 else { return range }
        guard range.location >= prefixLength else { return nil }
        return NSRange(location: range.location - prefixLength, length: range.length)
    }
}

// MARK: - Table caption dedup

/// Caption plus grid rows for one table block. The caption ships inside
/// the table text (slice invariant), so the renderer must show it once:
/// the `caption` field above the grid, never repeated as a grid row.
public struct TableDisplay: Sendable, Hashable {
    /// The `caption` field when set, else nil (no guessing from row text).
    public var caption: String?
    public var rows: [[String]]

    public init(caption: String?, rows: [[String]]) {
        self.caption = caption
        self.rows = rows
    }
}

/// Splits one table block into its caption and its body rows. Prefers the
/// `caption` field and drops the duplicate: single-cell rows that equal the
/// caption, and a caption prefix baked into a lone fallback line.
/// Caption-local slots for a table whose caption renders below the grid.
///
/// The plan maps caption sentences into `Block.text` offsets, because the
/// caption ships inside the table text. The caption view shows only the
/// caption, so its slots must shift back to caption coordinates. Slots
/// outside the caption drop: the grid rows are silent and never wash.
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
