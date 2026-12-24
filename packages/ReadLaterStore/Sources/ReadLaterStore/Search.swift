import Foundation
import GRDB
import ReadLaterCore

public struct PhraseSearchResult: Sendable, Hashable {
    public var phrase: Phrase
    public var rank: Double

    public init(phrase: Phrase, rank: Double) {
        self.phrase = phrase
        self.rank = rank
    }
}

extension Store {
    public func searchPhrases(matching query: String, limit: Int = 50) throws -> [PhraseSearchResult] {
        guard let match = ftsMatchExpression(for: query) else { return [] }
        return try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT p.id AS id, p.word AS word, p.gloss AS gloss,
                       p.source AS source, p.created_at AS created_at,
                       bm25(phrase_ft) AS rank
                FROM phrase_ft JOIN phrase p ON p.rowid = phrase_ft.rowid
                WHERE phrase_ft MATCH ?
                ORDER BY rank LIMIT ?
                """, arguments: [match, limit])
            return try rows.map { row in
                PhraseSearchResult(phrase: try Store.decodePhrase(row: row), rank: row["rank"])
            }
        }
    }
}

func ftsMatchExpression(for query: String) -> String? {
    let terms = query.split(whereSeparator: \.isWhitespace).compactMap { part -> String? in
        let cleaned = String(String.UnicodeScalarView(
            part.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
        guard !cleaned.isEmpty else { return nil }
        return "\"\(cleaned.replacingOccurrences(of: "\"", with: "\"\""))\"*"
    }
    guard !terms.isEmpty else { return nil }
    return terms.joined(separator: " ")
}
