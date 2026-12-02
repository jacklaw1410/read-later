import Foundation

/// Counts SwiftUI `body` evaluations for the Debug benchmark. `hit` is empty
/// in Release and inlines away, so a counted body needs no build guard. The
/// counter stays off until `DebugBenchmark` turns it on, so an ordinary Debug
/// run pays one branch per counted body.
@MainActor
public enum ReaderBodyProbe {
    #if DEBUG
    public private(set) static var isEnabled = false

    private static var viewCounts: [String: Int] = [:]
    private static var blockCounts: [Int: Int] = [:]

    public static func enable() {
        isEnabled = true
        reset()
    }

    public static func reset() {
        viewCounts.removeAll(keepingCapacity: true)
        blockCounts.removeAll(keepingCapacity: true)
    }

    public static func hit(_ view: String, blockID: Int? = nil) {
        guard isEnabled else { return }
        viewCounts[view, default: 0] += 1
        if let blockID {
            blockCounts[blockID, default: 0] += 1
        }
    }

    /// One field per view type plus `blocks` as `id:count` pairs. Empty when
    /// the probe is off.
    public static func fields() -> [String: String] {
        guard isEnabled else { return [:] }
        var fields = viewCounts.mapValues { String($0) }
        fields["blocks"] = blockCounts
            .sorted { $0.key < $1.key }
            .map { "\($0.key):\($0.value)" }
            .joined(separator: ",")
        return fields
    }
    #else
    @inlinable public static func hit(_ view: String, blockID: Int? = nil) {}
    #endif
}
