import Foundation

public struct FootnoteAttachment: Sendable, Hashable {
    public var marker: String
    public var noteIndex: Int

    public init(marker: String, noteIndex: Int) {
        self.marker = marker
        self.noteIndex = noteIndex
    }
}
