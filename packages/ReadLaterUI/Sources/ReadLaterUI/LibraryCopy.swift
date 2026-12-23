import Foundation

public enum SheetCopy {
    public static let close = "Close"
}

public enum LibraryCopy {
    public static let title = "Library"
    public static let close = SheetCopy.close
    public static let empty = "Nothing read yet — open a link or paste text."
    public static let save = "Save"
    public static let unsave = "Unsave"
    public static let refresh = "Refresh"
    public static let remove = "Remove"
    public static let removeTitle = "Remove article?"
    public static let removeQuestion = "This drops the cached plan and the place."
    public static let cancel = "Cancel"
    public static let finished = "Finished"
    public static let saved = "Saved"
    public static let opening = "Opening"
    public static let actions = "Article actions"

    public static let readFailed = "could not read the library"
    public static let noStore = "no library on this device"
    public static let openFailed = "could not open this article — open the link again"
    public static let libraryRowLost = "opened, but the library could not keep this article"
    public static let needsLink = "no stored copy — open the link again"
    public static let saveFailed = "could not change the save"
    public static let markFailed = "could not change the mark"
    public static let refreshFailed = "could not refresh this article"
    public static let forgetFailed = "could not remove this article"
    public static let articleUpdated = "article updated since your last read — starting at the top"

    public static func placeLine(wordIndex: Int, totalWords: Int) -> String {
        guard totalWords > 0 else { return "" }
        return "word \(max(min(wordIndex, totalWords - 1) + 1, 1)) of \(totalWords)"
    }

    public static func prefillLink(seenDemo: Bool) -> String {
        seenDemo ? "" : EntryCopy.sampleLink
    }

    public static func isDemo(url: URL?) -> Bool {
        url == ArticleLibrary.sampleURL
    }
}
