import Foundation

public struct RateSettler: Sendable {
    private var pending: Float?

    public init() {}

    public mutating func push(_ rate: Float) {
        pending = rate
    }

    public mutating func takePending() -> Float? {
        defer { pending = nil }
        return pending
    }
}
