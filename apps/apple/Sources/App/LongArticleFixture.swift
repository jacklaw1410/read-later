#if DEVELOPER
import Foundation
import ReadLaterCore
import ReadLaterUI

enum EntryFixture: String, Equatable, Sendable {
    case longArticleFixture = "long-article-fixture"

    var url: URL { LongArticleFixture.url }
    var html: String { LongArticleFixture.html }
}

enum LongArticleFixture {
    static let title = "Long Article Performance Fixture"
    static let blockCount = 480
    static let url = URL(string: "https://fixture.readlater.invalid/long-article-fixture")!

    private static let paragraph = """
        The layout remembers each paragraph and keeps the next one ready while the voice moves \
        forward. A long page should present its first screen quickly without waiting for the rest \
        of the article to settle. The reader holds its place, measures the loaded blocks, and lets \
        the first frame arrive before the remaining work resumes in the background.
        """

    static let html: String = {
        var out = """
            <!doctype html>
            <html lang="en">
            <head>
              <meta charset="utf-8">
              <title>\(title)</title>
            </head>
            <body>
              <header><nav><a href="/">Home</a><a href="/archive">Archive</a></nav></header>
              <main><article>
            """
        for _ in 0 ..< blockCount {
            out += "<p>\(paragraph)</p>\n"
        }
        out += """
              </article></main>
              <footer>Read Later performance fixture</footer>
            </body>
            </html>
            """
        return out
    }()
}

struct EntryFixturePageFetcher: PageFetching {
    let fixture: EntryFixture
    let telemetry: TelemetryHub
    var maximumBytes = 8 << 20

    func fetch(_ url: URL) async throws -> FetchedPage {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw PageFetchError.notHTTP
        }
        guard url.host == fixture.url.host, url.path == fixture.url.path else {
            throw PageFetchError.offline("no local fixture for \(url.absoluteString)")
        }
        let host = url.host ?? url.absoluteString
        telemetry.record(TelemetryName.fetchStart, fields: ["host": host])
        telemetry.record(TelemetryName.fetchHeaders, fields: ["status": "200", "host": host])
        let data = Data(fixture.html.utf8)
        telemetry.record(TelemetryName.fetchBodyDone, fields: [
            "status": "200",
            "bytes": String(data.count),
        ])
        guard data.count <= maximumBytes else {
            throw PageFetchError.tooLarge(data.count)
        }
        let html = String(decoding: data, as: UTF8.self)
        return FetchedPage(html: html, status: 200, url: url)
    }
}
#endif
