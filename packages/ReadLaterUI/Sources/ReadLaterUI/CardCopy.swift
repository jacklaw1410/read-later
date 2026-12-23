import ReadLaterCore

enum CardCopy {
    static let coincidenceNote = "Selected word is also the current highlight"
    static let offerTitle = "English–Chinese dictionary (Traditional)"
    static let offerMeta = "14.47 MiB · downloads once · works offline"
    static let offerWayBack = "You can add it later in Settings › Dictionaries."
    static let installing = "Installing…"
    static let install = "Install"
    static let notNow = "Not now"
    static let close = "Close"
    static let searchWeb = "Web search ↗"
    static let openLink = "Open link ↗"

    static func hitSourceLine(for result: LookupResult) -> String {
        "Source · \(result.source.rawValue)"
    }

    static func missSourceLine(packInstalled: Bool) -> String {
        if packInstalled {
            "Source · Apple 譯典通 (built-in) + English–Chinese pack · no entry"
        } else {
            "Source · Apple 譯典通 (built-in) · no entry"
        }
    }

    static func pauseLine(wasPlayingBeforeLookup: Bool, wordIndex: Int?) -> String {
        guard wasPlayingBeforeLookup else {
            return "Audio was already paused · stays paused"
        }
        if let wordIndex {
            return "Audio paused · continues at #\(wordIndex) on close"
        }
        return "Audio paused · continues on close"
    }
}

public func cardPauseLine(wasPlayingBeforeLookup: Bool, wordIndex: Int?) -> String {
    CardCopy.pauseLine(wasPlayingBeforeLookup: wasPlayingBeforeLookup, wordIndex: wordIndex)
}
