import XCTest

import ReadLaterCore

/// The first real stage metric. It measures the shipped SwiftSoup extractor
/// over one committed fixture. Correctness runs outside the measured block so
/// parsing failures cannot hide inside a timing sample.
final class ExtractPerformanceTests: XCTestCase {
    private static let fixtureName = "005-great-work"
    private static let iterations = 20

    func testExtractPerformance() throws {
        let url = try XCTUnwrap(
            Bundle(for: Self.self).url(
                forResource: Self.fixtureName,
                withExtension: "html"
            ),
            "the benchmark fixture is missing from the test bundle"
        )
        let html = try String(contentsOf: url, encoding: .utf8)
        let source = "https://benchmark.invalid/\(Self.fixtureName).html"
        let extractor = SwiftSoupExtractor()

        let correctness = try extractor.extract(html: html, source: source, httpStatus: 200)
        XCTAssertFalse(
            correctness.blocks.isEmpty,
            "the shipped extractor must produce blocks for the benchmark fixture"
        )

        let options = XCTMeasureOptions()
        options.iterationCount = Self.iterations
        measure(metrics: [XCTClockMetric()], options: options) {
            do {
                _ = try extractor.extract(html: html, source: source, httpStatus: 200)
            } catch {
                XCTFail("extract failed inside the measured block: \(error)")
            }
        }
    }
}
