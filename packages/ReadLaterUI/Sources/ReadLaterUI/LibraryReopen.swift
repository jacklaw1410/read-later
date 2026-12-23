import Foundation
import ReadLaterCore

public enum LibraryReopen {
    public static func document(
        _ stored: Document,
        page: FetchedPage?,
        telemetry: TelemetryHub,
        extractor: Extractor = SwiftSoupExtractor()
    ) async -> Document {
        guard stored.plan.extractorVersion < BlockPlan.currentExtractorVersion else {
            return stored
        }
        guard let page else { return stored }
        guard case .success(let fresh) = await Ingest.document(
            from: page, original: stored.originalURL, telemetry: telemetry, extractor: extractor
        ) else {
            return stored
        }
        guard !stored.plan.sourceSHA256.isEmpty,
              fresh.plan.sourceSHA256 == stored.plan.sourceSHA256
        else {
            return stored
        }
        return Document(
            id: stored.id,
            url: stored.url,
            originalURL: stored.originalURL,
            title: fresh.title,
            plan: fresh.plan,
            addedAt: stored.addedAt
        )
    }
}
