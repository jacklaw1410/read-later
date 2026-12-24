import Foundation

public struct FrameCounter: Sendable {
    private var stamps: [TimeInterval] = []

    public init() {}

    public mutating func record(at t: TimeInterval) {
        stamps.append(t)
    }

    public var count: Int { stamps.count }

    public func frames(through stamp: TimeInterval) -> Int {
        stamps.filter { $0 <= stamp }.count
    }

    public mutating func reset() {
        stamps.removeAll(keepingCapacity: true)
    }

    public func summary() -> FrameWindowSummary? {
        guard stamps.count >= 2, let first = stamps.first, let last = stamps.last else { return nil }
        let duration = last - first
        guard duration > 0 else { return nil }
        var gaps: [TimeInterval] = []
        gaps.reserveCapacity(stamps.count - 1)
        for i in stamps.indices.dropFirst() {
            gaps.append(stamps[i] - stamps[i - 1])
        }
        let frames = stamps.count
        return FrameWindowSummary(
            frames: frames,
            duration: duration,
            fps: Double(frames - 1) / duration,
            gaps: gaps
        )
    }
}

public struct FrameWindowSummary: Sendable, Hashable {
    public var frames: Int
    public var duration: TimeInterval
    public var fps: Double
    public var gaps: [TimeInterval]
    public var longestGap: TimeInterval { gaps.max() ?? 0 }

    public init(frames: Int, duration: TimeInterval, fps: Double, gaps: [TimeInterval]) {
        self.frames = frames
        self.duration = duration
        self.fps = fps
        self.gaps = gaps
    }

    public func fields(extra: [String: String] = [:]) -> [String: String] {
        var out = extra
        out["frames"] = String(frames)
        out["durationMs"] = Self.ms(duration)
        out["fps"] = String(format: "%.1f", fps)
        out["longestGapMs"] = Self.ms(longestGap)
        out["gapsMs"] = gaps.map(Self.ms).joined(separator: ",")
        return out
    }

    public static func ms(_ seconds: TimeInterval) -> String {
        String(format: "%.2f", seconds * 1_000)
    }
}
