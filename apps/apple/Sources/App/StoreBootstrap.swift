import Foundation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

/// Opens the resume store and seeds it for a debug or benchmark launch. Kept
/// out of `AppModel` so the model holds observable state and wording only.
enum StoreBootstrap {
    /// Application Support/ReadLater. Shared with the debug reset, so a test
    /// launch deletes the same directory this opens.
    nonisolated static var storeDirectory: URL? {
        if let benchmark = BenchmarkLaunch.options.storeDirectory { return benchmark }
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

    /// Debug seeding for device latency runs (M2/M4 treatment), followed by
    /// the Release benchmark seed. The article arrives as base64 and lands in
    /// the store with its place at word zero, so the test opens the newest
    /// library row instead of typing the raw text. Runs before the library
    /// refresh, so the row is there on launch.
    @MainActor
    static func seedIfRequested(store: ReadLaterStore.Store?, telemetry: TelemetryHub) {
        #if DEBUG
        guard let store else { return }
        if let fixture = DebugLaunch.options.articleFixture {
            let document: ReadLaterCore.Document?
            switch fixture {
            case .readerPresentationFixture:
                document = ReaderPresentationFixture.makeDocument()
            case .titleRepeatFixture:
                document = TitleRepeatFixture.makeDocument()
            }
            guard let document else { return }
            try? store.save(document: document)
            try? store.recordPosition(of: document, wordIndex: 0, source: "seed")
            return
        }
        guard let b64 = DebugLaunch.options.seedTextB64,
              let data = Data(base64Encoded: b64),
              let text = String(data: data, encoding: .utf8) else { return }
        _ = seed(text: text, into: store, telemetry: telemetry, source: "seed")
        #endif
        BenchmarkLaunch.seedIfRequested(store: store, telemetry: telemetry)
    }

    /// One text-to-store path for the Debug and benchmark seeds. Returns the
    /// document only when both the save and the place write land.
    @MainActor
    static func seed(
        text: String,
        into store: ReadLaterStore.Store?,
        telemetry: TelemetryHub,
        source: String
    ) -> ReadLaterCore.Document? {
        guard let store, let document = PasteLoader.document(from: text, title: nil) else {
            return nil
        }
        telemetry.record(TelemetryName.planReady, fields: [
            "source": EntrySource.rawText.rawValue,
            "words": String(document.plan.spokenWords),
            "thread": "main",
        ])
        do {
            try store.save(document: document)
            try store.recordPosition(of: document, wordIndex: 0, source: source)
            return document
        } catch {
            return nil
        }
    }
}
