import Foundation
import ReadLaterCore

public enum EntryStage: Int, Sendable, CaseIterable {
    case fetching
    case stripping
    case ready

    public var step: (label: String, progress: Double) {
        switch self {
        case .fetching: return ("Fetching page…", 0.3)
        case .stripping: return ("Removing nav · ads…", 0.65)
        case .ready: return ("Body ready", 1.0)
        }
    }

    public var label: String { step.label }
    public var progress: Double { step.progress }
}

public enum EntryState: Sendable, Equatable {
    case idle
    case loading(stage: EntryStage, progress: Double)
    case refused(String)

    public var showsLoadline: Bool {
        if case .loading = self { return true }
        return false
    }
}

public enum EntryCopy {
    public static let heading = "Read it later"
    public static let description =
        "Paste a link or a few paragraphs. We fetch the clean text and prepare audio."
    public static let fieldPlaceholder = "Paste a link or a paragraph…"
    public static let fieldLabel = "Link or text"
    public static let linkMode = "Link"
    public static let textMode = "Text"
    public static let linkCaption = "Paste link"
    public static let linkHint = "The prefilled link opens the sample article."
    public static let linkHintEdited = "A web link opens the article."
    public static let rawCaption = "Raw text"
    public static let rawPlaceholder = "Paste a paragraph to read…"
    public static let open = "Open"
    public static let opening = "Opening…"
    public static let settings = "Settings"
    public static let pasteFromClipboard = "Paste from clipboard"
    public static let pasteHint = "Paste a link and open it"
    public static let pasteBlockedNote =
        "Paste is blocked — allow ReadLater to read the clipboard in Settings (Paste from Other Apps)."
    public static let extracting = "Extracting…"
    public static let emptyRefusal = "Nothing to open — paste a link or some text."
    public static let emptyRefusalNoClipboard =
        "Nothing to open — copy a link or some text first."
    public static let sampleLink = "https://www.theatlantic.com/reading/slow"

    public static func stripTitle(for kind: EntryKind, wordCount: Int) -> String {
        switch kind {
        case .empty: return "Paste to begin"
        case .link: return "Article link"
        case .text: return "Pasted text · \(wordCount) words"
        }
    }

    public static func stripSubtitle(for kind: EntryKind, value: String) -> String {
        switch kind {
        case .empty:
            return "A link or a few paragraphs"
        case .link:
            return "\(EntryDetector.domain(of: value)) · fetches full text + audio"
        case .text:
            return "“\(EntryDetector.preview(of: value))…” · opens instantly"
        }
    }

    public static func linkHint(for text: String) -> String {
        text == sampleLink ? linkHint : linkHintEdited
    }
}

public enum EntryMode: String, Sendable, CaseIterable {
    case link
    case text

    public var title: String {
        switch self {
        case .link: return EntryCopy.linkMode
        case .text: return EntryCopy.textMode
        }
    }
}

struct EntryRequest: Sendable, Equatable {
    var mode: EntryMode
    var link: String
    var raw: String
    var source: EntrySource

    init(mode: EntryMode = .link, linkText: String, rawText: String, source: EntrySource = .link) {
        self.mode = mode
        self.link = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.raw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = source
    }

    var isEmpty: Bool {
        switch mode {
        case .link: return link.isEmpty
        case .text: return raw.isEmpty
        }
    }
}
