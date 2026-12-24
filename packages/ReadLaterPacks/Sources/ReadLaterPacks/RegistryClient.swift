import Foundation

public enum RegistryClient {
    public static let defaultBaseURL = URL(
        string: "https://pub-2965e1ed8e124382ae9d91ea1e8637ce.r2.dev"
    )!
    public static let packID = "dictionary.en-zh-HK.lexical"

    public typealias FetchData = @Sendable (URL) async throws -> Data

    public static func manifestURL(baseURL: URL = defaultBaseURL, id: String = packID) -> URL {
        baseURL
            .appendingPathComponent("packs")
            .appendingPathComponent(id)
            .appendingPathComponent("manifest.json")
    }

    public static func archiveURL(baseURL: URL = defaultBaseURL, manifest: PackManifest) -> URL {
        baseURL
            .appendingPathComponent("packs")
            .appendingPathComponent(manifest.id)
            .appendingPathComponent(manifest.version)
            .appendingPathComponent("\(manifest.id).pack.gz")
    }

    public static func fetchManifest(
        id: String = packID,
        baseURL: URL = defaultBaseURL,
        fetch: FetchData
    ) async throws -> PackManifest {
        let data = try await fetch(manifestURL(baseURL: baseURL, id: id))
        return try JSONDecoder().decode(PackManifest.self, from: data)
    }
}
