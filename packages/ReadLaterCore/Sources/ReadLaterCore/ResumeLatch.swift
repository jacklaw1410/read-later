import Foundation

public struct ResumeLatch: Sendable {
    private var word: Int?

    public init() {}

    public mutating func stash(_ wordIndex: Int) {
        word = wordIndex
    }

    public func peek() -> Int? {
        word
    }

    public mutating func clear() {
        word = nil
    }
}
