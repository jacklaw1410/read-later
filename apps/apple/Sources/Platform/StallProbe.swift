#if DEBUG || DEVELOPER
import Foundation
import ReadLaterCore
#if os(iOS)
import AVFoundation
#endif

@MainActor
final class StallProbe {
    private let interval: UInt64
    private let sample: @MainActor () -> SpeechProbeSample?
    private let record: (String, [String: String]) -> Void
    private var heartbeat: Task<Void, Never>?

    init(
        interval: UInt64 = 1_000_000_000,
        sample: @escaping @MainActor () -> SpeechProbeSample?,
        record: @escaping (String, [String: String]) -> Void
    ) {
        self.interval = interval
        self.sample = sample
        self.record = record
    }

    func note(_ event: SpeechProbeEvent) {
        switch event {
        case .utteranceStarted:
            start()
        case let .boundary(utterance, word):
            record(TelemetryName.speechWord, [
                "word": String(word),
                "utterance": String(utterance),
            ])
        case let .cancelled(tracked, state):
            record(TelemetryName.speechDidCancel, [
                "tracked": String(tracked),
                "state": String(describing: state),
            ])
        case let .interrupted(type, state):
            record(TelemetryName.audioInterruption, [
                "type": String(type),
                "state": String(describing: state),
            ])
        case .resumed:
            start()
        case .held, .finished, .stopped:
            stop()
        }
    }

    private func start() {
        guard heartbeat == nil else { return }
        let interval = interval
        heartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, let self else { return }
                self.beat()
            }
        }
    }

    private func stop() {
        heartbeat?.cancel()
        heartbeat = nil
    }

    private func beat() {
        guard let sample = sample(), sample.state == .speaking else {
            stop()
            return
        }
        var fields: [String: String] = [
            "state": String(describing: sample.state),
            "isSpeaking": String(sample.isSpeaking),
            "isPaused": String(sample.isPaused),
            "inFlight": String(sample.queued),
            "word": String(sample.word),
            "uptime": String(format: "%.6f", ProcessInfo.processInfo.systemUptime),
        ]
        #if os(iOS)
            fields["outputVolume"] = String(format: "%.3f", AVAudioSession.sharedInstance().outputVolume)
        #endif
        record(TelemetryName.speechHeartbeat, fields)
    }
}
#endif
