#if DEBUG || DEVELOPER
import Foundation
import ReadLaterCore
import ReadLaterUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum DebugLaunch {
    static let options = LaunchOptions()

    static func prepare() {
        guard options.isActive else { return }
        for warning in options.warnings {
            FileHandle.standardError.write(Data("launch: \(warning)\n".utf8))
        }
        switch options.reset {
        case .none:
            break
        case .store:
            resetStore()
        case .defaults:
            resetDefaults()
        case .all:
            resetStore()
            resetDefaults()
        }
        if let seed = options.seedPasteboard {
            seedBoard(seed)
        }
    }

    @MainActor
    static func configureTelemetry(_ telemetry: TelemetryHub) {
        guard let directory = options.telemetryDirectory else { return }
        telemetry.configure(directory: URL(fileURLWithPath: directory, isDirectory: true))
    }

    @MainActor
    static func makeSpeech(telemetry: TelemetryHub) -> SpeechController {
        if case let .scripted(millisecondsPerWord) = options.voice {
            return ScriptedSpeechController(millisecondsPerWord: millisecondsPerWord)
        }
        let speech = AVSpeechController(telemetry: telemetry)
        let probe = StallProbe(
            sample: { [weak speech] in speech?.health },
            record: { name, fields in telemetry.record(name, fields: fields) }
        )
        speech.onProbe = { probe.note($0) }
        return speech
    }

    private static func resetStore() {
        guard let dir = StoreBootstrap.storeDirectory else { return }
        for name in ["store.sqlite", "store.sqlite-wal", "store.sqlite-shm"] {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    private static func resetDefaults() {
        guard let domain = Bundle.main.bundleIdentifier else { return }
        UserDefaults.standard.removePersistentDomain(forName: domain)
    }

    private static func seedBoard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
#endif
