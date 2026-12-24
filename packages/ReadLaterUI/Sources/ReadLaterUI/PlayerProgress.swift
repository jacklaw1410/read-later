import ReadLaterCore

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

    public var fraction: Double {
        guard totalWords > 0 else { return 0 }
        return min(1, max(0, Double(wordIndex) / Double(totalWords)))
    }

    public var timeLabel: String {
        if isFinished {
            return "Finished · \(totalWords)/\(totalWords)"
        }
        guard totalWords > 0 else { return "00:00 left · 0/0" }
        let left = max(0, totalWords - wordIndex)
        let seconds = Pace.secondsRemaining(wordsLeft: left, speed: speed)
        return "\(clockLabel(seconds: seconds)) left · \(wordIndex)/\(totalWords)"
    }

    public var countLabel: String {
        "\(wordIndex)/\(totalWords)"
    }

    public var percentLabel: String {
        "\(Int((fraction * 100).rounded()))%"
    }

    public func clockText(mode: Int) -> String {
        switch mode {
        case 1: return countLabel
        case 2: return percentLabel
        default: return timeLabel
        }
    }

    public static let speedLadder: [Float] = [0.5, 1.0, 1.2, 1.5]
}
