import Foundation

/// Display-frame timestamps for one measurement window.
///
/// The latency plan (`device-verification-latency.md` M1/M5) needs the pixel
/// side of an interaction: how many display frames passed, and how far apart
/// they were. This type is the pure accumulator. It knows nothing about
/// `CADisplayLink`; the Developer-only driver in the app feeds it vsync times and
/// writes the summary to the telemetry log. Inert unless fed, so Release builds that
/// never call it behave exactly as before.
public struct FrameCounter: Sendable {
    private var stamps: [TimeInterval] = []

    public init() {}

    /// Records one frame time, on the `ProcessInfo.systemUptime` basis.
    public mutating func record(at t: TimeInterval) {
        stamps.append(t)
    }

    /// Recorded frames so far.
    public var count: Int { stamps.count }

    /// Frames that display at or before `stamp`. This is the frames-to-state
    /// count: the window opens at handler entry and closes on a state change.
    public func frames(through stamp: TimeInterval) -> Int {
        stamps.filter { $0 <= stamp }.count
    }

    /// Drops all frames, keeping the buffer.
    public mutating func reset() {
        stamps.removeAll(keepingCapacity: true)
    }

    /// Summarizes the window. Nil with fewer than two frames, or when time
    /// does not advance: there is no rate to report.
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

/// One closed measurement window: frame count, span, mean rate, and every
/// adjacent-frame gap in display order.
///
/// M5 reads `fps` and `longestGap` straight off this. M1 reads the frame
/// count between the tap stamp and the state-change stamp, which the driver
/// attaches as extra fields. A window with several late frames keeps every
/// gap, so the tool can count all over-budget frames instead of only the
/// worst one.
public struct FrameWindowSummary: Sendable, Hashable {
    /// Frames in the window.
    public var frames: Int
    /// Seconds from first to last frame.
    public var duration: TimeInterval
    /// `(frames - 1) / duration`.
    public var fps: Double
    /// Adjacent-frame gaps, seconds, in display order.
    public var gaps: [TimeInterval]
    /// Worst adjacent-frame gap, seconds.
    public var longestGap: TimeInterval { gaps.max() ?? 0 }

    public init(frames: Int, duration: TimeInterval, fps: Double, gaps: [TimeInterval]) {
        self.frames = frames
        self.duration = duration
        self.fps = fps
        self.gaps = gaps
    }

    /// Telemetry-ready fields. Times in milliseconds; `extra` overrides nothing,
    /// it only adds caller keys such as the tap-to-state gap. `gapsMs` is the
    /// ordered gap list as a comma-separated string.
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
