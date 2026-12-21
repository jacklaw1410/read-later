import Foundation
import Observation

// MARK: - Wash state

/// Observable wash state for one open document.
///
/// The global `wordIndex` feeds the rail, clock, transport and overlay. Block
/// views never read it: each block gets its own `BlockWashState`, and only the
/// block losing the wash and the block gaining it change on a tick.
@Observable
@MainActor
public final class WashState {
    public private(set) var wordIndex: Int?

    @ObservationIgnored private var cursors: [Int: BlockWashState] = [:]
    @ObservationIgnored private var blockIDOfWord: ((Int) -> Int?)?

    public init(wordIndex: Int? = nil) {
        self.wordIndex = wordIndex
    }

    /// Moves the wash. Only the block losing it and the block gaining it
    /// observe a change; the old block clears first so a same-block tick
    /// still updates exactly one cursor.
    public func move(to newIndex: Int?) {
        let oldIndex = wordIndex
        if wordIndex != newIndex {
            wordIndex = newIndex
        }
        syncCursors(from: oldIndex, to: newIndex)
    }

    /// Prepares one cursor per rendered block and fixes the word-to-block map.
    /// Called once when the reader opens, before the first tick.
    public func register(blockIDs: [Int], blockIDOfWord: @escaping (Int) -> Int?) {
        for blockID in blockIDs where cursors[blockID] == nil {
            cursors[blockID] = BlockWashState()
        }
        self.blockIDOfWord = blockIDOfWord
        syncCursors(from: nil, to: wordIndex)
    }

    /// The per-block wash input. The cursor is stable for the life of the
    /// reader, so a block view observes only its own word index.
    public func cursor(for blockID: Int) -> BlockWashState {
        if let cursor = cursors[blockID] { return cursor }
        let cursor = BlockWashState()
        cursors[blockID] = cursor
        return cursor
    }

    public func emphasis(for index: Int, isPlaying: Bool, selectedWordIndex: Int?) -> WordEmphasis {
        Self.emphasis(for: index, wordIndex: wordIndex, isPlaying: isPlaying, selectedWordIndex: selectedWordIndex)
    }

    public static func emphasis(
        for index: Int,
        wordIndex: Int?,
        isPlaying: Bool,
        selectedWordIndex: Int?
    ) -> WordEmphasis {
        let isSpokenWord = wordIndex == index
        let isSelected = selectedWordIndex == index
        if isSpokenWord && isSelected { return .coincide }
        if isSelected { return .selected }
        if isSpokenWord { return isPlaying ? .current : .paused }
        return .none
    }

    private func syncCursors(from old: Int?, to new: Int?) {
        let oldBlock = old.flatMap { blockIDOfWord?($0) }
        let newBlock = new.flatMap { blockIDOfWord?($0) }
        if oldBlock != newBlock, let oldBlock {
            cursors[oldBlock]?.setWordIndex(nil)
        }
        if let newBlock {
            cursors[newBlock]?.setWordIndex(new)
        }
    }
}

/// Wash position inside one block. `nil` means the wash is somewhere else.
/// `containsWash` changes only when the block enters or leaves the Wash, so
/// the Reader observes it without waking on every word tick. The unobserved
/// snapshot lets non-view code read the block position without becoming an
/// observation dependency.
@Observable
@MainActor
public final class BlockWashState {
    public fileprivate(set) var wordIndex: Int?
    public fileprivate(set) var containsWash: Bool

    @ObservationIgnored private var snapshotWordIndex: Int?

    var currentWordIndex: Int? { snapshotWordIndex }

    public init(wordIndex: Int? = nil) {
        self.wordIndex = wordIndex
        self.containsWash = wordIndex != nil
        self.snapshotWordIndex = wordIndex
    }

    fileprivate func setWordIndex(_ index: Int?) {
        if wordIndex != index {
            wordIndex = index
        }
        snapshotWordIndex = index
        let nextContainsWash = index != nil
        if containsWash != nextContainsWash {
            containsWash = nextContainsWash
        }
    }
}

// MARK: - Playback state

/// Playback status for one open document. `stopped(atEnd:)` covers idle,
/// paused, and end-of-article; `finished` is the `atEnd` case.
@Observable
@MainActor
public final class PlaybackState {
    public enum Status: Sendable, Equatable {
        case stopped(atEnd: Bool)
        case playing
        case scrubbing(previewWordIndex: Int?)
    }

    public var status: Status = .stopped(atEnd: false)
    public var speed: Float = 1
    public var isHeld: Bool = false
    public var autoScroll: Bool = true

    public init(status: Status = .stopped(atEnd: false), speed: Float = 1, isHeld: Bool = false, autoScroll: Bool = true) {
        self.status = status
        self.speed = speed
        self.isHeld = isHeld
        self.autoScroll = autoScroll
    }

    public var isPlaying: Bool {
        get { if case .playing = status { return true } else { return false } }
        set {
            if newValue {
                if case .playing = status { return }
                status = .playing
            } else {
                if case .playing = status {
                    status = .stopped(atEnd: false)
                }
            }
        }
    }

    public var isFinished: Bool {
        get { if case .stopped(let atEnd) = status { return atEnd } else { return false } }
        set {
            if newValue {
                status = .stopped(atEnd: true)
            } else if case .stopped = status {
                status = .stopped(atEnd: false)
            }
        }
    }

    public var isScrubbing: Bool {
        get { if case .scrubbing = status { return true } else { return false } }
        set {
            if newValue {
                if case .scrubbing = status { return }
                status = .scrubbing(previewWordIndex: nil)
            } else {
                if case .scrubbing = status {
                    status = .stopped(atEnd: false)
                }
            }
        }
    }
}

// MARK: - Lookup state

@Observable
@MainActor
public final class LookupState<CardValue, NoteValue> {
    public var card: CardValue?
    public var note: NoteValue?

    public init(card: CardValue? = nil, note: NoteValue? = nil) {
        self.card = card
        self.note = note
    }
}
