import CryptoKit
import Dispatch
import Foundation
import os
import ReadLaterCore
import ReadLaterStore
import ReadLaterUI
import XCTest

class StagePerformanceHarness: XCTestCase {
    private static let defaultIterations = 20
    private static let corpus = ["long-article-480"]
    private static let journeyIterations = 50
    static let journeySegments = [
        "reader.extract", "reader.plan", "reader.invariant", "reader.save", "reader.record",
        "reader.read", "reader.library",
    ]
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

    struct Fixture {
        let label: String
        let html: String
        let page: FetchedPage
        let blocks: [Block]
        let document: ReadLaterCore.Document
        let store: Store
        let telemetry: TelemetryHub
        let directory: URL
    }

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

        var metrics: [XCTMetric] = [XCTClockMetric()]
        metrics.append(contentsOf: Self.journeySegments.map { segment in
            XCTOSSignpostMetric(
                subsystem: "app.readlater",
                category: "ttfw",
                name: segment
            )
        })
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

    static func journey(fixture: Fixture) -> [String] {
        var failures: [String] = []

        let extractState = signposter.beginInterval(
            "reader.extract",
            id: signposter.makeSignpostID()
        )
        let extracted = try? SwiftSoupExtractor().extract(
            html: fixture.html,
            source: fixture.page.url.absoluteString,
            httpStatus: 200
        )
        signposter.endInterval("reader.extract", extractState)
        let blocks: [Block]
        if let extractedBlocks = extracted?.blocks, !extractedBlocks.isEmpty {
            blocks = extractedBlocks
        } else {
            failures.append("extract produced no blocks")
            blocks = fixture.blocks
        }

        let planState = signposter.beginInterval("reader.plan", id: signposter.makeSignpostID())
        let sourceSHA256 = SHA256.hash(data: Data(fixture.html.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let plan = SpokenPlanBuilder.build(
            blocks: blocks,
            source: "benchmark",
            sourceSHA256: sourceSHA256
        )
        signposter.endInterval("reader.plan", planState)
        if plan.sentenceCount <= 0 {
            failures.append("plan produced no sentences")
        }

        let invariantState = signposter.beginInterval(
            "reader.invariant",
            id: signposter.makeSignpostID()
        )
        let violations = SpokenPlanInvariant.violations(in: plan.blocks).count
        signposter.endInterval("reader.invariant", invariantState)
        if violations > 0 {
            failures.append("invariant produced \(violations) violations")
        }

        let saveState = signposter.beginInterval("reader.save", id: signposter.makeSignpostID())
        let saved = (try? fixture.store.save(document: fixture.document)) != nil
        signposter.endInterval("reader.save", saveState)
        if !saved {
            failures.append("save failed")
        }

        let recordState = signposter.beginInterval("reader.record", id: signposter.makeSignpostID())
        fixture.telemetry.record("reader.record", fields: ["arm": "record"])
        signposter.endInterval("reader.record", recordState)

        let readState = signposter.beginInterval("reader.read", id: signposter.makeSignpostID())
        let readBlocks = ingress(fixture.page, telemetry: fixture.telemetry)?
            .plan.blocks.count ?? -1
        signposter.endInterval("reader.read", readState)
        if readBlocks <= 0 {
            failures.append("read produced no document")
        }

        let libraryState = signposter.beginInterval("reader.library", id: signposter.makeSignpostID())
        let libraryWords: Int
        if let stored = try? fixture.store.document(id: fixture.document.id),
           (try? fixture.store.save(document: stored)) != nil {
            libraryWords = ReaderSeed(
                document: stored,
                savedWordIndex: nil
            ).spoken.totalWords
        } else {
            libraryWords = -1
        }
        signposter.endInterval("reader.library", libraryState)
        if libraryWords <= 0 {
            failures.append("library produced no words")
        }

        return failures
    }

    func makeFixtures() throws -> [Fixture] {
        var fixtures: [Fixture] = []
        for label in Self.corpus {
            let html = EntryFixture.longArticleFixture.html
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("stage-benchmark-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let telemetry = TelemetryHub(directory: directory)
            let page = FetchedPage(
                html: html,
                status: 200,
                url: EntryFixture.longArticleFixture.url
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
            fixture.telemetry.record("reader.record", fields: ["arm": "record"])
            return 1
        case .read:
            return Self.ingress(fixture.page, telemetry: fixture.telemetry)?
                .plan.blocks.count ?? -1
        }
    }
}

class JourneyPerformanceHarness: StagePerformanceHarness {}
