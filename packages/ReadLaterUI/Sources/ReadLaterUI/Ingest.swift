import Foundation
import ReadLaterCore

public enum Ingest {
    public static func document(
        from page: FetchedPage,
        original: URL? = nil,
        telemetry: TelemetryHub,
        extractor: Extractor = SwiftSoupExtractor()
    ) async -> Result<Document, IngressError> {
        await offCaller {
            read(page, original: original, telemetry: telemetry, extractor: extractor)
        }
    }

    static func offCaller<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .userInitiated, operation: work).value
    }

    static func read(
        _ page: FetchedPage,
        original: URL?,
        telemetry: TelemetryHub,
        extractor: Extractor
    ) -> Result<Document, IngressError> {
        telemetry.record(TelemetryName.extractStart, fields: [
            "bytes": String(page.html.count),
            "thread": threadTag,
        ])
        do {
            let result = try extractor.extract(
                html: page.html,
                source: page.url.absoluteString,
                httpStatus: page.status
            )
            telemetry.record(TelemetryName.extractParsed, fields: [
                "blocks": String(result.blocks.count),
                "thread": threadTag,
            ])
            let plan = SpokenPlanBuilder.build(
                blocks: result.blocks,
                source: page.url.host ?? page.url.absoluteString,
                sourceSHA256: sha256(page.html),
                diagnostics: result.diagnostics
            )
            guard !plan.blocks.isEmpty else { return .failure(.failed) }
            telemetry.record(TelemetryName.planReady, fields: [
                "sentences": String(plan.sentenceCount),
                "words": String(plan.spokenWords),
                "thread": threadTag,
            ])
            return .success(Document(
                url: CanonicalURL.canonicalize(page.url),
                originalURL: original,
                title: title(for: result, page: page),
                plan: plan
            ))
        } catch let error as ExtractionError {
            switch error {
            case .walled:
                telemetry.record(TelemetryName.extractFailed, fields: ["kind": "walled"])
                return .failure(.walled)
            case .unrendered:
                telemetry.record(TelemetryName.extractFailed, fields: ["kind": "unrendered"])
                return .failure(.unrendered)
            case .notAnArticle:
                telemetry.record(TelemetryName.extractFailed, fields: ["kind": "notAnArticle"])
                return .failure(.notAnArticle)
            case .emptyDocument, .badURL:
                telemetry.record(TelemetryName.extractFailed, fields: ["kind": "failed"])
                return .failure(.failed)
            }
        } catch {
            telemetry.record(TelemetryName.extractFailed, fields: ["kind": "failed"])
            return .failure(.failed)
        }
    }

    static var threadTag: String {
        Thread.isMainThread ? "main" : "background"
    }

    static func title(for result: ExtractionResult, page: FetchedPage) -> String {
        if !result.title.isEmpty { return result.title }
        let host = page.url.host ?? ""
        return host.isEmpty ? "Untitled" : host
    }

    static func sha256(_ text: String) -> String {
        PasteLoader.sha256(text)
    }
}
