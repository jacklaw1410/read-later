import Foundation

/// Thread-safe box. UserDefaults is thread-safe but not marked Sendable.
private final class HandednessBox: @unchecked Sendable {
    let defaults: UserDefaults
    init(_ defaults: UserDefaults) { self.defaults = defaults }
}

public struct HandednessStore: Sendable {
    public static let storageKey = "rl-play-trailing"

    private let box: HandednessBox
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = HandednessStore.storageKey) {
        self.box = HandednessBox(defaults)
        self.key = key
    }

    public var playOnTrailing: Bool {
        guard let number = box.defaults.object(forKey: key) as? NSNumber else {
            return true
        }
        return number.boolValue
    }

    public func save(trailing: Bool) {
        box.defaults.set(trailing, forKey: key)
    }
}
