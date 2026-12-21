import Foundation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

/// Opens the resume store and seeds it for a debug launch. Kept out of
/// `AppModel` so the model holds observable state and wording only.
enum StoreBootstrap {
    /// Application Support/ReadLater, or the `--debug.storeDir` override.
    /// Shared with the debug reset, so a test launch deletes the store files
    /// in the same directory this opens.
    nonisolated static var storeDirectory: URL? {
        #if DEBUG || DEVELOPER
        if let directory = DebugLaunch.options.storeDirectory {
            return URL(fileURLWithPath: directory, isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ReadLater", isDirectory: true)
    }

    /// The resume store is best-effort: reading works without it, only the
    /// launch offer disappears.
    @MainActor
    static func openStore(telemetry: TelemetryHub) -> ReadLaterStore.Store? {
        guard let dir = storeDirectory else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try? ReadLaterStore.Store(
            databaseURL: dir.appendingPathComponent("store.sqlite"),
            device: "apple-app",
            telemetry: telemetry
        )
    }

    /// Debug and Developer seeding for device latency runs (M2/M4 treatment). The
    /// article arrives as base64 in `--debug.seedTextB64` and lands in the
    /// store with its place at word zero, so the test opens the newest
    /// library row instead of typing the raw text. Runs before the library
    /// refresh, so the row is there on launch. Debug and Developer builds only.
    @MainActor
    static func seedIfRequested(store: ReadLaterStore.Store?, telemetry: TelemetryHub) {
        #if DEBUG || DEVELOPER
        guard let store else { return }
        if let fixture = DebugLaunch.options.articleFixture {
            let document: ReadLaterCore.Document?
            switch fixture {
            case .readerPresentationFixture:
                document = ReaderPresentationFixture.makeDocument()
            case .titleRepeatFixture:
                document = TitleRepeatFixture.makeDocument()
            case .longArticleFixture:
                document = LongArticleFixture.makeDocument()
            }
            guard let document else { return }
            try? store.save(document: document)
            try? store.recordPosition(of: document, wordIndex: 0, source: "seed")
            return
        }
        guard let b64 = DebugLaunch.options.seedTextB64,
              let data = Data(base64Encoded: b64),
              let text = String(data: data, encoding: .utf8),
              let document = PasteLoader.document(from: text, title: nil) else { return }
        telemetry.record(TelemetryName.planReady, fields: [
            "source": EntrySource.rawText.rawValue,
            "words": String(document.plan.spokenWords),
            "thread": "main",
        ])
        try? store.save(document: document)
        try? store.recordPosition(of: document, wordIndex: 0, source: "seed")
        #endif
    }
}
