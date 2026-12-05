import Foundation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

/// Benchmark-only launch surface for the Release interaction runner. Nothing
/// here changes a normal launch: the surface stays idle unless the runner
/// passes a `--benchmark.` argument.
enum BenchmarkLaunch {
    static let options = Options(arguments: ProcessInfo.processInfo.arguments)

    struct Options {
        enum Voice: Equatable {
            case system
            case scripted
        }

        static let defaultWarmups = 3
        static let defaultIterations = 20
        static let defaultScriptedPace = 80
        static let scriptedPaceRange = 20 ... 1_000

        private static let prefix = "--benchmark."

        let isActive: Bool
        let fixtureText: String?
        let voice: Voice
        let millisecondsPerWord: Int
        let warmups: Int
        let iterations: Int
        let telemetryDirectory: URL?
        let storeDirectory: URL?

        init(arguments: [String]) {
            var values: [String: String] = [:]
            var active = false
            for argument in arguments where argument.hasPrefix(Self.prefix) {
                active = true
                let body = argument.dropFirst(Self.prefix.count)
                let parts = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let key = parts.first, !key.isEmpty else { continue }
                values[String(key)] = parts.count == 2 ? String(parts[1]) : ""
            }

            var fixtureText: String?
            if let encoded = values["textB64"],
               let data = Data(base64Encoded: encoded),
               let text = String(data: data, encoding: .utf8),
               !text.isEmpty {
                fixtureText = text
            }

            let voice: Voice = values["voice"] == "system" ? .system : .scripted
            let pace = Int(values["pace"] ?? "")
                .map { min(max($0, Self.scriptedPaceRange.lowerBound), Self.scriptedPaceRange.upperBound) }
                ?? Self.defaultScriptedPace

            self.isActive = active
            self.fixtureText = fixtureText
            self.voice = voice
            self.millisecondsPerWord = pace
            self.warmups = max(0, Int(values["warmups"] ?? "") ?? Self.defaultWarmups)
            self.iterations = max(0, Int(values["iterations"] ?? "") ?? Self.defaultIterations)
            let telemetry = values["telemetryDir"].map {
                URL(fileURLWithPath: $0, isDirectory: true)
            }
            self.telemetryDirectory = telemetry
            if active {
                let root = telemetry ?? FileManager.default.temporaryDirectory
                    .appendingPathComponent("ReadLater-benchmark-store", isDirectory: true)
                self.storeDirectory = values["storeDir"].map {
                    URL(fileURLWithPath: $0, isDirectory: true)
                } ?? root.appendingPathComponent("store", isDirectory: true)
            } else {
                self.storeDirectory = nil
            }
        }
    }

    /// The fixture document this process seeded. The driver refuses to measure
    /// a session that is not this document.
    @MainActor
    private(set) static var seededDocumentID: ReadLaterCore.Document.ID?

    /// Points telemetry at the runner's directory before the first event.
    @MainActor
    static func prepare(telemetry: TelemetryHub) {
        guard options.isActive, let directory = options.telemetryDirectory else { return }
        telemetry.configure(directory: directory)
    }

    /// The scripted voice is reachable only through the benchmark launch. A
    /// normal launch keeps the system synthesizer.
    @MainActor
    static func makeSpeech() -> SpeechController? {
        guard options.isActive else { return nil }
        switch options.voice {
        case .scripted:
            return ScriptedSpeechController(millisecondsPerWord: options.millisecondsPerWord)
        case .system:
            return nil
        }
    }

    /// Writes the runner's fixture into the resume store at word zero, so the
    /// driver opens it through the same library door as a saved article.
    @MainActor
    static func seedIfRequested(store: ReadLaterStore.Store?, telemetry: TelemetryHub) {
        guard options.isActive, let text = options.fixtureText else { return }
        seededDocumentID = StoreBootstrap.seed(
            text: text, into: store, telemetry: telemetry, source: "benchmark")?.id
    }
}
