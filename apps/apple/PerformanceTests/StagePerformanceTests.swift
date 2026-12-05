import CryptoKit
import Dispatch
import Foundation
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI
import XCTest

/// Release stage gate over the committed corpus.
///
/// One aggregate test per gated arm is rendered into the XCTest baseline. The
/// per-article tests and the reference-only arms are exported for the report
/// but are not rendered, so they never fail the native gate.
final class StagePerformanceTests: XCTestCase {
    private static let iterations = 20
    private static let corpus = ["027-hn", "095-sciencedaily", "004-averages", "005-great-work"]

    private enum Arm: String {
        case extract
        case plan
        case invariant
        case sha256
        case save
        case seed
        case library
        case record
        case read
    }

    private struct Fixture {
        let label: String
        let html: String
        let page: FetchedPage
        let blocks: [Block]
        let document: ReadLaterCore.Document
        let store: Store
        let telemetry: TelemetryHub
        let directory: URL
    }

    /// A concurrent read arm needs a small box for the synchronous XCTest
    /// measurement block.
    private final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value

        init(_ value: Value) {
            stored = value
        }

        func set(_ value: Value) {
            lock.lock()
            stored = value
            lock.unlock()
        }

        func get() -> Value {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    // MARK: - Gated aggregate arms

    func testAggregateExtract() throws { try measure(.extract) }
    func testAggregatePlan() throws { try measure(.plan) }
    func testAggregateInvariant() throws { try measure(.invariant) }
    func testAggregateSha256() throws { try measure(.sha256) }
    func testAggregateSave() throws { try measure(.save) }
    func testAggregateSeed() throws { try measure(.seed) }
    func testAggregateLibrary() throws { try measure(.library) }
    func testAggregateRecord() throws { try measure(.record) }

    // MARK: - Per-article rows

    func testExtract027Hn() throws { try measure(.extract, fixture: "027-hn") }
    func testExtract095Sciencedaily() throws { try measure(.extract, fixture: "095-sciencedaily") }
    func testExtract004Averages() throws { try measure(.extract, fixture: "004-averages") }
    func testExtract005GreatWork() throws { try measure(.extract, fixture: "005-great-work") }

    func testPlan027Hn() throws { try measure(.plan, fixture: "027-hn") }
    func testPlan095Sciencedaily() throws { try measure(.plan, fixture: "095-sciencedaily") }
    func testPlan004Averages() throws { try measure(.plan, fixture: "004-averages") }
    func testPlan005GreatWork() throws { try measure(.plan, fixture: "005-great-work") }

    func testInvariant027Hn() throws { try measure(.invariant, fixture: "027-hn") }
    func testInvariant095Sciencedaily() throws { try measure(.invariant, fixture: "095-sciencedaily") }
    func testInvariant004Averages() throws { try measure(.invariant, fixture: "004-averages") }
    func testInvariant005GreatWork() throws { try measure(.invariant, fixture: "005-great-work") }

    func testSha256027Hn() throws { try measure(.sha256, fixture: "027-hn") }
    func testSha256095Sciencedaily() throws { try measure(.sha256, fixture: "095-sciencedaily") }
    func testSha256004Averages() throws { try measure(.sha256, fixture: "004-averages") }
    func testSha256005GreatWork() throws { try measure(.sha256, fixture: "005-great-work") }

    func testSave027Hn() throws { try measure(.save, fixture: "027-hn") }
    func testSave095Sciencedaily() throws { try measure(.save, fixture: "095-sciencedaily") }
    func testSave004Averages() throws { try measure(.save, fixture: "004-averages") }
    func testSave005GreatWork() throws { try measure(.save, fixture: "005-great-work") }

    func testSeed027Hn() throws { try measure(.seed, fixture: "027-hn") }
    func testSeed095Sciencedaily() throws { try measure(.seed, fixture: "095-sciencedaily") }
    func testSeed004Averages() throws { try measure(.seed, fixture: "004-averages") }
    func testSeed005GreatWork() throws { try measure(.seed, fixture: "005-great-work") }

    // MARK: - Report-only rows and the read check

    func testLibrary027Hn() throws { try measure(.library, fixture: "027-hn") }
    func testLibrary095Sciencedaily() throws { try measure(.library, fixture: "095-sciencedaily") }
    func testLibrary004Averages() throws { try measure(.library, fixture: "004-averages") }
    func testLibrary005GreatWork() throws { try measure(.library, fixture: "005-great-work") }

    func testRecord027Hn() throws { try measure(.record, fixture: "027-hn") }
    func testRecord095Sciencedaily() throws { try measure(.record, fixture: "095-sciencedaily") }
    func testRecord004Averages() throws { try measure(.record, fixture: "004-averages") }
    func testRecord005GreatWork() throws { try measure(.record, fixture: "005-great-work") }

    func testAggregateRead() throws { try measure(.read) }
    func testRead027Hn() throws { try measure(.read, fixture: "027-hn") }
    func testRead095Sciencedaily() throws { try measure(.read, fixture: "095-sciencedaily") }
    func testRead004Averages() throws { try measure(.read, fixture: "004-averages") }
    func testRead005GreatWork() throws { try measure(.read, fixture: "005-great-work") }

    // MARK: - Measurement

    private func measure(_ arm: Arm, fixture label: String? = nil) throws {
        let fixtures = try makeFixtures()
        defer {
            for fixture in fixtures {
                try? FileManager.default.removeItem(at: fixture.directory)
            }
        }
        let selected = fixtures.filter { fixture in
            label.map { fixture.label == $0 } ?? true
        }
        XCTAssertEqual(selected.count, label == nil ? Self.corpus.count : 1)

        let options = XCTMeasureOptions()
        options.iterationCount = Self.iterations
        measure(metrics: [XCTClockMetric()], options: options) {
            for fixture in selected {
                let result = Self.work(arm, fixture: fixture)
                XCTAssertGreaterThanOrEqual(result, 0, "\(arm.rawValue) failed on \(fixture.label)")
            }
        }
    }

    private func makeFixtures() throws -> [Fixture] {
        let bundle = Bundle(for: Self.self)
        var fixtures: [Fixture] = []
        for label in Self.corpus {
            guard let url = bundle.url(forResource: label, withExtension: "html") else {
                XCTFail("fixture \(label).html is missing from the test bundle")
                continue
            }
            let html = try String(contentsOf: url, encoding: .utf8)
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("stage-benchmark-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let telemetry = TelemetryHub(directory: directory)
            let page = FetchedPage(
                html: html,
                status: 200,
                url: URL(string: "https://benchmark.invalid/\(label)")!
            )
            switch Self.ingress(page, telemetry: telemetry) {
            case .some(let document):
                let blocks = (try? SwiftSoupExtractor().extract(
                    html: html,
                    source: page.url.absoluteString,
                    httpStatus: 200
                ))?.blocks ?? []
                let store = try Store(
                    databaseURL: directory.appendingPathComponent("store.sqlite"),
                    device: "stage-benchmark",
                    telemetry: telemetry
                )
                try store.save(document: document)
                fixtures.append(Fixture(
                    label: label,
                    html: html,
                    page: page,
                    blocks: blocks,
                    document: document,
                    store: store,
                    telemetry: telemetry,
                    directory: directory
                ))
            case .none:
                XCTFail("fixture \(label) is not usable by the shipped extractor")
            }
        }
        return fixtures
    }

    private static func ingress(
        _ page: FetchedPage,
        telemetry: TelemetryHub
    ) -> ReadLaterCore.Document? {
        let box = Box<ReadLaterCore.Document?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            if case .success(let document) = await Ingest.document(
                from: page,
                telemetry: telemetry
            ) {
                box.set(document)
            }
            done.signal()
        }
        done.wait()
        return box.get()
    }

    private static func work(_ arm: Arm, fixture: Fixture) -> Int {
        switch arm {
        case .extract:
            return (try? SwiftSoupExtractor().extract(
                html: fixture.html,
                source: fixture.page.url.absoluteString,
                httpStatus: 200
            ))?.blocks.count ?? -1
        case .plan:
            return SpokenPlanBuilder.build(
                blocks: fixture.blocks,
                source: "benchmark",
                sourceSHA256: ""
            ).sentenceCount
        case .invariant:
            return SpokenPlanInvariant.violations(in: fixture.document.plan.blocks).count
        case .sha256:
            return Data(SHA256.hash(data: Data(fixture.html.utf8))).count
        case .save:
            return (try? fixture.store.save(document: fixture.document)) == nil ? -1 : 1
        case .seed:
            return ReaderSeed(
                document: fixture.document,
                savedWordIndex: nil
            ).spoken.totalWords
        case .library:
            guard let stored = try? fixture.store.document(id: fixture.document.id),
                  (try? fixture.store.save(document: stored)) != nil else {
                return -1
            }
            return ReaderSeed(document: stored, savedWordIndex: nil).spoken.totalWords
        case .record:
            fixture.telemetry.record("stage.record", fields: ["arm": "record"])
            return 1
        case .read:
            return Self.ingress(fixture.page, telemetry: fixture.telemetry)?
                .plan.blocks.count ?? -1
        }
    }
}
