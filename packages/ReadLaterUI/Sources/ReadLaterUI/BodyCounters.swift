import Foundation

/// Per-view SwiftUI body-evaluation counters for the #184 scrub baseline.
///
/// Inert unless the app target enables them from a launch flag: package
/// targets cannot see the app target's launch parser, so the app sets
/// `enabled` once at launch and every `tick` is a single quiet branch when
/// it is off: no lock, no dictionary write, and no string allocation,
/// because per-block keys are built inside the registry after the check
/// (`tick(blockID:)`). No taken action in any view depends on these
/// counts; they only accumulate numbers that the app-side emitter
/// snapshots into telemetry (`body.counters` events) for the Rust
/// analysis tool.
///
/// Keys are stable view names (`readerScreen`, `readerView`, `rail`,
/// `clock`, `transport`, `lookupCard`, `scrollSurface`, ...) plus one key
/// per block view (`block.<id>`), so per-tick deltas between consecutive
/// snapshots attribute re-renders to the view that re-ran.
public final class BodyCounterRegistry: @unchecked Sendable {
    public static let shared = BodyCounterRegistry()

    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var emitSequence = 0
    private var lastScrollEmit: TimeInterval = 0

    /// Set once by the app target (Developer/Debug launch flag) before the
    /// first Reader render. False in every production launch.
    public var enabled = false

    public init() {}

    /// Records one body evaluation of the named view. When disabled this
    /// is one branch and nothing else: no lock and no dictionary write.
    /// Call sites pass literal keys, so nothing is allocated either.
    public func tick(_ key: String) {
        guard enabled else { return }
        lock.withLock {
            counts[key, default: 0] += 1
        }
    }

    /// Records one body evaluation of the block view for `blockID`. The
    /// `block.<id>` key is built here, after the enabled check, so a
    /// disabled registry never pays for the interpolation.
    public func tick(blockID: Int) {
        guard enabled else { return }
        tick("block.\(blockID)")
    }

    /// Cumulative counts since launch (or the last `reset()`), oldest key
    /// order normalized by the caller. Empty when disabled.
    public func snapshot() -> [String: Int] {
        guard enabled else { return [:] }
        return lock.withLock { counts }
    }

    /// Telemetry fields for one `body.counters` snapshot: the segment that
    /// triggered the emit (a scrub preview tick, the scrub commit, a voice
    /// wash tick, or following-scroll movement), the wash word at emit
    /// time, a monotonic sequence, and every count as one compact
    /// `key=value,key=value` string sorted by key.
    public func snapshotFields(segment: String, word: Int?) -> [String: String] {
        let current = snapshot()
        return lock.withLock {
            emitSequence += 1
            var fields: [String: String] = [
                "segment": segment,
                "seq": String(emitSequence),
                "counts": current.keys.sorted()
                    .map { "\($0)=\(current[$0] ?? 0)" }
                    .joined(separator: ","),
            ]
            if let word {
                fields["word"] = String(word)
            }
            return fields
        }
    }

    /// True at most once per `interval` for the scroll segment, so a
    /// following-scroll flood cannot emit a snapshot per offset event.
    /// The caller still ticks its counter on every event; only the emit
    /// is throttled.
    public func scrollEmitDue(now: TimeInterval, interval: TimeInterval = 0.1) -> Bool {
        guard enabled else { return false }
        return lock.withLock {
            guard now - lastScrollEmit >= interval else { return false }
            lastScrollEmit = now
            return true
        }
    }

    /// Clears every count. Tests only; a measurement run reads deltas
    /// between snapshots and never needs a reset.
    public func reset() {
        lock.withLock {
            counts = [:]
            emitSequence = 0
            lastScrollEmit = 0
        }
    }
}
