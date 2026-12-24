import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ReadLaterCore

public enum EntrySource: String, Sendable {
    case link
    case clipboard
    case rawText
    case sample
    case library
}

public enum IngressInput: Equatable, Sendable {
    case link(String)
    case text(String)
}

public enum IngressError: Error, Equatable, Sendable {
    case empty
    case badLink
    case notHTTPS
    case walled
    case unrendered
    case notAnArticle
    case failed
    case offline(String)

    public var message: String {
        switch self {
        case .empty: return "nothing to open — paste a link or text"
        case .badLink: return "that is not a link — check the address"
        case .notHTTPS: return "https links only"
        case .walled: return "login wall — paste text instead"
        case .unrendered: return "this page needs JavaScript — paste text instead"
        case .notAnArticle: return "not an article — this looks like an index or an app screen"
        case .failed: return "could not read this page — paste text instead"
        case .offline: return "no connection — check the network, or paste text"
        }
    }

    public var isWall: Bool {
        if case .walled = self { return true }
        return false
    }
}

public enum ArticleIngress {
    public static func document(
        from input: IngressInput,
        telemetry: TelemetryHub,
        fetcher: PageFetching? = nil,
        extractor: Extractor = SwiftSoupExtractor()
    ) async -> Result<Document, IngressError> {
        switch input {
        case .text(let text):
            return await pasted(text, telemetry: telemetry)
        case .link(let raw):
            guard let url = linkURL(from: raw) else {
                return .failure(raw.isEmpty ? .empty : .badLink)
            }
            switch await fetch(url.absoluteString, telemetry: telemetry, fetcher: fetcher) {
            case .failure(let error):
                return .failure(error)
            case .success(let page):
                return await Ingest.document(from: page, original: url, telemetry: telemetry, extractor: extractor)
            }
        }
    }

    public static func linkURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else {
            return nil
        }
        return url
    }

    /// Fetches a link. HTTP is refused before the request: App Transport
    /// Security blocks it, and a clear refusal costs less than a silent stall.
    public static func fetch(
        _ raw: String,
        telemetry: TelemetryHub,
        fetcher: PageFetching? = nil
    ) async -> Result<FetchedPage, IngressError> {
        guard let url = linkURL(from: raw) else {
            return .failure(raw.isEmpty ? .empty : .badLink)
        }
        guard url.scheme?.lowercased() == "https" else {
            return .failure(.notHTTPS)
        }
        let fetcher = fetcher ?? URLSessionPageFetcher(telemetry: telemetry)
        do {
            return .success(try await fetcher.fetch(url))
        } catch let error as PageFetchError {
            switch error {
            case .notHTTP:
                return .failure(.notHTTPS)
            case .tooLarge(let bytes):
                telemetry.record(TelemetryName.fetchFailed, fields: ["kind": "tooLarge", "bytes": String(bytes)])
                return .failure(.failed)
            case .notText:
                telemetry.record(TelemetryName.fetchFailed, fields: ["kind": "notText"])
                return .failure(.failed)
            case .offline:
                telemetry.record(TelemetryName.fetchFailed, fields: ["kind": "offline"])
                return .failure(.offline(""))
            }
        } catch {
            telemetry.record(TelemetryName.fetchFailed, fields: ["kind": "offline"])
            return .failure(.offline(""))
        }
    }

    public static func originalForRefetch(request: URL, canonical: URL?) -> URL? {
        guard let canonical else { return request }
        guard let req = normalizedForRefetch(request), let can = normalizedForRefetch(canonical)
        else { return request }
        return req == can ? nil : request
    }

    private static func normalizedForRefetch(_ url: URL) -> URLComponents? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        if (parts.scheme == "http" && parts.port == 80)
            || (parts.scheme == "https" && parts.port == 443)
        {
            parts.port = nil
        }
        parts.fragment = nil
        if let path = parts.percentEncodedPath.isEmpty ? nil : parts.percentEncodedPath {
            parts.percentEncodedPath = CanonicalURL.normalizeEncoding(path)
        }
        if let query = parts.percentEncodedQuery {
            parts.percentEncodedQuery = CanonicalURL.normalizeEncoding(query)
        }
        return parts
    }

    public static func pasted(_ text: String, telemetry: TelemetryHub) async -> Result<Document, IngressError> {
        await Ingest.offCaller {
            pastedBody(text, telemetry: telemetry)
        }
    }

    static func pastedBody(_ text: String, telemetry: TelemetryHub) -> Result<Document, IngressError> {
        guard let document = PasteLoader.document(from: text, title: nil) else {
            return .failure(.empty)
        }
        telemetry.record(TelemetryName.planReady, fields: [
            "source": EntrySource.rawText.rawValue,
            "words": String(document.plan.spokenWords),
            "thread": Ingest.threadTag,
        ])
        return .success(document)
    }
}
