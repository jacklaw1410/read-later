import Foundation
import ReadLaterCore

public final class PositionRecorder: Sendable {
    private let store: Store
    private let queue: DispatchQueue

    public init(store: Store, label: String = "app.readlater.position") {
        self.store = store
        self.queue = DispatchQueue(label: label, qos: .utility)
    }

    public func save(
        document: Document,
        completion: @Sendable @escaping (Bool) -> Void = { _ in }
    ) {
        run(
            "save.document",
            fields: {
                [
                    "contentHash": Store.resumeKey(for: document),
                    "words": String(document.plan.spokenWords),
                ]
            },
            { store in
                try store.save(document: document)
            },
            completion: completion)
    }

    public func supersedeOnRefetch(
        oldRow: ReadingPosition,
        newDocument: Document,
        startWord: Int,
        completion: @Sendable @escaping (Bool) -> Void = { _ in }
    ) {
        run(
            "position.supersede",
            fields: { ["contentHash": Store.resumeKey(for: newDocument)] },
            { store in
                try store.supersedeOnRefetch(oldRow: oldRow, newDocument: newDocument, startWord: startWord)
            },
            completion: completion)
    }

    public func saveDocument(_ document: Document) async -> Bool {
        await withCheckedContinuation { continuation in
            save(document: document) { continuation.resume(returning: $0) }
        }
    }

    public func retireOnRefetch(
        oldRow: ReadingPosition, newDocument: Document, startWord: Int
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            supersedeOnRefetch(
                oldRow: oldRow, newDocument: newDocument, startWord: startWord
            ) { continuation.resume(returning: $0) }
        }
    }

    public func record(document: Document, wordIndex: Int, source: String) {
        run("record.position", fields: {
            let total = SpokenWordNumbering(plan: document.plan).totalWords
            let clamped = min(max(wordIndex, 0), max(total - 1, 0))
            return [
                "contentHash": Store.resumeKey(for: document),
                "word": String(clamped),
                "source": source,
            ]
        }) { store in
            try store.recordPosition(of: document, wordIndex: wordIndex, source: source)
        }
    }

    public func persistRawPage(_ page: RawPage, for document: Document) {
        run("raw_page.save", fields: {
            let bytes = String(
                compressedByteCount(Data(page.html.utf8)) ?? page.html.utf8.count
            )
            return ["contentHash": Store.resumeKey(for: document), "bytes": bytes]
        }) { store in
            try store.saveRawPage(page, for: document)
        }
    }

    public func clearRescuedLink(contentHash: String, documentID: UUID) {
        run("rescued_link.clear", fields: { ["contentHash": contentHash, "documentID": documentID.uuidString] }) { store in
            try store.clearRescuedLink(contentHash: contentHash, documentID: documentID)
        }
    }

    public func clearOriginalURL(contentHash: String) {
        run("position.original_url.clear", fields: { ["contentHash": contentHash] }) { store in
            try store.clearOriginalURL(contentHash: contentHash)
        }
    }

    public func clearDocumentOriginalURL(documentID: UUID) {
        run("document.original_url.clear", fields: { ["documentID": documentID.uuidString] }) { store in
            try store.clearDocumentOriginalURL(documentID: documentID)
        }
    }

    private func run(
        _ op: String,
        fields: @Sendable @escaping () -> [String: String],
        _ work: @Sendable @escaping (Store) throws -> Void,
        completion: @Sendable @escaping (Bool) -> Void = { _ in }
    ) {
        queue.async { [store] in
            let start = CFAbsoluteTimeGetCurrent()
            do {
                try work(store)
                completion(true)
            } catch {
                let ms = String(format: "%.2f", (CFAbsoluteTimeGetCurrent() - start) * 1000)
                var logged = fields()
                logged["op"] = op
                logged["ms"] = ms
                logged["copyMs"] = ms
                logged["encodeMs"] = "0.00"
                logged["main"] = Thread.isMainThread ? "1" : "0"
                logged["error"] = String(describing: error)
                store.telemetry.record(TelemetryName.storeWrite, fields: logged)
                completion(false)
            }
        }
    }

    public func wait() {
        queue.sync {}
    }
}
