import Foundation

public enum AccessibilityID {
    public static let entryLinkField = "entry.link"
    public static let entryFieldDone = "entry.field.done"
    public static let entryOpen = "entry.open"
    public static let entryLibrary = "entry.library"
    public static let entrySettings = "entry.settings"

    public static let entryStrip = "entry.strip"
    public static let entryError = "entry.error"
    public static let entryLoadline = "entry.loadline"
    public static let entryPaste = "entry.paste"
    public static let entryPasteLabel = "entry.paste.label"
    public static let entryStepFetch = "entry.step.fetch"
    public static let entryStepClean = "entry.step.clean"
    public static let entryStepReady = "entry.step.ready"
    public static let entryLoadlineCancel = "entry.loadline.cancel"

    public static let readerTitle = "reader.title"
    public static let readerBack = "reader.back"
    public static let readerWash = "reader.wash"
    public static let readerFootnote = "reader.footnote"
    public static let readerFootnoteClose = "reader.footnote.close"
    public static let readerFootnoteMarker = "reader.footnote.marker"
    public static let readerNotice = "reader.notice"

    public static let readerRail = "reader.rail"
    public static let railSpeed = "rail.speed"
    public static let railSpeedMinus = "rail.speed.minus"
    public static let railSpeedPlus = "rail.speed.plus"
    public static let railScrub = "rail.scrub"
    public static let railPlayPause = "rail.playPause"
    public static let railPrevSentence = "rail.prevSentence"
    public static let railNextSentence = "rail.nextSentence"
    public static let railSpeedLadder = "rail.speed.ladder"
    public static let followDot = "follow.dot"
    public static let clock = "clock"
    public static let readerOptions = "reader.options"
    public static let readerMarkFinished = "reader.markFinished"

    public static let readerPlayPause = railPlayPause
    public static let readerProgress = railScrub
    public static let readerSpeed = railSpeed
    public static let readerStepForward = railNextSentence
    public static let readerStepBack = railPrevSentence

    public static let lookupCard = "lookup.card"
    public static let lookupWord = "lookup.word"
    public static let lookupGloss = "lookup.gloss"
    public static let lookupPronounce = "lookup.pronounce"

    public static let libraryActions = "library.actions"
    public static let libraryOpening = "library.opening"
    public static let librarySave = "library.save"
    public static let libraryUnsave = "library.unsave"
    public static let libraryRefresh = "library.refresh"
    public static let libraryRemove = "library.remove"

    public static let settingsAppearance = "settings.appearance"
    public static let settingsHandedness = "settings.handedness"

    public static let missCard = "miss.card"
    public static let missWord = "miss.word"
    public static let missPronounce = "miss.pronounce"
    public static let missNotNow = "miss.notNow"
    public static let missClose = "miss.close"
    public static let missInstall = "miss.install"
    public static let missSearch = "miss.search"

    public static let lookupOpenLink = "lookup.openLink"
    public static let figureImage = "figure.image"
    public static let figureEnlargeClose = "figure.enlargeClose"
    public static let embedOpen = "embed.open"

    public static let skipShell = "skip.shell"
    public static let tableScroll = "table.scroll"
    public static let tableCaption = "table.caption"
    public static let figurePlaceholder = "figure.placeholder"
    public static let figureEnlarge = "figure.enlarge"
    public static let figureZoomIn = "figure.zoomIn"
    public static let figureZoomOut = "figure.zoomOut"
}
