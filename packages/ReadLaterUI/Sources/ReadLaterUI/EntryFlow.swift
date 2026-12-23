import Foundation
import ReadLaterCore

/// The three extraction stages, in order. Titles and details live on the
/// stage, so the dock and the tests read the same copy.
public enum EntryStage: Int, Sendable, CaseIterable {
    case fetching
    case stripping
    case ready

    public var label: String {
        switch self {
        case .fetching: return "Fetching the page"
        case .stripping: return "Cleaning the article"
        case .ready: return "Ready to read"
        }
    }

    public var detail: String {
        switch self {
        case .fetching: return "Getting the full article from the site."
        case .stripping: return "Extracting the article and building the spoken plan."
        case .ready: return "Opening the reader."
        }
    }
}

/// Entry flow state. The stage table lives on `EntryStage`, so tests cover
/// it without a view.
public enum EntryState: Sendable, Equatable {
    case idle
    case loading(stage: EntryStage)
    case refused(String)

    /// True only mid-load. Idle and refused render no Fetch / Clean /
    /// Ready loadline, so no frozen steps sit above the error (#193 E2).
    public var showsLoadline: Bool {
        if case .loading = self { return true }
        return false
    }
}

/// Pure timing and disclosure rules for the Entry loadline.
public enum EntryLoadlineTiming {
    public static let revealDelay: TimeInterval = 0.3
    public static let readyHold: TimeInterval = 0.65
    public static let expandDelay: TimeInterval = 2.0
    public static let longWaitDelay: TimeInterval = 5.0

    /// Hold Ready only when the dock had already revealed. Fast opens that
    /// never showed the dock hand off immediately.
    public static func readyHoldDelay(elapsed: TimeInterval) -> TimeInterval {
        elapsed >= revealDelay ? readyHold : 0
    }

    public static func presentation(
        stage: EntryStage,
        elapsed: TimeInterval
    ) -> EntryLoadlinePresentation {
        let clamped = max(0, elapsed)
        let ready = stage == .ready
        let expanded = clamped >= expandDelay
        let longWait = clamped >= longWaitDelay && !ready
        let showsTimer = expanded && !ready
        let message: String?
        if ready {
            message = nil
        } else if longWait {
            message = EntryCopy.loadlineLongNote
        } else if expanded {
            message = EntryCopy.loadlineNote
        } else {
            message = nil
        }
        return EntryLoadlinePresentation(
            isVisible: clamped >= revealDelay,
            isExpanded: expanded,
            showsLongWait: longWait,
            showsTimer: showsTimer,
            elapsedText: showsTimer ? elapsedText(clamped) : "",
            message: message
        )
    }

    public static func elapsedText(_ elapsed: TimeInterval) -> String {
        String(format: "%.1f s", max(0, elapsed))
    }
}

/// What the dock shows at a given elapsed time and stage.
public struct EntryLoadlinePresentation: Sendable, Equatable {
    public let isVisible: Bool
    public let isExpanded: Bool
    public let showsLongWait: Bool
    public let showsTimer: Bool
    public let elapsedText: String
    public let message: String?
}

/// Every reader-facing string on the entry screen, in one type.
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
    /// The caption for any link that is not the prefilled sample. Saying
    /// "prefilled" over an empty field is a lie the reader can see.
    public static let linkHintEdited = "A web link opens the article."
    public static let rawCaption = "Raw text"
    public static let rawPlaceholder = "Paste a paragraph to read…"
    public static let open = "Open"
    public static let opening = "Opening…"
    public static let loadlineOverline = "Opening page"
    public static let loadlineNote = "Large pages can take a few seconds."
    public static let loadlineLongNote = "You can keep waiting, or cancel and try another link."
    public static let loadlineStillWorking = "Still working on this page."
    public static let loadlineCancel = "Cancel"
    public static let loadlineCancelLabel = "Cancel opening"
    public static let settings = "Settings"
    public static let pasteFromClipboard = "Paste from clipboard"
    public static let pasteHint = "Paste a link and open it"
    /// A paste tap that lands nothing. iOS can hold the app in an
    /// explicitly denied paste-permission state, where every read fails
    /// with "Operation not authorized" and no prompt ever returns; a
    /// silent no-op reads as a broken button.
    public static let pasteBlockedNote =
        "Paste is blocked — allow ReadLater to read the clipboard in Settings (Paste from Other Apps)."
    public static let extracting = "Extracting…"
    public static let emptyRefusal = "Nothing to open — paste a link or some text."
    public static let emptyRefusalNoClipboard =
        "Nothing to open — copy a link or some text first."
    public static let sampleLink = "https://www.theatlantic.com/reading/slow"

    /// Strip titles and subtitles for each detector kind.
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

    /// The link caption follows the field: the sample variant only when the
    /// field really holds the sample.
    public static func linkHint(for text: String) -> String {
        text == sampleLink ? linkHint : linkHintEdited
    }
}

/// One open reads the field as one kind. Link stays first, so a pasted
/// paragraph never hijacks a link open.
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

/// The input as tapped. `load` only reads this value, never live state,
/// so an edit during fetch cannot steer the in-flight request.
struct EntryRequest: Sendable, Equatable {
    var mode: EntryMode
    var link: String
    var raw: String
    /// Ingress name captured at the tap, before any async work can change it.
    var source: EntrySource

    init(mode: EntryMode = .link, linkText: String, rawText: String, source: EntrySource = .link) {
        self.mode = mode
        self.link = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.raw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = source
    }

    /// Only the active mode counts. The hidden field keeps its text, but an
    /// open never reads it.
    var isEmpty: Bool {
        switch mode {
        case .link: return link.isEmpty
        case .text: return raw.isEmpty
        }
    }
}
