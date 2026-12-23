import Foundation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI

enum StoreBootstrap {
    nonisolated static var storeDirectory: URL? {
        #if DEBUG || DEVELOPER
        if let directory = DebugLaunch.options.storeDirectory {
            return URL(fileURLWithPath: directory, isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ReadLater", isDirectory: true)
    }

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
