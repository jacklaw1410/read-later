import ReadLaterCore

/// Progress values for the transport bar. Pure data, so tests cover it.
public struct PlayerProgress: Sendable, Equatable {
    public var wordIndex: Int
    public var totalWords: Int
    public var speed: Float
    public var isFinished: Bool

    public init(wordIndex: Int, totalWords: Int, speed: Float, isFinished: Bool) {
        self.wordIndex = wordIndex
        self.totalWords = totalWords
        self.speed = speed
        self.isFinished = isFinished
    }

    /// Track position from 0 to 1. Past-the-end input clamps to 1.
    public var fraction: Double {
        guard totalWords > 0 else { return 0 }
        return min(1, max(0, Double(wordIndex) / Double(totalWords)))
    }

    /// Clock text for the bar, such as "04:12 left · 138/447".
    /// Finished and empty documents use fixed text.
    public var timeLabel: String {
        if isFinished {
            return "Finished · \(totalWords)/\(totalWords)"
        }
        guard totalWords > 0 else { return "00:00 left · 0/0" }
        let left = max(0, totalWords - wordIndex)
        let seconds = Pace.secondsRemaining(wordsLeft: left, speed: speed)
        return "\(clockLabel(seconds: seconds)) left · \(wordIndex)/\(totalWords)"
    }

    /// Clock mode 1: count only, such as "138/447".
    public var countLabel: String {
        "\(wordIndex)/\(totalWords)"
    }

    /// Clock mode 2: percent only, such as "31%".
    public var percentLabel: String {
        "\(Int((fraction * 100).rounded()))%"
    }

    /// Bottom-row clock text for a mode. 0 time+count, 1 count, 2 percent.
    /// Out-of-range modes fall back to time+count.
    public func clockText(mode: Int) -> String {
        switch mode {
        case 1: return countLabel
        case 2: return percentLabel
        default: return timeLabel
        }
    }

    /// The 4-value speed ladder the rail's long-press menu shows. Full
    /// 0.1-step range stays on +/-.
    public static let speedLadder: [Float] = [0.5, 1.0, 1.2, 1.5]
}
