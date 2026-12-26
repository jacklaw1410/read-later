#if DEVELOPER
import Foundation
import ReadLaterUI

/// This parser lives in the app target because a custom Xcode configuration's
/// compilation condition does not reach SwiftPM package targets.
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

    enum ArticleFixture: String, Equatable, Sendable {
        case readerPresentationFixture = "reader-presentation-fixture"
        case titleRepeatFixture = "title-repeat-fixture"
    }

    static let flagPrefix = "--debug."
    static let defaultScriptedPace = 80
    static let scriptedPaceRange = 20 ... 60_000

    private(set) var reset: Reset = .none
    private(set) var voice: Voice = .system
    private(set) var animations = true
    private(set) var appearance: Appearance?
    private(set) var locale: String?
    private(set) var seedTextB64: String?
    private(set) var articleFixture: ArticleFixture?
    private(set) var entryFixture: EntryFixture?
    private(set) var seedPasteboard: String?
    private(set) var autoPlayAfterMs: Int?
    private(set) var telemetryDirectory: String?

    private(set) var snapshotDirectory: String?

    private(set) var storeDirectory: String?
    private(set) var isActive = false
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

        if let raw = values["entryFixture"] {
            if let parsed = EntryFixture(rawValue: raw) {
                entryFixture = parsed
            } else {
                warnings.append("ignored entryFixture=\(raw): expected long-article-fixture")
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
        "seedTextB64", "seedPasteboard", "article", "entryFixture", "autoplay",
        "telemetryDir", "storeDir", "snapshot",
    ]

    private static func pace(from raw: String?) -> Int? {
        guard let raw, let value = Int(raw) else { return nil }
        return min(max(value, scriptedPaceRange.lowerBound), scriptedPaceRange.upperBound)
    }
}
#endif
