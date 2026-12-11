import CryptoKit
import Dispatch
import Foundation
import os
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI
import XCTest

/// Release stage gate over the committed corpus.
///
/// One aggregate test per gated arm is rendered into the XCTest baseline. The
/// per-article tests and the reference-only arms are exported for the report
/// but are not rendered, so they never fail the native gate.
/// Shared setup and measurement for the generated matrix in
/// `StagePerformanceTests.generated.swift`.
class StagePerformanceHarness: XCTestCase {
    private static let defaultIterations = 20
    /// Sub-millisecond and store-backed arms need more samples and one untimed
    /// pass. At 20 samples a scheduler or cache stall dominates the relative
    /// standard deviation without changing the operation being measured.
    private static let corpus = ["027-hn", "095-sciencedaily", "004-averages", "005-great-work"]
    /// Uniform measured iterations for every journey test, after one untimed
    /// warmup journey. The journey total stays derived downstream as
    /// extract + plan + sha256 + save + seed.
    private static let journeyIterations = 50
    private static let journeySegments = ["extract", "plan", "sha256", "save", "seed"]
    private static let signposter = OSSignposter(subsystem: "app.readlater", category: "ttfw")

    enum Arm: String {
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

    // MARK: - Measurement

    private static func iterations(for arm: Arm) -> Int {
        switch arm {
        case .record:
            return 200
        case .invariant, .sha256, .save:
            return 100
        case .library:
            return 50
        default:
            return defaultIterations
        }
    }

    private static func needsWarmup(_ arm: Arm) -> Bool {
        switch arm {
        case .invariant, .sha256, .save, .library, .record:
            return true
        default:
            return false
        }
    }

    func measure(_ arm: Arm, fixture label: String? = nil) throws {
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

        if Self.needsWarmup(arm) {
            for fixture in selected {
                _ = Self.work(arm, fixture: fixture)
            }
        }

        let options = XCTMeasureOptions()
        options.iterationCount = Self.iterations(for: arm)
        measure(metrics: [XCTClockMetric()], options: options) {
            for fixture in selected {
                let result = Self.work(arm, fixture: fixture)
                XCTAssertGreaterThanOrEqual(result, 0, "\(arm.rawValue) failed on \(fixture.label)")
            }
        }
    }

    /// One measured journey per fixture: extract, plan, sha256, save and seed
    /// in sequence on one fixture. Each segment emits one
    /// matched signpost interval per iteration, measured as its own
    /// `XCTOSSignpostMetric` under the launch signpost subsystem and category.
    func measureJourney(fixture label: String) throws {
        let fixtures = try makeFixtures()
        defer {
            for fixture in fixtures {
                try? FileManager.default.removeItem(at: fixture.directory)
            }
        }
        let selected = fixtures.filter { $0.label == label }
        XCTAssertEqual(selected.count, 1, "journey fixture \(label) is missing")
        guard let fixture = selected.first else {
            return
        }

        let warmupFailures = Self.journey(fixture: fixture)
        XCTAssertTrue(
            warmupFailures.isEmpty,
            "journey warmup failed on \(label): \(warmupFailures.joined(separator: "; "))"
        )
        guard warmupFailures.isEmpty else {
            return
        }

        let metrics: [XCTMetric] = Self.journeySegments.map { segment in
            XCTOSSignpostMetric(
                subsystem: "app.readlater",
                category: "ttfw",
                name: segment
            )
        }
        let options = XCTMeasureOptions()
        options.iterationCount = Self.journeyIterations
        measure(metrics: metrics, options: options) {
            let failures = Self.journey(fixture: fixture)
            XCTAssertTrue(
                failures.isEmpty,
                "journey failed on \(label): \(failures.joined(separator: "; "))"
            )
        }
    }

    /// Runs the entry segments once, each inside one matched signpost
    /// interval. The interval ends before any failed segment is reported, so
    /// a throwing segment still leaves a matched begin/end pair per iteration.
    private static func journey(fixture: Fixture) -> [String] {
        var failures: [String] = []

        let extractState = signposter.beginInterval("extract", id: signposter.makeSignpostID())
        let extracted = try? SwiftSoupExtractor().extract(
            html: fixture.html,
            source: fixture.page.url.absoluteString,
            httpStatus: 200
        )
        signposter.endInterval("extract", extractState)
        guard let blocks = extracted?.blocks, !blocks.isEmpty else {
            return ["extract produced no blocks"]
        }

        let planState = signposter.beginInterval("plan", id: signposter.makeSignpostID())
        let sentences = SpokenPlanBuilder.build(
            blocks: blocks,
            source: "benchmark",
            sourceSHA256: ""
        ).sentenceCount
        signposter.endInterval("plan", planState)
        if sentences <= 0 {
            failures.append("plan produced no sentences")
        }

        let shaState = signposter.beginInterval("sha256", id: signposter.makeSignpostID())
        let digestCount = Data(SHA256.hash(data: Data(fixture.html.utf8))).count
        signposter.endInterval("sha256", shaState)
        if digestCount != 32 {
            failures.append("sha256 produced \(digestCount) bytes")
        }

        let saveState = signposter.beginInterval("save", id: signposter.makeSignpostID())
        let saved = (try? fixture.store.save(document: fixture.document)) != nil
        signposter.endInterval("save", saveState)
        if !saved {
            failures.append("save failed")
        }

        let seedState = signposter.beginInterval("seed", id: signposter.makeSignpostID())
        let words = ReaderSeed(
            document: fixture.document,
            savedWordIndex: nil
        ).spoken.totalWords
        signposter.endInterval("seed", seedState)
        if words <= 0 {
            failures.append("seed produced no words")
        }

        return failures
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
        // Proof-only slowdown for #127: dispatch-only branch, never merged.
        // A wall-clock spin adds a near-constant delay per call, so the
        // within-run scale stays put and the verdict is regression, not
        // variance (the sleep version jittered into variance).
        let spinStart = ContinuousClock.now
        while ContinuousClock.now < spinStart + .milliseconds(30) {}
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
