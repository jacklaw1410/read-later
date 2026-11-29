import Foundation

/// Attachment for a footnote marker that follows this block in reading order.
public struct FootnoteAttachment: Sendable, Hashable {
    /// Marker text from the `footnoteMarker` block (for example "¹").
    public var marker: String
    /// Index into `Document.noteBlocks` for the paired note body.
    public var noteIndex: Int

    public init(marker: String, noteIndex: Int) {
        self.marker = marker
        self.noteIndex = noteIndex
    }
}
