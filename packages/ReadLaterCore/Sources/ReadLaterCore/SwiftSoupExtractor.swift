import Foundation
import SwiftSoup

/// Parses HTML with SwiftSoup and returns an `ExtractionResult`.
///
/// Page classes are detected in this order: failed (no body, unparseable),
/// unrendered (JS shell), walled (login/paywall markers), not-an-article
/// (index or landing page), usable. Non-usable pages throw the stopping
/// class, per the `Extractor` contract.
public struct SwiftSoupExtractor: Extractor {
    public init() {}

    public func extract(html: String, source: String, httpStatus: Int?) throws -> ExtractionResult {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExtractionError.emptyDocument
        }
        let doc: SwiftSoup.Document
        do {
            doc = try SwiftSoup.parse(html)
        } catch {
            throw ExtractionError.emptyDocument
        }
        guard let body = doc.body() else {
            throw ExtractionError.emptyDocument
        }
        // Nodes that never produce blocks. Removed before measuring the body.
        if let stripped = try? body.select("script, style, noscript, form, iframe, svg") {
            _ = try? stripped.remove()
        }
        let bodyText = ((try? body.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (try? doc.title()) ?? ""
        let bodyChars = bodyText.count
        let bodyWords = SpokenPlanEngine.wordCount(in: bodyText)
        // The root-scoped counts below decide the class. Only one whole-body
        // count survives: the link characters the no-blocks fallback needs.
        let bodyLinkChars = ((try? body.select("a")) ?? Elements()).array()
            .reduce(0) { $0 + (((try? $1.text()) ?? "").count) }
        let lowered = html.lowercased()

        // A wall is decided by the response and the markup, not by the body text. A paywall
        // page often has no readable body once scripts are stripped, so this check runs
        // before the empty guard; otherwise the wall reports as `failed` and the class is
        // wrong in a way the card copy cannot fix.
        if let status = httpStatus, WallStatus.denied.contains(status) {
            throw ExtractionError.walled(reason: "http \(status)")
        }
        if let marker = Self.wallMarker(in: lowered, title: title.lowercased()) {
            throw ExtractionError.walled(reason: "wall marker: \(marker)")
        }
        // A login or app screen is `not-an-article`, not `unrendered`. The
        // js-shell check below fires on the same short-body shape (pin 64,
        // Tumblr login, 284 chars), so this runs first. Mirrors the gate's
        // `is_short_chrome` login/app prongs: body under 300 chars with login
        // or app words in the title and body together. The catalogue prong is
        // deliberately not mirrored; it needs its own measurement.
        if bodyChars < 300 {
            let combined = "\(title) \(bodyText)"
            if Self.matchesLoginChrome(combined) {
                throw ExtractionError.notAnArticle(
                    reason: "login-chrome: body \(bodyChars) chars"
                )
            }
            if Self.matchesAppChrome(combined) {
                throw ExtractionError.notAnArticle(
                    reason: "app-chrome: body \(bodyChars) chars"
                )
            }
        }
        if bodyChars < 200 && (html.count >= 8000 || Self.containsSPAMarker(lowered)) {
            throw ExtractionError.unrendered(
                reason: "js-shell: body \(bodyChars) chars, html \(html.count) chars"
            )
        }
        guard !bodyText.isEmpty else {
            throw ExtractionError.emptyDocument
        }
        // V1: choose the article roots before the index rule, and measure the
        // index shapes on the union of the roots, not the whole body. A
        // "related reads" rail must not turn a real article into
        // `not-an-article`. When a root is the body itself the numbers are
        // identical to the whole-body measure.
        func measure(_ roots: [Element]) -> (chars: Int, words: Int, links: Int, linkChars: Int, paragraphs: Int) {
            let text = roots.map { ((try? $0.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            var links = 0
            var linked = 0
            var paragraphs = 0
            for root in roots {
                let tag = root.tagNameNormal()
                let linkElements = (try? root.select("a")) ?? Elements()
                for link in linkElements.array() {
                    if link === root { continue }
                    links += 1
                    linked += ((try? link.text()) ?? "").count
                }
                if tag == "a", linkElements.isEmpty() {
                    if (((try? root.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)).count > 0 {
                        links += 1
                        linked += ((try? root.text()) ?? "").count
                    }
                }
                for p in ((try? root.select("p")) ?? Elements()).array() {
                    if p === root { continue }
                    if (((try? p.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)).count > 0 {
                        paragraphs += 1
                    }
                }
                if tag == "p",
                   (((try? root.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)).count > 0
                {
                    paragraphs += 1
                }
            }
            return (text.count, SpokenPlanEngine.wordCount(in: text), links, linked, paragraphs)
        }

        // V1b: a root that holds almost no words is a bad root, not a bad page.
        // The words still exist on the page, so fall back to the body. Without
        // this, one pinned article (The Verge) loses 100% of its text.
        var roots = ContentRoot.roots(in: body)
        var metrics = measure(roots)
        if metrics.words < 20 && bodyWords >= 20 {
            roots = [body]
            metrics = measure(roots)
        }
        let linkCount = metrics.links
        let linkChars = metrics.linkChars
        let paragraphs = metrics.paragraphs
        let rootChars = metrics.chars
        let rootWords = metrics.words
        let linkDensity = Double(linkChars) / Double(max(rootChars, 1))
        // The index rule needs a short page. A 4,000-word article with fifteen links in it
        // is an article, and calling it an index loses the page for no gain.
        if (linkCount >= 15 && paragraphs <= 3 && rootWords < 600)
            || (paragraphs == 0 && rootWords < 100)
            || (rootWords < 40 && linkDensity >= 0.5)
        {
            throw ExtractionError.notAnArticle(
                reason: "index: \(linkCount) links, \(paragraphs) paragraphs, \(rootWords) words"
            )
        }
        guard rootWords >= 20 else {
            throw ExtractionError.emptyDocument
        }

        var walker = BlockWalker()
        // The article body first, not the page: chrome around it costs a reader
        // their place and teaches the classifier a false pattern.
        for root in roots {
            if root === body {
                try walker.run(body)
            } else {
                try walker.process(root)
            }
        }
        var blocks = walker.blocks
        // Footnotes resolve against the whole body: the bodies live in end
        // prose, often outside the article root the walk kept.
        let footnote = Self.footnoteReport(in: body)
        if !footnote.reclassify.isEmpty {
            blocks = blocks.map { block in
                guard let anchor = block.anchorID,
                      footnote.reclassify.contains(anchor),
                      block.kind != .footnoteBody
                else { return block }
                var noted = block
                noted.kind = .footnoteBody
                noted.reason = "footnote-body"
                return noted
            }
        }
        if blocks.isEmpty {
            let verdict = Classifier.classify(
                tag: "body", classNames: [], role: nil,
                text: bodyText, linkTextChars: bodyLinkChars
            )
            blocks = [Block(
                id: 0,
                kind: verdict.kind,
                confidence: verdict.confidence,
                reason: verdict.reason.isEmpty ? "body" : verdict.reason,
                text: bodyText
            )]
        }
        // A page often opens by repeating its own title as the first
        // paragraph. The header already shows the title, so dropping the
        // repeat stops a reader meeting the same sentence twice. Only the
        // first block is considered; a repeat further down is real text.
        let normalizedTitle = Self.titleKey(title)
        var titleRepeatDrops = 0
        if !normalizedTitle.isEmpty,
           let first = blocks.first,
           Self.titleKey(first.text) == normalizedTitle {
            blocks.removeFirst()
            blocks = Self.renumbered(blocks)
            titleRepeatDrops = 1
        }
        return ExtractionResult(
            pageClass: .usable,
            blocks: blocks,
            reason: "usable: \(blocks.count) blocks from \(source)",
            title: title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " "),
            footnoteCounts: footnote.counts,
            titleRepeatDrops: titleRepeatDrops
        )
    }

    /// Compares a title and a block without their presentation differences:
    /// whitespace collapses to one space, case folds, and trailing `:`, `—`
    /// or `.` drops from both sides. Anything else is a near miss and stays.
    static func titleKey(_ text: String) -> String {
        var key = text.split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
        while let last = key.last, last == ":" || last == "—" || last == "." {
            key.removeLast()
            while key.last == " " {
                key.removeLast()
            }
        }
        return key
    }

    /// Gives every block and its children a fresh pre-order id. A drop at the
    /// head would otherwise leave a hole in the plan.
    static func renumbered(_ blocks: [Block]) -> [Block] {
        var next = 0
        func visit(_ block: Block) -> Block {
            var copy = block
            copy.id = next
            next += 1
            copy.children = block.children.map(visit)
            return copy
        }
        return blocks.map(visit)
    }

    // MARK: - Footnotes (fidelity §10)

    /// DPUB-ARIA first, href-plus-backlink second. Markers: `doc-noteref`,
    /// `a[href^="#fn"]`, `a[href^="#footnote"]`, `sup` with a link. Bodies:
    /// `doc-footnote`/`doc-endnote`, footnote-ish ids, `li` in an `ol` with
    /// a backlink. A backlink inside a body is not a marker. Returns the
    /// three orphan counters plus the ids whose blocks read as footnotes.
    static func footnoteReport(in body: Element) -> (counts: FootnoteCounts, reclassify: Set<String>) {
        var bodyIDs = Set<String>()
        var bodyElements = Set<ObjectIdentifier>()
        func noteBody(_ element: Element) {
            guard let id = BlockWalker.idOf(element) else { return }
            bodyIDs.insert(id)
            bodyElements.insert(ObjectIdentifier(element))
        }
        let dpubBodies = (try? body.select("[role=doc-footnote], [role=doc-endnote]")) ?? Elements()
        for element in dpubBodies.array() { noteBody(element) }
        let withID = (try? body.select("[id]")) ?? Elements()
        for element in withID.array() {
            let lowered = (((try? element.attr("id")) ?? "").lowercased())
            guard lowered.contains("footnote") || lowered.contains("endnote") else { continue }
            // A wrapper (`section#footnotes` around the `ol`) is not a
            // body. Item-level tags count; anything else only when it
            // holds no note items of its own.
            let tag = element.tagNameNormal()
            if tag == "li" || tag == "p" || tag == "dd" || tag == "dt"
                || tag == "blockquote" || tag == "aside"
            {
                noteBody(element)
            } else if (((try? element.select("li, p")) ?? Elements()).isEmpty()) {
                noteBody(element)
            }
        }
        let ols = (try? body.select("ol")) ?? Elements()
        for ol in ols.array() {
            let links = ((try? ol.select("a")) ?? Elements()).array()
            let hasBacklink = links.contains { link in
                let text = ((try? link.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let href = (try? link.attr("href")) ?? ""
                return text.contains("↩") || text.lowercased().contains("back")
                    || (href.hasPrefix("#") && text.count <= 2)
            }
            guard hasBacklink else { continue }
            for li in ((try? ol.select("li")) ?? Elements()).array() {
                noteBody(li)
            }
        }

        var seen = Set<ObjectIdentifier>()
        var markerTargets: [String] = []
        func addMarkers(_ elements: [Element]) {
            for element in elements {
                let key = ObjectIdentifier(element)
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                if ((try? element.attr("role")) ?? "").lowercased() == "doc-backlink" { continue }
                var ancestor = element.parent()
                var insideBody = false
                while let current = ancestor {
                    if bodyElements.contains(ObjectIdentifier(current)) { insideBody = true; break }
                    ancestor = current.parent()
                }
                if insideBody { continue }
                let href: String
                if element.tagNameNormal() == "a" {
                    href = (try? element.attr("href")) ?? ""
                } else {
                    href = ((try? element.select("a")) ?? Elements()).array().first
                        .flatMap { try? $0.attr("href") } ?? ""
                }
                guard href.hasPrefix("#") else { continue }
                let target = String(href.dropFirst())
                    .components(separatedBy: CharacterSet(charactersIn: "?& "))
                    .first ?? ""
                guard !target.isEmpty else { continue }
                markerTargets.append(target)
            }
        }
        addMarkers(((try? body.select("[role=doc-noteref]")) ?? Elements()).array())
        addMarkers(((try? body.select("a[href^=\"#fn\"]")) ?? Elements()).array())
        addMarkers(((try? body.select("a[href^=\"#footnote\"]")) ?? Elements()).array())
        addMarkers(((try? body.select("sup a[href^=\"#\"]")) ?? Elements()).array())

        var idCounts: [String: Int] = [:]
        for element in withID.array() {
            if let id = BlockWalker.idOf(element) {
                idCounts[id, default: 0] += 1
            }
        }
        var counts = FootnoteCounts()
        var referenced = Set<String>()
        var ambiguousCounted = Set<String>()
        for target in markerTargets {
            guard (idCounts[target] ?? 0) > 0 else {
                counts.orphanMarkers += 1
                continue
            }
            referenced.insert(target)
            if idCounts[target]! > 1, !ambiguousCounted.contains(target) {
                ambiguousCounted.insert(target)
                counts.ambiguous += 1
            }
        }
        for id in bodyIDs where !referenced.contains(id) {
            counts.orphanBodies += 1
        }
        // Only footnote-shaped targets reclassify: a `sup` link to a
        // `#section` anchor resolves, but it is not a footnote body.
        let reclassify = referenced.filter { id in
            let lowered = id.lowercased()
            return bodyIDs.contains(id) || lowered.hasPrefix("fn")
                || lowered.contains("footnote") || lowered.contains("endnote")
        }
        return (counts, reclassify)
    }

    // MARK: - Gate markers

    /// The gate's `is_short_chrome` word lists, copied exactly
    /// (`read-later-research/gate/extraction_gate.py`).
    static func matchesLoginChrome(_ text: String) -> Bool {
        let pattern = #"\b(log in|login|sign up|register)\b"#
        return (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive))
            .map { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
            ?? false
    }

    static func matchesAppChrome(_ text: String) -> Bool {
        let pattern = #"(to run this app|whiteboard)"#
        return (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive))
            .map { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
            ?? false
    }

    /// A JS shell: tiny body text plus a large HTML payload or a known
    /// single-page-app marker. Checked before walls so a shell cannot pass.
    static func containsSPAMarker(_ loweredHTML: String) -> Bool {
        let markers = [
            "__next_data__", "data-reactroot", "ng-app", "ng-version",
            "data-nuxt", "__initial_state__", "id=\"root\"", "id='root'",
            "id=\"app\"", "id='app'",
            "enable javascript", "requires javascript", "javascript is disabled",
            "javascript is required", "please enable javascript",
            "you need to enable javascript",
        ]
        return markers.contains { loweredHTML.contains($0) }
    }

    /// The wall markers are the gate's markers, copied rather than invented.
    /// Each one fired on a walled page and on zero usable rows of the reader-like
    /// corpus and the pins (`read-later-research/gate/inputs/wall_rule.py`).
    ///
    /// A wider list is not safer. `metered` and a bare `paywall` appear in the
    /// scripts and metadata of ordinary articles: on the pinned corpus they
    /// refused two full articles that the gate passes.
    static func wallMarker(in loweredHTML: String, title: String) -> String? {
        let htmlMarkers = [
            "data-testid=\"paywall\"",
            "keep reading with a 7-day free trial",
            "already a paid subscriber?",
            "subscribe to continue",
            "you've read your last free article",
            "you have read your last free article",
        ]
        for marker in htmlMarkers where loweredHTML.contains(marker) {
            return marker
        }
        let titleMarkers = ["access denied", "log in or sign up"]
        for marker in titleMarkers where title.contains(marker) {
            return marker
        }
        return nil
    }
}

// MARK: - DOM walk

/// Walks the cleaned body in document order. Leaf blocks consume their
/// subtree (one block per element, text is the element's own normalised
/// text). Containers with block-level descendants recurse; their own direct
/// text becomes a shape-classified block.
private struct BlockWalker {
    var blocks: [Block] = []
    var nextID = 0

    static let leafTags: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "blockquote",
        "ul", "ol", "dl", "table", "figure", "figcaption", "aside", "nav",
        "li", "dt", "dd", "code", "img", "math", "video", "audio",
        "object", "embed",
    ]
    static let containerTags: Set<String> = [
        "div", "section", "article", "main", "header", "footer",
        // Table layout was the normal way to build a page until the late 2000s, and
        // old essays still ship that way. A layout table recurses, so the prose in
        // its cells becomes blocks instead of one skipped table. The rule that
        // picks it is `isLayoutTable`; a data table stays a leaf.
        "thead", "tbody", "tfoot", "tr", "td", "th",
    ]
    static let blockDescendantQuery = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "blockquote",
        "ul", "ol", "dl", "table", "figure", "figcaption", "aside", "nav",
        "div", "section", "article", "main", "li", "header", "footer", "code",
    ].joined(separator: ", ")

    mutating func run(_ body: Element) throws {
        try processContainer(body, tag: "body")
    }

    mutating func process(_ element: Element) throws {
        let tag = element.tagNameNormal()
        let roleValue = (role(of: element) ?? "").lowercased()
        if tag == "table" || roleValue == "table" {
            if Self.isLayoutTable(element) {
                try processContainer(element, tag: tag)
            } else {
                try processTable(element, tag: "table")
            }
            return
        }
        // F19 1.13: a list keeps its item boundaries. One block per item,
        // as siblings, so the wash marks one item at a time and a later
        // renderer can number ordinals without the voice saying them.
        // The old path took element.text() whole and joined every item
        // with spaces, losing ordinals, bullets and the boundaries.
        if tag == "ul" || tag == "ol" || tag == "dl" {
            try processList(element, tag: tag)
            return
        }
        if Self.containerTags.contains(tag) {
            try processContainer(element, tag: tag)
        } else if Self.leafTags.contains(tag) {
            try processLeaf(element, tag: tag)
        } else {
            // An inline element at block position that wraps block-level content
            // (`<font>` around a whole page, an anchor around a card) is a
            // container in disguise. Treating it as a leaf merges every paragraph
            // inside it into one block, which is how a 4,500-word essay became a
            // single block.
            let descendants = (try? element.select(Self.blockDescendantQuery)) ?? Elements()
            if !descendants.isEmpty() {
                try processContainer(element, tag: tag)
                return
            }
            // Inline or unknown element at block position: one block from
            // its combined text so no words are lost.
            let text = Self.normalise((try? element.text()) ?? "")
            guard !text.isEmpty else { return }
            var fallbackURLs: [String] = []
            var fallbackMarks: [InlineMark] = []
            let inline = Self.inlineChunks(of: element)
            for chunk in inline {
                for url in chunk.urls where !fallbackURLs.contains(url) { fallbackURLs.append(url) }
            }
            // One chunk: its text carries the bare-URL rewrite, so it is
            // the block text and the marks are valid against it. Several
            // chunks: the raw text never passed through the run, so rewrite
            // its plaintext URLs the same way (marks stay empty there).
            let fallbackText: String
            if inline.count == 1 {
                fallbackText = inline[0].text
                fallbackMarks = inline[0].marks
            } else {
                let rewritten = Self.rewritePlainURLs(text)
                for url in rewritten.urls where !fallbackURLs.contains(url) { fallbackURLs.append(url) }
                fallbackText = rewritten.text
            }
            emit(
                Classifier.classify(
                    tag: tag,
                    classNames: classes(of: element),
                    role: role(of: element),
                    text: text,
                    lines: Self.lines((try? element.text(trimAndNormaliseWhitespace: false)) ?? "")
                ),
                text: fallbackText,
                urls: fallbackURLs.isEmpty ? nil : fallbackURLs,
                marks: fallbackMarks.isEmpty ? nil : fallbackMarks,
                anchorID: Self.idOf(element)
            )
        }
    }

    mutating func processLeaf(_ element: Element, tag: String) throws {
        let text = Self.normalise((try? element.text()) ?? "")
        // F19 1.14: a bare img carries no text, so the old guard dropped it
        // and the image path stayed dead. Capture src/srcset/alt instead;
        // the block keeps the reference and the placeholder keeps the caption.
        let imageRef = Self.imageRef(of: element, tag: tag)
        // Media shells carry no text either: a bare video/audio/embed keeps
        // its source for the open-original action instead of dropping.
        let embedRef = Self.embedRef(of: element, tag: tag)
        guard !text.isEmpty || imageRef.url != nil || embedRef != nil else { return }
        if tag != "pre" && tag != "code" {
            // Older pages break paragraphs with `<br /><br />` inside one `<p>`, and
            // the text API turns each break into a space. Split on the breaks so each
            // paragraph is a block: the reader shows a paragraph, and a wash word
            // sits in one block instead of a 4,500-word wall.
            let chunks = Self.inlineChunks(of: element)
            if chunks.count > 1 {
                for chunk in chunks {
                    emit(
                        Classifier.classify(
                            tag: tag,
                            classNames: classes(of: element),
                            role: role(of: element),
                            text: chunk.text,
                            linkTextChars: chunk.linkChars
                        ),
                        text: chunk.text,
                        urls: chunk.urls.isEmpty ? nil : chunk.urls,
                        marks: chunk.marks.isEmpty ? nil : chunk.marks,
                        anchorID: Self.idOf(element)
                    )
                }
                return
            }
        }
        var linkChars = 0
        var urls: [String] = []
        var marks: [InlineMark] = []
        let inline = Self.inlineChunks(of: element)
        for chunk in inline {
            linkChars += chunk.linkChars
            for url in chunk.urls where !urls.contains(url) { urls.append(url) }
        }
        // One chunk: the chunk text carries the bare-URL domain rewrite, so
        // it is the block text and the marks are valid against it.
        let bodyText = inline.count == 1 ? inline[0].text : text
        if inline.count == 1 {
            marks = inline[0].marks
        }
        emit(
            Classifier.classify(
                tag: tag,
                classNames: classes(of: element),
                role: role(of: element),
                text: text,
                linkTextChars: linkChars,
                lines: Self.lines((try? element.text(trimAndNormaliseWhitespace: false)) ?? "")
            ),
            text: bodyText,
            imageURL: imageRef.url,
            alt: imageRef.alt,
            urls: urls.isEmpty ? nil : urls,
            marks: marks.isEmpty ? nil : marks,
            anchorID: Self.idOf(element),
            pixelHint: imageRef.pixelHint,
            embedURL: embedRef
        )
    }

    /// One row per `tr` (or `role=row`), as children of the table block.
    ///
    /// F19 1.15, minimal honest degradation: a data table keeps its row
    /// structure instead of flattening to prose. Each row joins its cells
    /// with a comma — a separator the voice can read as a pause, without
    /// chanting markup. Rows stay kind `.table`, so the voice still skips
    /// them and the reader still renders the row grid from the children.
    /// The parent keeps the whole text so nothing is lost. Cell grids land
    /// as row children (`spec/fidelity-rebuild.md` §14); the comma text
    /// stays the fallback. Small on purpose: the row mechanics reuse the
    /// list item work (units with structure, spoken only when their kind
    /// speaks). Voice reads the caption once, else silence.
    mutating func processTable(_ element: Element, tag: String) throws {
        let text = Self.normalise((try? element.text()) ?? "")
        guard !text.isEmpty else { return }
        var linkChars = 0
        if let links = try? element.select("a") {
            for link in links {
                linkChars += ((try? link.text()) ?? "").count
            }
        }
        let verdict = Classifier.classify(
            tag: tag,
            classNames: classes(of: element),
            role: role(of: element),
            text: text,
            linkTextChars: linkChars,
            lines: Self.lines((try? element.text(trimAndNormaliseWhitespace: false)) ?? "")
        )
        let caption = Self.captionOf(element)
        let parentID = nextID
        nextID += 1
        // An `aria-label` caption is not in the element text. Prefix it so
        // the voice has one exact slice to read; descendant `caption` and
        // `figcaption` text already ships inside, so no duplication.
        let fullText: String
        if let caption, !text.contains(caption) {
            fullText = caption + " " + text
        } else {
            fullText = text
        }
        var children: [Block] = []
        var rows = ((try? element.select("tr, [role=row]")) ?? Elements()).array()
        if rows.isEmpty {
            // Role grid without row wrappers: one row of the direct cells.
            rows = [element]
        }
        for row in rows {
            let scope = row === element ? element : row
            let cells = ((try? scope.select("th, td, [role=cell], [role=columnheader], [role=rowheader], [role=gridcell]")) ?? Elements())
                .array()
                .filter { row === element ? ($0.parent() === element) : true }
            let pairs = cells.compactMap { cell -> (Element, String)? in
                let cellText = Self.normalise((try? cell.text()) ?? "")
                guard !cellText.isEmpty else { return nil }
                return (cell, cellText)
            }
            guard !pairs.isEmpty else { continue }
            var cellBlocks: [Block] = []
            for (cell, cellText) in pairs {
                let cellTag = cell.tagNameNormal()
                cellBlocks.append(Block(
                    id: nextID,
                    kind: .table,
                    confidence: 0.9,
                    reason: cellTag == "td" || cellTag == "th" ? cellTag : "role=cell",
                    text: cellText,
                    anchorID: Self.idOf(cell)
                ))
                nextID += 1
            }
            children.append(Block(
                id: nextID,
                kind: .table,
                confidence: 0.9,
                reason: row === element ? "role=row" : "tr",
                text: pairs.map(\.1).joined(separator: ", "),
                children: cellBlocks
            ))
            nextID += 1
        }
        blocks.append(Block(
            id: parentID,
            kind: verdict.kind,
            confidence: verdict.confidence,
            reason: verdict.reason,
            text: fullText,
            children: children,
            caption: caption,
            anchorID: Self.idOf(element)
        ))
    }

    /// One block per list item, as siblings in document order.
    ///
    /// An item's own text becomes its block; a nested list recurses after
    /// its parent item so reading order holds. Stray text directly inside
    /// the list (malformed markup) becomes one block from the run.
    /// Ordered items carry their one-based `ordinal`; unordered stay nil
    /// so the voice stays silent and the renderer draws the bullet.
    mutating func processList(_ element: Element, tag: String) throws {
        var run = InlineRun()
        var ordinal = 0
        for node in element.getChildNodes() {
            if let textNode = node as? TextNode {
                run.add(textNode.text())
                continue
            }
            guard let child = node as? Element else { continue }
            let childTag = child.tagNameNormal()
            if childTag == "li" || childTag == "dt" || childTag == "dd" {
                let itemOrdinal: Int?
                if tag == "ol" {
                    ordinal += 1
                    itemOrdinal = ordinal
                } else {
                    itemOrdinal = nil
                }
                emitRun(&run, element: element, tag: tag)
                try processListItem(child, ordinal: itemOrdinal)
            } else if childTag == "ul" || childTag == "ol" || childTag == "dl" {
                emitRun(&run, element: element, tag: tag)
                try processList(child, tag: childTag)
            } else if Self.isBlockPosition(child) {
                emitRun(&run, element: element, tag: tag)
                try process(child)
            } else {
                run.add(inline: child)
            }
        }
        emitRun(&run, element: element, tag: tag)
    }

    /// One item: its own inline text first, then any nested list, in order.
    mutating func processListItem(_ element: Element, ordinal: Int? = nil) throws {
        let tag = element.tagNameNormal()
        // The ordinal belongs to the item's first run only. A trailing
        // continuation after a nested list reads plain, not numbered twice.
        var pending = ordinal
        var run = InlineRun()
        for node in element.getChildNodes() {
            if let textNode = node as? TextNode {
                run.add(textNode.text())
                continue
            }
            guard let child = node as? Element else { continue }
            let childTag = child.tagNameNormal()
            if childTag == "ul" || childTag == "ol" || childTag == "dl" {
                emitRun(&run, element: element, tag: tag, ordinal: pending)
                pending = nil
                try processList(child, tag: childTag)
            } else if Self.isBlockPosition(child) {
                emitRun(&run, element: element, tag: tag, ordinal: pending)
                pending = nil
                try process(child)
            } else {
                run.add(inline: child)
            }
        }
        emitRun(&run, element: element, tag: tag, ordinal: pending)
    }

    /// Walks a container in document order. Text and inline markup between block
    /// children gather into a run; each block child ends the run and is processed
    /// on its own.
    ///
    /// The old path walked only `children()` and emitted `ownText()` after them,
    /// which put every direct text node into one block and put the text of inline
    /// children into a second block. On a page whose body is one `<font>` that
    /// split a 5,000-word essay into a wall plus a handful of fragments.
    mutating func processContainer(_ element: Element, tag: String) throws {
        var run = InlineRun()
        for node in element.getChildNodes() {
            if let textNode = node as? TextNode {
                run.add(textNode.text())
                continue
            }
            guard let child = node as? Element else { continue }
            if Self.isBlockPosition(child) {
                emitRun(&run, element: element, tag: tag)
                try process(child)
            } else {
                run.add(inline: child)
            }
        }
        emitRun(&run, element: element, tag: tag)
    }

    mutating func emitRun(_ run: inout InlineRun, element: Element, tag: String, ordinal: Int? = nil) {
        for chunk in run.drain() {
            // Ordinal items keep their number even when a `<br><br>` split
            // the item into two blocks. Continuations share it.
            emit(
                Classifier.classify(
                    tag: tag,
                    classNames: classes(of: element),
                    role: role(of: element),
                    text: chunk.text,
                    linkTextChars: chunk.linkChars
                ),
                text: chunk.text,
                urls: chunk.urls.isEmpty ? nil : chunk.urls,
                marks: chunk.marks.isEmpty ? nil : chunk.marks,
                ordinal: tag == "ol" || tag == "li" || tag == "dt" || tag == "dd" ? ordinal : nil,
                anchorID: Self.idOf(element)
            )
        }
    }

    mutating func emit(_ verdict: Classification, text: String, imageURL: String? = nil, alt: String? = nil, urls: [String]? = nil, marks: [InlineMark]? = nil, ordinal: Int? = nil, caption: String? = nil, anchorID: String? = nil, pixelHint: PixelHint? = nil, embedURL: String? = nil) {
        blocks.append(Block(
            id: nextID,
            kind: verdict.kind,
            confidence: verdict.confidence,
            reason: verdict.reason,
            text: text,
            imageURL: imageURL,
            alt: alt,
            marks: marks,
            urls: urls,
            ordinal: ordinal,
            caption: caption,
            anchorID: anchorID,
            pixelHint: pixelHint,
            embedURL: embedURL
        ))
        nextID += 1
    }

    // MARK: - Image references (F19 1.14)
    //
    // The block keeps the URL and the alt text; nothing fetches them. The
    // loader slice will resolve relative URLs, pick a srcset candidate for
    // the display width, and cache — all through this one seam.

    /// The image reference for a leaf that can carry one: the element itself
    /// when it is an `img`, else its first descendant `img` (a `figure`
    /// wrapping one). Prefers `src`; falls back to the first `srcset`
    /// candidate. URLs stay as written — no base resolution yet.
    static func imageRef(of element: Element, tag: String) -> (url: String?, alt: String?, pixelHint: PixelHint?) {
        let img: Element?
        if tag == "img" {
            img = element
        } else if tag == "figure" {
            img = ((try? element.select("img")) ?? Elements()).array().first
        } else {
            return (nil, nil, nil)
        }
        guard let img else { return (nil, nil, nil) }
        let alt = (try? img.attr("alt")).flatMap { $0.isEmpty ? nil : $0 }
        let hint = Self.pixelHint(of: img)
        if let src = try? img.attr("src"), !src.isEmpty {
            return (src, alt, hint)
        }
        if let srcset = try? img.attr("srcset"), !srcset.isEmpty {
            return (firstSrcsetURL(srcset), alt, hint)
        }
        return (nil, alt, hint)
    }

    /// First URL in a `srcset` list (`"a.jpg 1x, b.jpg 2x"` → `"a.jpg"`).
    static func firstSrcsetURL(_ srcset: String) -> String? {
        for candidate in srcset.split(separator: ",") {
            let url = candidate.split(separator: " ", omittingEmptySubsequences: true)
                .first.map(String.init) ?? ""
            if !url.isEmpty { return url }
        }
        return nil
    }

    /// Advisory pixel observations for one `img` (`spec/fidelity-rebuild.md`
    /// §4, additive for reader-presentation use). Records `width`/`height` when
    /// numeric, `aria-hidden`, and `hidden`/hidden-CSS markers. Nil when
    /// nothing was observed. Never a verdict: the renderer still decides.
    static func pixelHint(of img: Element) -> PixelHint? {
        let width = (try? img.attr("width")).flatMap(Self.intValue)
        let height = (try? img.attr("height")).flatMap(Self.intValue)
        var ariaHidden: Bool?
        if img.hasAttr("aria-hidden") {
            let value = ((try? img.attr("aria-hidden")) ?? "").lowercased()
            ariaHidden = value == "false" ? nil : true
        }
        var hidden: Bool?
        if img.hasAttr("hidden") {
            hidden = true
        } else if let style = try? img.attr("style") {
            let flat = style.lowercased().replacingOccurrences(of: " ", with: "")
            if flat.contains("display:none") || flat.contains("visibility:hidden")
                || flat.contains("visibility:collapse")
            {
                hidden = true
            }
        }
        guard width != nil || height != nil || ariaHidden != nil || hidden != nil else { return nil }
        return PixelHint(width: width, height: height, ariaHidden: ariaHidden, hidden: hidden)
    }

    /// Leading integer of an attribute (`"800"` → `800`, `"800px"` → `800`).
    /// Nil when the value carries no digits.
    static func intValue(_ raw: String) -> Int? {
        let digits = String(raw.prefix(while: { $0.isNumber }))
        return digits.isEmpty ? nil : Int(digits)
    }

    /// The media source for an embed shell (`video`/`audio`/`embed`/`iframe`
    /// `src`, `object` `data`, else the first nested `<source>`). As
    /// written, unresolved. Nil for every other tag. The open-original
    /// action reads this; voice ignores it.
    static func embedRef(of element: Element, tag: String) -> String? {
        switch tag {
        case "video", "audio", "embed", "iframe":
            if let src = try? element.attr("src"), !src.isEmpty { return src }
        case "object":
            if let data = try? element.attr("data"), !data.isEmpty { return data }
            if let src = try? element.attr("src"), !src.isEmpty { return src }
        default:
            return nil
        }
        if let source = ((try? element.select("source")) ?? Elements()).array().first,
           let src = try? source.attr("src"), !src.isEmpty
        {
            return src
        }
        return nil
    }

    // MARK: - Plaintext bare URLs (`spec/fidelity-rebuild.md` §5)

    /// Rewrites plaintext bare URLs to their short domain for speech
    /// (`"Visit https://example.com/x now"` → `"Visit example.com now"`).
    /// Returns the rewritten text plus every full URL in order. Voice never
    /// reads a raw URL; the full target rides in `urls`.
    static func rewritePlainURLs(_ text: String) -> (text: String, urls: [String]) {
        guard let regex = try? NSRegularExpression(
            pattern: "(https?://[^\\s<>\"']+|www\\.[^\\s<>\"']+)",
            options: .caseInsensitive
        ) else { return (text, []) }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (text, []) }
        var out = text
        var urls: [String] = []
        for match in matches.reversed() {
            guard let range = Range(match.range, in: out) else { continue }
            var url = String(out[range])
            // Trailing punctuation is sentence ink, not address.
            while let last = url.last, ".,;:!?)'\"›»]}".contains(last) || (last == "." ) {
                url = String(url.dropLast())
            }
            // A trailing `...` ellipsis left a stub: keep stripping.
            while url.hasSuffix(".") { url = String(url.dropLast()) }
            guard !url.isEmpty else { continue }
            // Skip email-shaped tokens the `www.` arm may catch mid-word.
            if url.contains("@") { continue }
            let domain = shortDomain(of: url)
            guard !domain.isEmpty, domain != url else { continue }
            let tail = String(out[range]).dropFirst(url.count)
            out.replaceSubrange(range, with: domain + tail)
            if !urls.contains(url) { urls.insert(url, at: 0) }
        }
        return (out, urls)
    }

    // MARK: - Element helpers

    /// A table that holds block-level prose is a page frame, not data.
    ///
    /// Paul Graham's essays are one table: the sidebar, the column rule and the essay
    /// share it. Treated as a leaf it became a single `table` block, and the whole
    /// essay was skipped. The marker is paragraph-level content inside the table: a
    /// data table puts prose in its cells only in the rare caption, and that caption
    /// still reads correctly as part of the table.
    static func isLayoutTable(_ element: Element) -> Bool {
        let prose = (try? element.select("p, h1, h2, h3, h4, h5, h6, blockquote, pre")) ?? Elements()
        return !prose.isEmpty()
    }

    struct Chunk {
        var text: String
        var linkChars: Int
        var urls: [String] = []
        var marks: [InlineMark] = []
    }

    /// Gathers the inline content of one element into paragraph chunks.
    ///
    /// A run of two or more `<br>` ends a paragraph. A single break is a line
    /// break inside a paragraph and stays a space. Link targets and inline
    /// marks ride with their chunk (`spec/fidelity-rebuild.md` §14): `urls`
    /// keeps every `href` in order, `marks` keeps emphasis/code/sub/sup
    /// ranges plus link `href` and `abbr` title. Bare URLs (`<a
    /// href="https://example.com/x">https://example.com/x</a>`) show the
    /// short domain; the full target stays in `urls`.
    struct InlineRun {
        private struct OpenMark {
            var kind: MarkKind
            var href: String?
            var title: String?
            var start: Int
        }
        private struct DoneMark {
            var kind: MarkKind
            var href: String?
            var title: String?
            var start: Int
            var end: Int
        }

        private var chunks: [Chunk] = []
        private var buffer = ""
        private var linkBuffer = 0
        private var breaks = 0
        private var linkDepth = 0
        private var pendingURLs: [String] = []
        private var open: [OpenMark] = []
        private var done: [DoneMark] = []

        mutating func add(_ value: String) {
            if value.allSatisfy({ $0.isWhitespace }) {
                // Whitespace between two `<br>` tags does not end the run.
                if breaks == 0, !buffer.isEmpty, buffer.last?.isWhitespace == false {
                    buffer += " "
                }
                return
            }
            // Plaintext bare URLs speak the short domain (`§5`): rewrite
            // before buffering so mark offsets stay valid. Inside a link
            // the link path owns the text; skip the rewrite there.
            var source = value
            if linkDepth == 0 {
                let rewritten = BlockWalker.rewritePlainURLs(value)
                for url in rewritten.urls where !pendingURLs.contains(url) {
                    pendingURLs.append(url)
                }
                source = rewritten.text
            }
            beforeInline()
            // Single-space on append, so mark offsets stay valid without a
            // second normalise pass. Leading/trailing space trims at flush.
            if let first = source.first, first.isWhitespace,
               !buffer.isEmpty, buffer.last?.isWhitespace == false
            {
                buffer += " "
            }
            let parts = source.split(whereSeparator: { $0.isWhitespace })
            buffer += parts.joined(separator: " ")
            if let last = source.last, last.isWhitespace {
                buffer += " "
            }
            if linkDepth > 0 { linkBuffer += source.count }
        }

        mutating func add(inline element: Element) {
            let tag = element.tagNameNormal()
            if tag == "br" {
                breaks += 1
                return
            }
            if tag == "img" || tag == "wbr" { return }
            beforeInline()
            if tag == "a" {
                addLink(element)
                return
            }
            let kind: MarkKind?
            let title: String?
            switch tag {
            case "em", "i": kind = .emphasis; title = nil
            case "strong", "b": kind = .strong; title = nil
            case "code": kind = .code; title = nil
            case "sub": kind = .sub; title = nil
            case "sup": kind = .sup; title = nil
            case "abbr":
                kind = .abbr
                let raw = (try? element.attr("title")) ?? ""
                title = raw.isEmpty ? nil : raw
            default: kind = nil; title = nil
            }
            if let kind {
                open.append(OpenMark(kind: kind, href: nil, title: title, start: buffer.count))
            }
            for node in element.getChildNodes() {
                if let textNode = node as? TextNode {
                    add(textNode.text())
                } else if let child = node as? Element {
                    add(inline: child)
                }
            }
            if kind != nil {
                let mark = open.removeLast()
                done.append(DoneMark(kind: mark.kind, href: nil, title: mark.title, start: mark.start, end: buffer.count))
            }
        }

        /// One link: record the target, mark its range, and read bare URLs
        /// as the short domain. Voice never reads a raw URL.
        mutating func addLink(_ element: Element) {
            let rawHref = (try? element.attr("href")) ?? ""
            let href = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
            if !href.isEmpty, !pendingURLs.contains(href) {
                pendingURLs.append(href)
            }
            linkDepth += 1
            defer { linkDepth -= 1 }
            let linkText = BlockWalker.normalise((try? element.text()) ?? "")
            if !href.isEmpty, Self.isBareURL(linkText: linkText, href: href) {
                beforeInline()
                let start = buffer.count
                if !buffer.isEmpty, buffer.last?.isWhitespace == false { buffer += " " }
                let domain = BlockWalker.shortDomain(of: href)
                buffer += domain
                linkBuffer += domain.count
                done.append(DoneMark(kind: .link, href: href, title: nil, start: start, end: buffer.count))
                return
            }
            open.append(OpenMark(kind: .link, href: href.isEmpty ? nil : href, title: nil, start: buffer.count))
            for node in element.getChildNodes() {
                if let textNode = node as? TextNode {
                    add(textNode.text())
                } else if let child = node as? Element {
                    add(inline: child)
                }
            }
            let mark = open.removeLast()
            done.append(DoneMark(kind: mark.kind, href: mark.href, title: nil, start: mark.start, end: buffer.count))
        }

        /// A link whose text is its own address.
        static func isBareURL(linkText: String, href: String) -> Bool {
            guard !linkText.isEmpty else { return false }
            func strip(_ s: String) -> String {
                var rest = s
                if let range = rest.range(of: "://") {
                    rest = String(rest[range.upperBound...])
                }
                while rest.hasSuffix("/") { rest = String(rest.dropLast()) }
                return rest
            }
            // Only rewrite real URLs, not `#fn1` pointing at itself.
            guard href.contains("://") || href.hasPrefix("www.") else { return false }
            return strip(linkText) == strip(href)
        }

        /// Returns the finished chunks and starts a new run.
        mutating func drain() -> [Chunk] {
            flush()
            let out = chunks
            chunks = []
            return out
        }

        private mutating func beforeInline() {
            if breaks >= 2 {
                flush()
            } else if breaks == 1 {
                if !buffer.isEmpty, buffer.last?.isWhitespace == false { buffer += " " }
            }
            breaks = 0
        }

        private mutating func flush() {
            let leading = buffer.prefix(while: { $0.isWhitespace }).count
            let trailing = buffer.reversed().prefix(while: { $0.isWhitespace }).count
            let end = buffer.count - trailing
            if end > leading {
                let startIndex = buffer.index(buffer.startIndex, offsetBy: leading)
                let endIndex = buffer.index(buffer.startIndex, offsetBy: end)
                let text = String(buffer[startIndex..<endIndex])
                var marks: [InlineMark] = []
                for mark in done {
                    let s = max(mark.start, leading)
                    let e = min(mark.end, end)
                    guard e > s else { continue }
                    marks.append(InlineMark(
                        kind: mark.kind, offset: s - leading, length: e - s,
                        href: mark.href, title: mark.title
                    ))
                }
                // Marks still open continue past the split; clamp this side.
                for mark in open {
                    let s = max(mark.start, leading)
                    guard end > s else { continue }
                    marks.append(InlineMark(
                        kind: mark.kind, offset: s - leading, length: end - s,
                        href: mark.href, title: mark.title
                    ))
                }
                marks.sort { $0.offset < $1.offset }
                chunks.append(Chunk(
                    text: text, linkChars: linkBuffer,
                    urls: pendingURLs, marks: marks
                ))
            }
            buffer = ""
            linkBuffer = 0
            pendingURLs = []
            done = []
            for index in open.indices { open[index].start = 0 }
        }
    }

    static func inlineChunks(of element: Element) -> [Chunk] {
        var run = InlineRun()
        for node in element.getChildNodes() {
            if let textNode = node as? TextNode {
                run.add(textNode.text())
            } else if let child = node as? Element {
                run.add(inline: child)
            }
        }
        return run.drain()
    }

    /// Inline tags never end a paragraph, even where their text is long.
    static let inlineTags: Set<String> = [
        "a", "abbr", "b", "bdi", "bdo", "cite", "code", "data", "dfn", "em",
        "font", "i", "kbd", "mark", "q", "rp", "rt", "ruby", "s", "samp",
        "small", "span", "strong", "sub", "sup", "time", "u", "var", "wbr",
    ]

    /// A child that ends the current inline run. An unknown wrapper counts as a
    /// block when it contains block-level content, so `<center>` around a table
    /// still recurses.
    static func isBlockPosition(_ element: Element) -> Bool {
        let tag = element.tagNameNormal()
        if tag == "img" || tag == "wbr" || tag == "br" { return false }
        if inlineTags.contains(tag) {
            let nested = (try? element.select(blockDescendantQuery)) ?? Elements()
            return !nested.isEmpty()
        }
        return true
    }

    func classes(of element: Element) -> [String] {
        Array((try? element.classNames()) ?? OrderedSet<String>())
    }

    func role(of element: Element) -> String? {
        guard element.hasAttr("role") else { return nil }
        let value = (try? element.attr("role")) ?? ""
        return value.isEmpty ? nil : value
    }

    /// The element's `id` as written. Footnote href→id refs resolve
    /// through this. Nil when absent or empty.
    static func idOf(_ element: Element) -> String? {
        guard element.hasAttr("id") else { return nil }
        let id = (try? element.attr("id")) ?? ""
        return id.isEmpty ? nil : id
    }

    /// Short domain for bare-URL speech (`spec/fidelity-rebuild.md` §5):
    /// scheme, path, query, port and `www.` stripped, host lowercased.
    static func shortDomain(of href: String) -> String {
        var rest = href
        if let range = rest.range(of: "://") {
            rest = String(rest[range.upperBound...])
        }
        if let end = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
            rest = String(rest[..<end])
        }
        if rest.lowercased().hasPrefix("www.") {
            rest = String(rest.dropFirst(4))
        }
        if let colon = rest.firstIndex(of: ":") {
            rest = String(rest[..<colon])
        }
        let host = rest.lowercased()
        return host.isEmpty ? href : host
    }

    /// Table caption in voice order: `caption`, then `figcaption`, then
    /// `aria-label` (`spec/fidelity-rebuild.md` §6).
    static func captionOf(_ element: Element) -> String? {
        if let caption = ((try? element.select("caption")) ?? Elements()).array().first {
            let text = normalise((try? caption.text()) ?? "")
            if !text.isEmpty { return text }
        }
        if let figcaption = ((try? element.select("figcaption")) ?? Elements()).array().first {
            let text = normalise((try? figcaption.text()) ?? "")
            if !text.isEmpty { return text }
        }
        if element.hasAttr("aria-label") {
            let text = normalise((try? element.attr("aria-label")) ?? "")
            if !text.isEmpty { return text }
        }
        return nil
    }

    static func normalise(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func lines(_ rawText: String) -> [String] {
        rawText.components(separatedBy: "\n")
            .map { normalise($0) }
            .filter { !$0.isEmpty }
    }
}
