import Foundation

public struct PositionWriteThrottle: Sendable {
    public var interval: TimeInterval
    private var lastWrite: Date?

    public init(interval: TimeInterval = 5) {
        self.interval = interval
    }

    public mutating func shouldWrite(now: Date = .now) -> Bool {
        guard lastWrite.map({ now.timeIntervalSince($0) >= interval }) ?? true else {
            return false
        }
        lastWrite = now
        return true
    }

    public mutating func recordNow(at date: Date = .now) {
        lastWrite = date
    }
}
