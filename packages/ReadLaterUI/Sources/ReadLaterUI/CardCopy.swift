import ReadLaterCore

/// Every reader-facing card string in one type, so tests read strings rather
/// than inspecting views. State lines stay with `LookupOutcome` and are never
/// duplicated here. Copy is owned by design/miss-state.md.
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
    /// Lookup-first chip for a word tapped inside a link run
    /// (`spec/inline-content-rules.md` §tap-disambiguation). Tapping it
    /// opens the run's URL in the browser; on return the caller restores
    /// `wasPlaying`, hold and `savedScrollTop` exactly like a lookup close.
    static let openLink = "Open link ↗"

    /// Hit card provenance. Built from the result even when the gloss is empty,
    /// so an empty gloss never silences the source line.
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

/// The pause line for a card or overlay outside this module. One copy home.
public func cardPauseLine(wasPlayingBeforeLookup: Bool, wordIndex: Int?) -> String {
    CardCopy.pauseLine(wasPlayingBeforeLookup: wasPlayingBeforeLookup, wordIndex: wordIndex)
}
