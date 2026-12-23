import Foundation
import Testing
@testable import ReadLaterCore

struct BlockPlanContractTests {
    private static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func decode(_ json: String) throws -> BlockPlan {
        try JSONDecoder().decode(BlockPlan.self, from: Data(json.utf8))
    }

    @Test func goldenV1FixtureDecodes() throws {
        let url = Self.repoRoot.appendingPathComponent("contracts/fixtures/block-plan.valid.json")
        let plan = try JSONDecoder().decode(BlockPlan.self, from: Data(contentsOf: url))
        #expect(plan.schemaVersion == 1)
        #expect(plan.sentenceCount == 4)
        #expect(plan.spokenWords == 13)
        #expect(plan.blocks.count > 0)
    }

    @Test func pipelinePlanDecodes() throws {
        let url = Self.repoRoot.appendingPathComponent("fixtures/pages/004-averages.blockplan.json")
        let plan = try JSONDecoder().decode(BlockPlan.self, from: Data(contentsOf: url))
        #expect(plan.schemaVersion == 1)
        #expect(plan.blocks.count == 68)
    }

    @Test func missingVersionReadsAsVersionOne() throws {
        let plan = try decode("""
        {"source": "a.html", "source_sha256": "x", "sentence_count": 0,
         "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
        """)
        #expect(plan.schemaVersion == 1)
    }

    @Test func unknownKeysAreIgnored() throws {
        let plan = try decode("""
        {"version": 1, "source": "a.html", "source_sha256": "x", "sentence_count": 0,
         "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": [],
         "field_from_a_later_build": {"anything": true}}
        """)
        #expect(plan.source == "a.html")
    }

    @Test func newerVersionIsRejectedWithAMessage() throws {
        #expect {
            _ = try decode("""
            {"version": 2, "source": "a.html", "source_sha256": "x", "sentence_count": 0,
             "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
            """)
        } throws: { error in
            guard case DecodingError.dataCorrupted(let context) = error else { return false }
            return context.codingPath.last?.stringValue == "version"
                && context.debugDescription.contains("newer than supported version 1")
        }
        #expect {
            _ = try decode("""
            {"schema_version": 2, "source": "a.html", "source_sha256": "x", "sentence_count": 0,
             "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
            """)
        } throws: { error in
            guard case DecodingError.dataCorrupted(let context) = error else { return false }
            return context.codingPath.last?.stringValue == "schema_version"
                && context.debugDescription.contains("newer than supported version 1")
        }
    }

    @Test func zeroSchemaVersionIsRejected() throws {
        #expect {
            _ = try decode("""
            {"schema_version": 0, "source": "a.html", "source_sha256": "x", "sentence_count": 0,
             "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
            """)
        } throws: { error in
            guard case DecodingError.dataCorrupted(let context) = error else { return false }
            return context.codingPath.last?.stringValue == "schema_version"
                && context.debugDescription.contains("older than supported version 1")
        }
        #expect {
            _ = try decode("""
            {"version": 0, "source": "a.html", "source_sha256": "x", "sentence_count": 0,
             "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
            """)
        } throws: { error in
            guard case DecodingError.dataCorrupted(let context) = error else { return false }
            return context.codingPath.last?.stringValue == "version"
                && context.debugDescription.contains("older than supported version 1")
        }
        #expect {
            _ = try decode("""
            {"schema_version": null, "version": 0, "source": "a.html", "source_sha256": "x",
             "sentence_count": 0, "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
            """)
        } throws: { error in
            guard case DecodingError.dataCorrupted(let context) = error else { return false }
            return context.codingPath.last?.stringValue == "version"
                && context.debugDescription.contains("older than supported version 1")
        }
    }

    @Test func confidenceClampsToUnitRange() throws {
        let high = try decode("""
        {"schema_version": 1, "source": "a.html", "source_sha256": "x",
         "sentence_count": 0, "spoken_words": 0, "validation_failures": 0,
         "blocks": [{"id": 0, "kind": "prose", "confidence": 1.4, "reason": "p", "text": "Hi."}],
         "skipped": [{"block_id": 0, "kind": "figure", "confidence": 9.0, "reason": "f", "words": 3}]}
        """)
        #expect(high.blocks.first?.confidence == 1.0)
        #expect(high.blocks.first?.lowConfidence == false)
        #expect(high.skipped.first?.confidence == 1.0)
        let low = try decode("""
        {"schema_version": 1, "source": "a.html", "source_sha256": "x",
         "sentence_count": 0, "spoken_words": 0, "validation_failures": 0,
         "blocks": [{"id": 0, "kind": "prose", "confidence": -0.5, "reason": "p", "text": "Hi."}],
         "skipped": []}
        """)
        #expect(low.blocks.first?.confidence == 0.0)
        #expect(low.blocks.first?.lowConfidence == true)
        let built = Block(id: 0, kind: .prose, confidence: 1.4, reason: "p", text: "Hi.")
        #expect(built.confidence == 1.0)
        let skipped = SkippedBlock(blockID: 0, kind: .figure, confidence: -0.5, reason: "f", words: 3)
        #expect(skipped.confidence == 0.0)
        let coerced = try decode("""
        {"schema_version": 1, "source": "a.html", "source_sha256": "x",
         "sentence_count": 0, "spoken_words": 0, "validation_failures": 0,
         "blocks": [{"id": 0, "kind": "prose", "confidence": 1.0, "reason": "p", "text": "Hi.", "lowConfidence": true}],
         "skipped": []}
        """)
        #expect(coerced.blocks.first?.lowConfidence == false)
        let overrideKept = Block(id: 1, kind: .prose, confidence: 0.1, reason: "p", text: "Hi.", lowConfidence: false)
        #expect(overrideKept.lowConfidence == false)
    }

    @Test func skippedWordsAndSentencesClampToZero() throws {
        let plan = try decode("""
        {"schema_version": 1, "source": "a.html", "source_sha256": "x",
         "sentence_count": 0, "spoken_words": 0, "validation_failures": 0,
         "blocks": [{"id": 0, "kind": "prose", "confidence": 0.9, "reason": "p", "text": "Hi.",
           "spoken": [{"offset": -3, "length": -2, "text": "Hi."}]}],
         "skipped": [{"block_id": 0, "kind": "figure", "confidence": 0.9, "reason": "f", "words": -5}]}
        """)
        #expect(plan.skipped.first?.words == 0)
        #expect(plan.blocks.first?.spoken.first?.offset == 0)
        #expect(plan.blocks.first?.spoken.first?.length == 0)
        let builtSentence = Sentence(offset: -3, length: -2, text: "Hi.")
        #expect(builtSentence.offset == 0)
        #expect(builtSentence.length == 0)
        let builtSkipped = SkippedBlock(blockID: 0, kind: .figure, confidence: 0.9, reason: "f", words: -5)
        #expect(builtSkipped.words == 0)
    }

    @Test func nullBlocksHealToEmpty() throws {
        let plan = try decode("""
        {"schema_version": 1, "source": "a.html", "source_sha256": "x",
         "sentence_count": 0, "spoken_words": 0, "validation_failures": 0,
         "blocks": null, "skipped": null}
        """)
        #expect(plan.blocks.isEmpty)
        #expect(plan.skipped.isEmpty)
    }

    @Test func nullCountsHealToZero() throws {
        let plan = try decode("""
        {"schema_version": 1, "source": "a.html", "source_sha256": "x",
         "sentence_count": null, "spoken_words": null, "validation_failures": null,
         "blocks": [], "skipped": []}
        """)
        #expect(plan.sentenceCount == 0)
        #expect(plan.spokenWords == 0)
        #expect(plan.validationFailures == 0)
    }

    @Test func blockIDsClampToZero() throws {
        let plan = try decode("""
        {"schema_version": 1, "source": "a.html", "source_sha256": "x",
         "sentence_count": 0, "spoken_words": 0, "validation_failures": 0,
         "blocks": [{"id": -1, "kind": "prose", "confidence": 0.9, "reason": "p", "text": "Hi."}],
         "skipped": [{"block_id": -2, "kind": "figure", "confidence": 0.9, "reason": "f", "words": 3}]}
        """)
        #expect(plan.blocks.first?.id == 0)
        #expect(plan.skipped.first?.blockID == 0)
        #expect(Block(id: -1, kind: .prose, confidence: 0.9, reason: "p", text: "Hi.").id == 0)
        #expect(SkippedBlock(blockID: -2, kind: .figure, confidence: 0.9, reason: "f", words: 3).blockID == 0)
    }

    @Test func memberwiseCountsClampToZero() throws {
        let plan = BlockPlan(extractorVersion: -1, source: "a", sourceSHA256: "x", sentenceCount: -3,
                             spokenWords: -1, validationFailures: -2,
                             blocks: [], skipped: [])
        #expect(plan.sentenceCount == 0)
        #expect(plan.spokenWords == 0)
        #expect(plan.validationFailures == 0)
        #expect(plan.extractorVersion == 0)
        #expect(Block(id: 0, kind: .prose, confidence: .nan, reason: "p", text: "Hi.").confidence == 0)
    }

    @Test func schemaVersionAliasPrefersNewKey() throws {
        let conflict = try decode("""
        {"schema_version": 1, "version": 0, "source": "a.html", "source_sha256": "x",
         "sentence_count": 0, "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
        """)
        #expect(conflict.schemaVersion == 1)
        #expect {
            _ = try decode("""
            {"version": 0, "source": "a.html", "source_sha256": "x",
             "sentence_count": 0, "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
            """)
        } throws: { _ in true }
    }

    @Test func elementNullsHeal() throws {
        let plan = try decode("""
        {"schema_version": 1, "source": "a.html", "source_sha256": "x",
         "sentence_count": 0, "spoken_words": 0, "validation_failures": 0,
         "blocks": [null, {"id": null, "kind": "prose", "confidence": null, "reason": "p", "text": "Hi.",
           "spoken": [null, {"offset": null, "length": null, "text": "Hi."}]}],
         "skipped": [null, {"block_id": null, "kind": "figure", "confidence": null, "reason": "f", "words": null}]}
        """)
        #expect(plan.blocks.count == 1)
        #expect(plan.blocks.first?.id == 0)
        #expect(plan.blocks.first?.confidence == 0.0)
        #expect(plan.blocks.first?.lowConfidence == true)
        #expect(plan.blocks.first?.spoken.count == 1)
        #expect(plan.skipped.count == 1)
        #expect(plan.skipped.first?.words == 0)
        #expect {
            _ = try decode("""
            {"schema_version": 1, "source": "a.html", "source_sha256": "x",
             "sentence_count": 0, "spoken_words": 0, "validation_failures": 0,
             "blocks": [{"id": 0, "kind": "prose", "confidence": 0.9, "reason": "p", "text": null}],
             "skipped": []}
            """)
        } throws: { _ in true }
    }

    @Test func memberwiseSchemaVersionFloorsAtOne() throws {
        #expect(BlockPlan(schemaVersion: -5, source: "a", sourceSHA256: "x", blocks: []).schemaVersion == 1)
        #expect(BlockPlan(schemaVersion: 99, source: "a", sourceSHA256: "x", blocks: []).schemaVersion == BlockPlan.currentVersion)
    }

    @Test func negativeCountsClampToZero() throws {
        let negSentence = try decode("""
        {"schema_version": 1, "sentence_count": -1, "source": "a.html", "source_sha256": "x",
         "spoken_words": 5, "validation_failures": 0, "blocks": [], "skipped": []}
        """)
        #expect(negSentence.sentenceCount == 0)
        #expect(negSentence.spokenWords == 5)
        let negSpoken = try decode("""
        {"schema_version": 1, "sentence_count": 0, "source": "a.html", "source_sha256": "x",
         "spoken_words": -1, "validation_failures": 0, "blocks": [], "skipped": []}
        """)
        #expect(negSpoken.spokenWords == 0)
        let negFailures = try decode("""
        {"schema_version": 1, "sentence_count": 0, "source": "a.html", "source_sha256": "x",
         "spoken_words": 0, "validation_failures": -1, "blocks": [], "skipped": []}
        """)
        #expect(negFailures.validationFailures == 0)
    }

    @Test func negativeExtractorVersionClampsToZero() throws {
        let plan = try decode("""
        {"version": 1, "extractor_version": -1, "source": "a.html", "source_sha256": "x",
         "sentence_count": 0, "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
        """)
        #expect(plan.extractorVersion == 0)
    }

    @Test func wrongTypedSchemaVersionThrowsTypeMismatch() throws {
        #expect {
            _ = try decode("""
            {"schema_version": "1", "source": "a.html", "source_sha256": "x",
             "sentence_count": 0, "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
            """)
        } throws: { error in
            guard case DecodingError.typeMismatch(_, let context) = error else { return false }
            return context.codingPath.last?.stringValue == "schema_version"
        }
        #expect {
            _ = try decode("""
            {"schema_version": 1, "extractor_version": "0", "source": "a.html", "source_sha256": "x",
             "sentence_count": 0, "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
            """)
        } throws: { error in
            guard case DecodingError.typeMismatch(_, let context) = error else { return false }
            return context.codingPath.last?.stringValue == "extractor_version"
        }
    }

    @Test func roundTripKeepsTheContractKeys() throws {
        let plan = try decode("""
        {"version": 1, "source": "a.html", "source_sha256": "abc", "sentence_count": 2,
         "spoken_words": 5, "validation_failures": 0, "blocks": [], "skipped": []}
        """)
        let data = try JSONEncoder().encode(plan)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["source_sha256"] as? String == "abc")
        #expect(object["spoken_words"] as? Int == 5)
    }

    @Test func writerEmitsSchemaVersionPlusLegacyAlias() throws {
        let data = try JSONEncoder().encode(makePlanForKeys())
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["schema_version"] as? Int == 1)
        #expect(object["version"] as? Int == 1)
        #expect(object["extractor_version"] as? Int == BlockPlan.currentExtractorVersion)
    }

    @Test func schemaVersionKeyDecodes() throws {
        let plan = try decode("""
        {"schema_version": 1, "source": "a.html", "source_sha256": "abc", "sentence_count": 0,
         "spoken_words": 0, "validation_failures": 0, "blocks": [], "skipped": []}
        """)
        #expect(plan.schemaVersion == 1)
    }

    @Test func additiveFieldsDecodeAndRoundTrip() throws {
        let plan = try decode("""
        {"version": 1, "source": "a.html", "source_sha256": "abc", "sentence_count": 1,
         "spoken_words": 3, "validation_failures": 0,
         "diagnostics": {"footnote-orphan-marker": 1, "footnote-orphan-body": 0, "footnote-ambiguous": 0},
         "blocks": [{"id": 0, "kind": "list", "confidence": 0.9, "reason": "li",
           "text": "First item here.", "children": [], "spoken": [], "lowConfidence": false,
           "marks": [{"kind": "link", "offset": 0, "length": 5, "href": "https://example.com/x"}],
           "urls": ["https://example.com/x"], "ordinal": 1,
           "anchor_id": "item1"}],
         "skipped": []}
        """)
        let block = try #require(plan.blocks.first)
        #expect(block.marks?.first?.kind == .link)
        #expect(block.marks?.first?.href == "https://example.com/x")
        #expect(block.urls == ["https://example.com/x"])
        #expect(block.ordinal == 1)
        #expect(block.caption == nil)
        #expect(block.anchorID == "item1")
        #expect(plan.diagnostics?["footnote-orphan-marker"] == 1)
        let data = try JSONEncoder().encode(plan)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let blocks = try #require(object["blocks"] as? [[String: Any]])
        #expect(blocks[0]["ordinal"] as? Int == 1)
        #expect(object["diagnostics"] as? [String: Int] == ["footnote-orphan-marker": 1, "footnote-orphan-body": 0, "footnote-ambiguous": 0])
    }

    @Test func missingAdditiveFieldsDefaultToNil() throws {
        let plan = try decode("""
        {"version": 1, "source": "a.html", "source_sha256": "abc", "sentence_count": 0,
         "spoken_words": 0, "validation_failures": 0,
         "blocks": [{"id": 0, "kind": "prose", "confidence": 0.9, "reason": "p",
           "text": "Plain.", "children": [], "spoken": [], "lowConfidence": false}],
         "skipped": []}
        """)
        let block = try #require(plan.blocks.first)
        #expect(block.marks == nil)
        #expect(block.urls == nil)
        #expect(block.ordinal == nil)
        #expect(block.caption == nil)
        #expect(block.anchorID == nil)
        #expect(plan.diagnostics == nil)
    }
}

private func makePlanForKeys() -> BlockPlan {
    BlockPlan(
        extractorVersion: BlockPlan.currentExtractorVersion,
        source: "a.html", sourceSHA256: "abc", blocks: [])
}
