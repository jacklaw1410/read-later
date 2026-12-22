#if DEBUG || DEVELOPER
import Foundation
import ReadLaterCore
import ReadLaterUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Applies `LaunchOptions`. This is the only place a debug flag changes the
/// app. Production Release builds compile the whole file out.
enum DebugLaunch {
    /// Parsed once per process. Every read is a plain static lookup.
    static let options = LaunchOptions()

    /// Runs before `StoreBootstrap` opens the store. A reset after that point
    /// would leave the open store pointing at a deleted file.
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

    /// Points the telemetry log at an isolated directory for debug and test
    /// runs. The stock Application Support directory is the default.
    @MainActor
    static func configureTelemetry(_ telemetry: TelemetryHub) {
        guard let directory = options.telemetryDirectory else { return }
        telemetry.configure(directory: URL(fileURLWithPath: directory, isDirectory: true))
    }

    /// The voice the reader runs on. The production default is the system
    /// synthesizer; the scripted voice exists for tests only.
    @MainActor
    static func makeSpeech(telemetry: TelemetryHub) -> SpeechController {
        if case let .scripted(millisecondsPerWord) = options.voice {
            return ScriptedSpeechController(millisecondsPerWord: millisecondsPerWord)
        }
        let speech = AVSpeechController(telemetry: telemetry)
        // Stall evidence is a Debug and Developer tool. The controller owns
        // the probe, the probe holds the voice weakly, so there is no cycle
        // and no probe in a Production Release build at all.
        let probe = StallProbe(
            sample: { [weak speech] in speech?.health },
            record: { name, fields in telemetry.record(name, fields: fields) }
        )
        speech.onProbe = { probe.note($0) }
        return speech
    }

    private static func resetStore() {
        guard let dir = StoreBootstrap.storeDirectory else { return }
        // `--debug.storeDir` is user-supplied. Delete only the store's files,
        // never the directory or whatever else it holds.
        for name in ["store.sqlite", "store.sqlite-wal", "store.sqlite-shm"] {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    private static func resetDefaults() {
        guard let domain = Bundle.main.bundleIdentifier else { return }
        UserDefaults.standard.removePersistentDomain(forName: domain)
    }

    /// The board belongs to the app process. A UI test runner on the host
    /// cannot seed the simulator's board, so the flag does it at launch.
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
