#if DEBUG || DEVELOPER
import Foundation
import ReadLaterUI

/// Launch configuration for debug runs.
///
/// This parser lives in the app target because a custom Xcode configuration's
/// compilation condition does not reach SwiftPM package targets. Parser
/// coverage is integration-only; Debug and Developer launches exercise it.
///
/// The default is production behaviour: no `--debug.` flag changes nothing.
/// A preset fills a group of fields, and an explicit flag overrides one field
/// of that preset. The e2e suites use the `e2e` preset; other debug runs can
/// start from it and change one value, for example a faster scripted voice.
///
/// Flags are namespaced so they cannot collide with a real launch argument:
///
///     --debug.preset=e2e
///     --debug.voice=scripted
///     --debug.voice-pace=120
///     --debug.animations=off
///     --debug.appearance=dark
///     --debug.locale=zh_HK
///     --debug.reset=all
///     --debug.seedPasteboard=https://example.com/article
///     --debug.article=reader-presentation-fixture
///     --debug.autoplay=3000
///     --debug.telemetryDir=/tmp/telemetry
///     --debug.storeDir=/tmp/store
///     --debug.snapshot=/tmp/snapshots
///     --debug.interactions=23
///     --debug.warmups=3
///     --debug.benchmarkExit=firstFrame
///     --debug.hitchTrigger=/tmp/hitch-trigger
///     --debug.hitchMs=250
///
/// Unknown keys and bad values are ignored with a warning, never a crash: a
/// mistyped flag must not hide the behaviour under test.
struct LaunchOptions: Equatable, Sendable {
    enum Voice: Equatable, Sendable {
        case system
        case scripted(millisecondsPerWord: Int)
    }

    enum Reset: String, Equatable, Sendable {
        case none
        case store
        case defaults
        case all
    }

    /// Launch mark after which a benchmark run exits on its own.
    enum BenchmarkExit: String, Equatable, Sendable {
        case firstFrame
    }

    /// A seeded article a debug run opens instead of a user-saved one.
    enum ArticleFixture: String, Equatable, Sendable {
        case readerPresentationFixture = "reader-presentation-fixture"
        case titleRepeatFixture = "title-repeat-fixture"
    }

    static let flagPrefix = "--debug."
    static let defaultScriptedPace = 80
    static let scriptedPaceRange = 20 ... 1_000

    /// Delete the reading store, the defaults, or both, before the store opens.
    private(set) var reset: Reset = .none
    /// Which voice drives the wash.
    private(set) var voice: Voice = .system
    /// SwiftUI motion. Off also sets the reduce-motion environment.
    private(set) var animations = true
    /// Pins the colour scheme. Nil follows the stored choice.
    private(set) var appearance: Appearance?
    /// Pins the locale. Nil follows the system.
    private(set) var locale: String?
    /// Debug seed for device latency runs (M2/M4 treatment): base64 article
    /// text. The app saves it to the store with its place at word zero, so
    /// the test opens the resume offer instead of typing the raw text.
    private(set) var seedTextB64: String?
    /// Debug article fixture, saved to the store before the library reads.
    /// Nil = no fixture.
    private(set) var articleFixture: ArticleFixture?
    /// Debug seed for the pasteboard (paste journeys): plain text, no `=`.
    /// Set at launch inside the app process, because a UI test runner
    /// cannot reach the simulator's board from the host.
    private(set) var seedPasteboard: String?
    /// Milliseconds after launch to resume the offered article and start
    /// playback. Nil = off. Exists for CLI SwiftUI traces, which interpose
    /// only at launch and cannot host a test runner's taps (M7).
    private(set) var autoPlayAfterMs: Int?
    /// Number of scripted reader-interaction iterations to run after the
    /// reader opens, warmups included. Nil = off. Debug and Developer driver.
    private(set) var interactionIterations: Int?
    /// Warmup iterations at the start of a scripted interaction run. Defaults
    /// to 3; only read when `interactionIterations` is set.
    private(set) var warmupIterations = 3
    /// Telemetry output directory for benchmark runs. Nil = the stock
    /// Application Support directory. Debug and Developer only.
    private(set) var telemetryDirectory: String?

    /// Output directory for the snapshot harness. Nil runs no harness.
    private(set) var snapshotDirectory: String?

    /// Store directory for benchmark runs. Nil = the stock Application
    /// Support directory. Debug and Developer only.
    private(set) var storeDirectory: String?
    /// Exit as soon as a named launch mark lands, so the harness never has
    /// to kill the app and lose a buffered line. Nil = stay running.
    private(set) var benchmarkExit: BenchmarkExit?
    /// File whose appearance blocks the main thread once per appearance, for
    /// the `XCTHitchMetric` probe (#174). Nil = off. Debug and Developer only.
    private(set) var hitchTriggerPath: String?
    /// Main-thread block applied per hitch trigger, milliseconds. The probe
    /// uses 250 ms, many frame budgets, so a responding hitch metric cannot
    /// miss it. Only read when `hitchTriggerPath` is set.
    private(set) var hitchMilliseconds = 250
    /// True when at least one `--debug.` flag was present.
    private(set) var isActive = false
    /// Human-readable notes for flags that were ignored.
    private(set) var warnings: [String] = []

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        var values: [String: String] = [:]

        for argument in arguments where argument.hasPrefix(Self.flagPrefix) {
            isActive = true
            let body = argument.dropFirst(Self.flagPrefix.count)
            guard let separator = body.firstIndex(of: "=") else {
                warnings.append("ignored \(argument): expected key=value")
                continue
            }
            let key = String(body[..<separator])
            let value = String(body[body.index(after: separator)...])
            values[key] = value
        }

        if let preset = values.removeValue(forKey: "preset") {
            apply(preset: preset)
        }

        let pace = Self.pace(from: values["voice-pace"])
        var voiceValue = values["voice"]
        if voiceValue == nil, case .scripted = voice, pace != nil {
            voiceValue = "scripted"
        }
        if let raw = voiceValue {
            switch raw {
            case "system":
                voice = .system
            case "scripted":
                voice = .scripted(millisecondsPerWord: pace ?? Self.defaultScriptedPace)
            default:
                warnings.append("ignored voice=\(raw): expected system or scripted")
            }
        }

        if let raw = values["animations"] {
            switch raw {
            case "on": animations = true
            case "off": animations = false
            default: warnings.append("ignored animations=\(raw): expected on or off")
            }
        }

        if let raw = values["appearance"] {
            if let parsed = Appearance(rawValue: raw) {
                appearance = parsed
            } else {
                warnings.append("ignored appearance=\(raw): expected system, light or dark")
            }
        }

        if let raw = values["locale"] {
            if raw.isEmpty {
                warnings.append("ignored locale: the value is empty")
            } else {
                locale = raw
            }
        }

        if let raw = values["reset"] {
            if let parsed = Reset(rawValue: raw) {
                reset = parsed
            } else {
                warnings.append("ignored reset=\(raw): expected none, store, defaults or all")
            }
        }

        if let raw = values["seedTextB64"] {
            if raw.isEmpty {
                warnings.append("ignored seedTextB64: the value is empty")
            } else {
                seedTextB64 = raw
            }
        }

        if let raw = values["article"] {
            if let parsed = ArticleFixture(rawValue: raw) {
                articleFixture = parsed
            } else {
                warnings.append("ignored article=\(raw): expected reader-presentation-fixture or title-repeat-fixture")
            }
        }

        if let raw = values["seedPasteboard"] {
            if raw.isEmpty {
                warnings.append("ignored seedPasteboard: the value is empty")
            } else {
                seedPasteboard = raw
            }
        }

        if let raw = values["autoplay"] {
            if let milliseconds = Int(raw), (0 ... 600_000).contains(milliseconds) {
                autoPlayAfterMs = milliseconds
            } else {
                warnings.append("ignored autoplay=\(raw): expected milliseconds 0...600000")
            }
        }

        if let raw = values["interactions"] {
            if let count = Int(raw), (4 ... 10_000).contains(count) {
                interactionIterations = count
            } else {
                warnings.append("ignored interactions=\(raw): expected count 4...10000")
            }
        }

        if let raw = values["warmups"] {
            if let count = Int(raw), (0 ... 1_000).contains(count) {
                warmupIterations = count
            } else {
                warnings.append("ignored warmups=\(raw): expected count 0...1000")
            }
        }

        if let raw = values["telemetryDir"] {
            if raw.isEmpty {
                warnings.append("ignored telemetryDir: the value is empty")
            } else {
                telemetryDirectory = raw
            }
        }

        if let raw = values["storeDir"] {
            if raw.isEmpty {
                warnings.append("ignored storeDir: the value is empty")
            } else {
                storeDirectory = raw
            }
        }

        if let raw = values["snapshot"] {
            if raw.isEmpty {
                warnings.append("ignored snapshot: the value is empty")
            } else {
                snapshotDirectory = raw
            }
        }

        if let raw = values["benchmarkExit"] {
            if let parsed = BenchmarkExit(rawValue: raw) {
                benchmarkExit = parsed
            } else {
                warnings.append("ignored benchmarkExit=\(raw): expected firstFrame")
            }
        }

        if let raw = values["hitchTrigger"] {
            if raw.isEmpty {
                warnings.append("ignored hitchTrigger: the value is empty")
            } else {
                hitchTriggerPath = raw
            }
        }

        if let raw = values["hitchMs"] {
            if let milliseconds = Int(raw), (0 ... 5_000).contains(milliseconds) {
                hitchMilliseconds = milliseconds
            } else {
                warnings.append("ignored hitchMs=\(raw): expected milliseconds 0...5000")
            }
        }

        for key in values.keys where !Self.knownKeys.contains(key) {
            warnings.append("ignored unknown flag \(Self.flagPrefix)\(key)")
        }
    }

    private mutating func apply(preset: String) {
        switch preset {
        case "e2e":
            reset = .all
            voice = .scripted(millisecondsPerWord: Self.defaultScriptedPace)
            animations = false
            appearance = .light
            locale = "en"
        default:
            warnings.append("ignored preset=\(preset): expected e2e")
        }
    }

    private static let knownKeys: Set<String> = [
        "preset", "reset", "voice", "voice-pace", "animations", "appearance", "locale",
        "seedTextB64", "seedPasteboard", "article", "autoplay",
        "interactions", "warmups", "telemetryDir", "storeDir", "snapshot", "benchmarkExit",
        "hitchTrigger", "hitchMs",
    ]

    private static func pace(from raw: String?) -> Int? {
        guard let raw, let value = Int(raw) else { return nil }
        return min(max(value, scriptedPaceRange.lowerBound), scriptedPaceRange.upperBound)
    }
}
#endif
