import Foundation
import SwiftSoup

public enum ContentRoot {
    static let chromeWords: [String] = [
        "combx", "comment", "community", "disqus", "extra", "footer", "foot",
        "gdpr", "header", "legends", "menu", "related", "remark", "replies",
        "rss", "shoutbox", "sidebar", "skyscraper", "social", "sponsor",
        "supplemental", "ad-break", "agegate", "pagination", "pager", "popup",
        "banner", "breadcrumb", "masthead", "nav", "share", "shopping", "tags",
        "tool", "widget", "promo", "outbrain", "hidden",
    ]

    static let contentWords: [String] = [
        "article", "body", "content", "entry", "main", "page", "post",
        "text", "blog", "story",
    ]

    static let skipTags: Set<String> = [
        "html", "body", "head", "title", "script", "style", "link", "meta",
        "nav", "aside", "footer", "header", "form", "iframe", "svg", "button",
        "input", "select", "textarea",
    ]

    public static func roots(in body: Element) -> [Element] {
        var scores: [ObjectIdentifier: Double] = [:]
        var elements: [ObjectIdentifier: Element] = [:]

        func addScore(_ element: Element, _ score: Double) throws {
            if element === body || skipTags.contains(element.tagNameNormal()) { return }
            let key = ObjectIdentifier(element)
            let weight = classWeight(of: element)
            if scores[key] == nil {
                scores[key] = weight
                elements[key] = element
            }
            scores[key]! += score
        }

        let scored = (try? body.select("p, td, pre, div, section, article, blockquote")) ?? Elements()
        for node in scored {
            let tag = node.tagNameNormal()
            if skipTags.contains(tag) { continue }
            if isUnlikely(node) { continue }
            let text = normalise((try? node.text()) ?? "")
            let chars = text.count
            if chars < 25 { continue }
            let commas = text.filter { $0 == "," || $0 == "，" || $0 == "。" }.count
            let score = 1.0 + Double(commas) + Double(min(chars / 100, 3))
            try? addScore(node, score)
            if let parent = node.parent() { try? addScore(parent, score) }
            if let grandparent = node.parent()?.parent() { try? addScore(grandparent, score / 2) }
        }

        guard let best = scores.max(by: { $0.value < $1.value }),
              best.value > 0,
              var top = elements[best.key]
        else {
            return [body]
        }

        var topScore = best.value
        let threshold = topScore / 3
        while let parent = top.parent(), parent != body, let parentScore = scores[ObjectIdentifier(parent)] {
            if parentScore < threshold { break }
            if parentScore > topScore {
                top = parent
                topScore = parentScore
                break
            }
            top = parent
            topScore = parentScore
        }

        var roots = [top]
        if let siblings = top.parent()?.children().array() {
            for sibling in siblings where sibling != top {
                if skipTags.contains(sibling.tagNameNormal()) { continue }
                if isUnlikely(sibling) { continue }
                let tag = sibling.tagNameNormal()
                if ["h1", "h2", "h3", "h4", "h5", "h6"].contains(tag) {
                    if !normalise((try? sibling.text()) ?? "").isEmpty {
                        roots.append(sibling)
                    }
                    continue
                }
                if tag == "figure" || tag == "img" {
                    let hasImg = tag == "img" || !(((try? sibling.select("img")) ?? Elements()).isEmpty())
                    let text = normalise((try? sibling.text()) ?? "")
                    if hasImg || text.count >= 40 {
                        roots.append(sibling)
                    }
                    continue
                }
                if ["ul", "ol", "dl"].contains(tag) {
                    let text = normalise((try? sibling.text()) ?? "")
                    let items = ((try? sibling.select("li, dt, dd")) ?? Elements())
                        .array()
                        .filter {
                            !normalise((try? $0.text()) ?? "").isEmpty
                        }
                        .count
                    if (items >= 2 || text.count >= 40) && linkDensity(of: sibling) < 0.5 {
                        roots.append(sibling)
                    }
                    continue
                }
                if tag == "table" || ((try? sibling.attr("role")) ?? "").lowercased() == "table" {
                    if normalise((try? sibling.text()) ?? "").count >= 40 {
                        roots.append(sibling)
                    }
                    continue
                }
                let siblingScore = scores[ObjectIdentifier(sibling)] ?? 0
                if siblingScore >= topScore * 0.2 {
                    roots.append(sibling)
                    continue
                }
                if sibling.tagNameNormal() == "p" {
                    let text = normalise((try? sibling.text()) ?? "")
                    if text.count > 80 && linkDensity(of: sibling) < 0.25 && endsSentence(text) {
                        roots.append(sibling)
                    }
                }
            }
            let order = siblings.map { ObjectIdentifier($0) }
            roots.sort {
                (order.firstIndex(of: ObjectIdentifier($0)) ?? 0)
                    < (order.firstIndex(of: ObjectIdentifier($1)) ?? 0)
            }
        }
        return roots
    }

    static func classWeight(of element: Element) -> Double {
        let signature = ["class", "id"].compactMap { try? element.attr($0) }.joined(separator: " ").lowercased()
        if signature.isEmpty { return 0 }
        var weight = 0.0
        for word in contentWords where signature.contains(word) { weight += 25 }
        for word in chromeWords where signature.contains(word) { weight -= 25 }
        return weight
    }

    static func isUnlikely(_ element: Element) -> Bool {
        let tag = element.tagNameNormal()
        if skipTags.contains(tag) { return true }
        if element.hasAttr("hidden") || element.hasAttr("aria-hidden") { return true }
        if let role = try? element.attr("role") {
            let lowered = role.lowercased()
            if lowered == "navigation" || lowered == "banner" || lowered == "complementary" { return true }
        }
        let signature = (["class", "id"].compactMap { try? element.attr($0) }.joined(separator: " ")).lowercased()
        guard !signature.isEmpty else { return false }
        return chromeWords.contains { signature.contains($0) }
    }

    static func linkDensity(of element: Element) -> Double {
        let text = normalise((try? element.text()) ?? "")
        guard !text.isEmpty else { return 0 }
        let links = (try? element.select("a")) ?? Elements()
        var linked = 0
        for link in links { linked += ((try? link.text()) ?? "").count }
        return Double(linked) / Double(text.count)
    }

    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return last == "." || last == "!" || last == "?" || last == ":" || last == "…"
    }

    static func normalise(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
