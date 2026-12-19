import Testing
import ReadLaterCore

/// Pages in the shape that broke the first walker: a table frame, a `<font>`
/// around the whole article, and paragraphs made with `<br><br>`.
private func page(_ body: String) -> String {
    """
    <html><head><title>Test</title></head><body>\(body)</body></html>
    """
}

private func longSentence(_ subject: String) -> String {
    "\(subject) is a sentence that is long enough to score as an article paragraph, "
        + "with commas, clauses, and enough words for the extractor to read it as prose."
}

@Test func headingBlockSpeaksEndToEnd() throws {
    let html = page(
        """
        <h2>Why calm software wins</h2>
        <p>\(longSentence("The opening paragraph of the article"))</p>
        <p>\(longSentence("The second paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let headings = result.blocks.filter { $0.kind == .heading }
    #expect(headings.count == 1)
    #expect(headings[0].text == "Why calm software wins")
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    let spokenHeadings = plan.blocks.filter { $0.kind == .heading && !$0.spoken.isEmpty }
    #expect(spokenHeadings.count == 1)
    #expect(!plan.skipped.contains { $0.kind == .heading })
}

@Test func listKeepsOneBlockPerItem() throws {
    // F19 §1.13 shape: an ol of four items and a ul of five. The old
    // walker joined each list into one block with spaces; now every
    // item is its own block so the wash marks one item at a time.
    let html = page(
        """
        <p>\(longSentence("The opening paragraph of the article"))</p>
        <ol>
        <li>\(longSentence("First the reader opens the article"))</li>
        <li>\(longSentence("Then the voice starts at the top"))</li>
        <li>\(longSentence("Next the wash follows each word"))</li>
        <li>\(longSentence("Finally the place survives a relaunch"))</li>
        </ol>
        <ul>
        <li>Calm surfaces</li>
        <li>Spoken headings</li>
        <li>Honest tables</li>
        <li>Lazy images</li>
        <li>Kept places</li>
        </ul>
        <p>\(longSentence("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let items = result.blocks.filter { $0.kind == .list }
    #expect(items.count == 9)
    #expect(items.contains { $0.text.hasPrefix("First the reader opens") })
    #expect(items.contains { $0.text.hasPrefix("Finally the place survives") })
    #expect(items.contains { $0.text == "Calm surfaces" })
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    let spokenItems = plan.blocks.filter { $0.kind == .list && !$0.spoken.isEmpty }
    #expect(spokenItems.count == 9)
    let index = SpokenWordNumbering(blocks: plan.blocks)
    for item in spokenItems {
        #expect(index.byBlock[item.id] != nil)
    }
}

@Test func figureKeepsImageReferenceAndCaption() throws {
    // F19 §1.14 shape: a figure wrapping an img plus a caption. The block
    // keeps src/alt; the caption text stays the caption well.
    let html = page(
        """
        <p>\(longSentence("The opening paragraph of the article"))</p>
        <figure><img src="https://example.com/chart.png" alt="Adoption curve, 2020 to 2026"><figcaption>\(longSentence("The caption under the chart"))</figcaption></figure>
        <p>\(longSentence("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let figures = result.blocks.filter { $0.kind == .figure }
    #expect(figures.count == 1)
    #expect(figures[0].imageURL == "https://example.com/chart.png")
    #expect(figures[0].alt == "Adoption curve, 2020 to 2026")
    #expect(figures[0].text.contains("The caption under the chart"))
}

@Test func bareImgBecomesImageBlockWithSrcsetFallback() throws {
    let html = page(
        """
        <p>\(longSentence("The opening paragraph of the article"))</p>
        <img srcset="https://example.com/small.png 480w, https://example.com/big.png 1024w" alt="A small diagram">
        <p>\(longSentence("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let images = result.blocks.filter { $0.kind == .image }
    #expect(images.count == 1)
    #expect(images[0].imageURL == "https://example.com/small.png")
    #expect(images[0].alt == "A small diagram")
}

@Test func dataTableKeepsRowsAsUnits() throws {
    // F19 §1.15: a results table degrades to rows, never to prose. Each
    // row is a unit, cells joined with a voice-readable separator.
    let html = page(
        """
        <p>\(longSentence("The opening paragraph of the article"))</p>
        <table><tr><th>Year</th><th>Sales</th></tr><tr><td>2024</td><td>Twelve thousand units moved in spring.</td></tr><tr><td>2025</td><td>Fifteen thousand units moved in spring.</td></tr></table>
        <p>\(longSentence("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let tables = result.blocks.filter { $0.kind == .table && $0.text.contains("Sales") }
    #expect(tables.count == 1)
    #expect(tables[0].children.count == 3)
    #expect(tables[0].children[0].text == "Year, Sales")
    #expect(tables[0].children[1].text == "2024, Twelve thousand units moved in spring.")
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    let spokenTables = plan.blocks.flatMap { [$0] + $0.children }.filter { $0.kind == .table && !$0.spoken.isEmpty }
    #expect(spokenTables.isEmpty)
}

@Test func tableFramePageKeepsTheProse() throws {
    let html = page(
        """
        <table><tr><td><font size="2">
        \(longSentence("The first paragraph of the essay"))
        <br><br>
        \(longSentence("The second paragraph of the essay"))
        <br><br>
        \(longSentence("The third paragraph of the essay"))
        </font></td><td><a href="/x">Sidebar</a></td></tr></table>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    #expect(result.pageClass == .usable)
    let prose = result.blocks.filter { $0.kind == .prose }
    #expect(prose.count >= 3)
    #expect(!result.blocks.contains { $0.kind == .table })
}

// MARK: - Fidelity rebuild

@Test func orderedItemsCarryOrdinalsUnorderedDoNot() throws {
    let html = page(
        """
        <p>\(longSentence("The opening paragraph of the article"))</p>
        <ol>
        <li>\(longSentence("First the reader opens the article"))</li>
        <li>\(longSentence("Then the voice starts at the top"))</li>
        <li>\(longSentence("Next the wash follows each word"))</li>
        </ol>
        <ul>
        <li>Calm surfaces for reading</li>
        <li>Spoken headings for structure</li>
        </ul>
        <p>\(longSentence("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let ordered = result.blocks.filter { $0.ordinal != nil }
    #expect(ordered.map(\.ordinal) == [1, 2, 3])
    // The ordinal is voice-only: never baked into the stored text.
    #expect(!ordered.contains { $0.text.hasPrefix("1.") || $0.text.hasPrefix("1 ") })
    let unordered = result.blocks.filter { $0.kind == .list && $0.ordinal == nil }
    #expect(unordered.count == 2)
    // Spoken sentences stay exact slices; the prefix applies at utterance time.
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    #expect(plan.validationFailures == 0)
    let first = try #require(ordered.first)
    #expect(SpokenPlanBuilder.ordinalPrefix(for: first) == "1. ")
    let spokenFirst = try #require(plan.blocks.first { $0.id == first.id })
    let sentence = try #require(spokenFirst.spoken.first)
    #expect(SpokenPlanBuilder.utteranceText(block: spokenFirst, sentence: sentence) == "1. " + sentence.text)
    #expect(SpokenPlanBuilder.ordinalPrefix(for: unordered[0]) == nil)
}

@Test func nestedListsKeepDocumentOrderAndOwnOrdinals() throws {
    let html = page(
        """
        <p>\(longSentence("The opening paragraph of the article"))</p>
        <ol>
        <li>Outer first item</li>
        <li>Outer second item
        <ul><li>Inner bullet a</li><li>Inner bullet b</li></ul>
        </li>
        <li>Outer third item
        <ol><li>Deep first</li><li>Deep second</li></ol>
        </li>
        </ol>
        <p>\(longSentence("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let items = result.blocks.filter { $0.kind == .list }
    #expect(items.map(\.text) == [
        "Outer first item",
        "Outer second item",
        "Inner bullet a",
        "Inner bullet b",
        "Outer third item",
        "Deep first",
        "Deep second",
    ])
    // Nested ordered runs number from one inside their own list; the
    // parent's third item keeps the parent's count across the child list.
    #expect(items.map(\.ordinal) == [1, 2, nil, nil, 3, 1, 2])
}

@Test func linkHrefStoredAndBareURLSpeaksDomain() throws {
    let html = page(
        """
        <p>\(longSentence("The opening paragraph of the article")) with a <a href="https://example.com/some/path?q=1">read more</a> link.</p>
        <p>\(longSentence("The second paragraph of the article")) see here <a href="https://example.com/x">https://example.com/x</a> end.</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let linked = result.blocks.filter { !($0.urls ?? []).isEmpty }
    #expect(linked.count == 2)
    #expect(linked[0].urls == ["https://example.com/some/path?q=1"])
    #expect(linked[0].text.contains("read more"))
    let linkMark = try #require(linked[0].marks?.first { $0.kind == .link })
    #expect(linkMark.href == "https://example.com/some/path?q=1")
    // Bare URL: full target stored, short domain shown and spoken.
    let bare = linked[1]
    #expect(bare.urls == ["https://example.com/x"])
    #expect(bare.text.contains("example.com"))
    #expect(!bare.text.contains("https://example.com/x"))
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    #expect(plan.validationFailures == 0)
    #expect(!plan.blocks.flatMap(\.spoken).map(\.text).joined().contains("https://"))
}

@Test func inlineMarksCaptureEmphasisCodeSubSupAbbr() throws {
    let html = page(
        """
        <p>\(longSentence("The opening paragraph of the article")) with <em>soft words</em> and <strong>loud words</strong> plus <code>let x = 1</code> and H<sub>2</sub>O, an <abbr title="False Negative Rate">FNR</abbr> term.</p>
        <p>\(longSentence("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let marked = try #require(result.blocks.first { !($0.marks ?? []).isEmpty })
    let kinds = Set((marked.marks ?? []).map(\.kind))
    for kind in [MarkKind.emphasis, .strong, .code, .sub, .abbr] as [MarkKind] {
        #expect(kinds.contains(kind))
    }
    let abbr = try #require(marked.marks?.first { $0.kind == .abbr })
    #expect(abbr.title == "False Negative Rate")
    // Every mark lands inside the text it annotates.
    for mark in marked.marks ?? [] {
        let start = marked.text.index(marked.text.startIndex, offsetBy: mark.offset)
        let end = marked.text.index(start, offsetBy: mark.length)
        #expect(!String(marked.text[start..<end]).isEmpty)
    }
    // Voice reads plain words: marks change nothing spoken.
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    #expect(plan.validationFailures == 0)
    #expect(plan.blocks.first { $0.id == marked.id }?.spoken.count == 2)
}

@Test func roleTableBuildsGridAndCaptionSpeaksOnce() throws {
    let html = page(
        """
        <p>\(longSentence("The opening paragraph of the article"))</p>
        <div role="table" aria-label="Quarterly sales"><div role="row"><div role="columnheader">Year</div><div role="columnheader">Sales</div></div><div role="row"><div role="cell">2024</div><div role="cell">Twelve thousand units moved in spring.</div></div><div role="row"><div role="cell">2025</div><div role="cell">Fifteen thousand units moved in spring.</div></div></div>
        <p>\(longSentence("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let tables = result.blocks.filter { $0.kind == .table && $0.caption == "Quarterly sales" }
    #expect(tables.count == 1)
    let table = try #require(tables.first)
    #expect(table.children.count == 3)
    #expect(table.children[0].text == "Year, Sales")
    #expect(table.children[0].children.map(\.text) == ["Year", "Sales"])
    let plan = SpokenPlanBuilder.build(blocks: result.blocks, source: "test", sourceSHA256: "abc")
    let planned = try #require(plan.blocks.first { $0.id == table.id })
    // Caption read once; every row and cell silent.
    #expect(planned.spoken.map(\.text) == ["Quarterly sales"])
    #expect(planned.children.allSatisfy { $0.spoken.isEmpty })
    #expect(plan.blocks.flatMap(\.children).flatMap(\.children).allSatisfy { $0.spoken.isEmpty })
    #expect(plan.validationFailures == 0)
}

@Test func footnotesLinkMarkerToBodyWithCounts() throws {
    let html = page(
        """
        <div id="content">
        <p>\(longSentence("The opening paragraph of the article"))</p>
        <p>\(longSentence("The second paragraph cites a source"))<sup><a href="#fn1">[1]</a></sup> \(longSentence("and the sentence keeps going"))</p>
        <p>\(longSentence("The closing paragraph of the article"))</p>
        <section id="footnotes"><ol><li id="fn1">The first note names its source. <a href="#fnref1">↩</a></li><li id="fn2">The second note stands alone. <a href="#fnref2">↩</a></li></ol></section>
        </div>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    // Referenced body reads as a footnote; the unreferenced one stays prose.
    let bodies = result.blocks.filter { $0.anchorID == "fn1" || $0.anchorID == "fn2" }
    #expect(bodies.count == 2)
    #expect(bodies.first { $0.anchorID == "fn1" }?.kind == .footnoteBody)
    #expect(bodies.first { $0.anchorID == "fn2" }?.kind != .footnoteBody)
    #expect(result.footnoteCounts.orphanMarkers == 0)
    #expect(result.footnoteCounts.orphanBodies == 1)
    #expect(result.footnoteCounts.ambiguous == 0)
    // Marker sentence context survives in place.
    #expect(result.blocks.contains { $0.text.contains("[1]") })
}

@Test func orphanFootnoteMarkerCountsWithoutOverlay() throws {
    let html = page(
        """
        <p>\(longSentence("The opening paragraph of the article"))</p>
        <p>\(longSentence("A claim with a dangling marker"))<a href="#fn9">[9]</a> \(longSentence("and the sentence keeps going"))</p>
        <p>\(longSentence("The closing paragraph of the article"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    #expect(result.footnoteCounts.orphanMarkers == 1)
    #expect(result.blocks.contains { $0.text.contains("[9]") })
    #expect(!result.blocks.contains { $0.kind == .footnoteBody })
}

@Test func brRunsSplitParagraphs() throws {
    let html = page(
        """
        <p>\(longSentence("Alpha"))<br><br>\(longSentence("Beta"))<br><br>\(longSentence("Gamma"))</p>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let prose = result.blocks.filter { $0.kind == .prose }
    #expect(prose.count == 3)
    #expect(prose.contains { $0.text.hasPrefix("Alpha") })
    #expect(prose.contains { $0.text.hasPrefix("Gamma") })
}

@Test func aSingleBreakStaysInsideTheParagraph() throws {
    let html = page("<p>\(longSentence("One line"))<br>and the next line.</p>")
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let prose = result.blocks.filter { $0.kind == .prose }
    #expect(prose.count == 1)
    #expect(prose[0].text.contains("and the next line"))
}

@Test func inlineTextIsNotEmittedTwice() throws {
    // A run of text, an inline link inside it, and a list after it. The old
    // walker put the text nodes in one block and the link text in a second.
    let html = page(
        """
        <div>
        <p>\(longSentence("The opening run of text"))
        <a href="/ref">a reference</a>
        \(longSentence("and the closing run of text"))</p>
        <ul><li>One item</li><li>Two item</li><li>Three item</li></ul>
        </div>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let all = result.blocks.map(\.text).joined(separator: " ")
    #expect(all.contains("a reference"))
    #expect(all.components(separatedBy: "a reference").count == 2)
    #expect(result.blocks.contains { $0.kind == .list })
}

@Test func theArticleRootDropsTheSidebar() throws {
    let html = page(
        """
        <div id="sidebar"><a href="/a">One</a><a href="/b">Two</a><a href="/c">Three</a></div>
        <div id="content">
        <p>\(longSentence("The article's first paragraph"))</p>
        <p>\(longSentence("The article's second paragraph"))</p>
        <p>\(longSentence("The article's third paragraph"))</p>
        </div>
        """
    )
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    let all = result.blocks.map(\.text).joined(separator: " ")
    #expect(all.contains("The article's first paragraph"))
    #expect(!all.contains("Three"))
}

// MARK: - Title repeat

private func titledPage(_ title: String, _ body: String) -> String {
    """
    <html><head><title>\(title)</title></head><body><div id="content">\(body)</div></body></html>
    """
}

@Test func firstBlockRepeatingTheTitleIsDropped() throws {
    let title = "The bench, the model"
    let real = longSentence("The first real paragraph")
    let another = longSentence("Another paragraph")
    let html = titledPage(title, "<p>The bench, the model.</p><p>\(real)</p><p>\(another)</p>")

    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)

    #expect(result.titleRepeatDrops == 1)
    #expect(result.diagnostics["title-repeat-drop"] == 1)
    #expect(result.blocks.first?.text == real)
    #expect(result.blocks.map(\.id) == Array(0..<result.blocks.count))

    let plan = SpokenPlanBuilder.build(
        blocks: result.blocks,
        source: "test",
        sourceSHA256: "abc",
        diagnostics: result.diagnostics
    )
    #expect(plan.diagnostics?["title-repeat-drop"] == 1)
    #expect(plan.blocks.first?.id == 0)
    #expect(plan.blocks.first?.text == real)
    #expect(plan.spokenWords == (real + " " + another).split(whereSeparator: { $0.isWhitespace }).count)
}

@Test func trailingPunctuationVariantsMatchTheTitle() throws {
    let title = "The bench, the model"
    let real = longSentence("The first real paragraph")
    for suffix in [":", "—", "."] {
        let html = titledPage(title, "<p>\(title)\(suffix)</p><p>\(real)</p><p>\(longSentence("Another paragraph"))</p>")
        let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
        #expect(result.titleRepeatDrops == 1, "suffix \(suffix)")
        #expect(result.blocks.first?.text == real, "suffix \(suffix)")
    }
    // The title carries the punctuation too: both sides drop it.
    let html = titledPage("\(title).", "<p>\(title)</p><p>\(real)</p><p>\(longSentence("Another paragraph"))</p>")
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    #expect(result.titleRepeatDrops == 1)
    #expect(result.blocks.first?.text == real)
}

@Test func nearMatchesStay() throws {
    let title = "The bench, the model"
    let real = longSentence("The first real paragraph")
    let another = longSentence("Another paragraph")

    let kept = ["The bench, the model, revisited.", "The bench and the model."]
    for first in kept {
        let html = titledPage(title, "<p>\(first)</p><p>\(real)</p><p>\(another)</p>")
        let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
        #expect(result.titleRepeatDrops == 0, "first block \(first)")
        #expect(result.blocks.first?.text == first, "first block \(first)")
    }

    // Case and trailing punctuation are presentation, not a different sentence.
    let html = titledPage(title, "<p>The Bench, the Model.</p><p>\(real)</p><p>\(another)</p>")
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    #expect(result.titleRepeatDrops == 1)

    // A repeat anywhere but first stays: only the opening block is considered.
    let repeatLater = titledPage(title, "<p>\(real)</p><p>\(title)</p><p>\(another)</p>")
    let later = try SwiftSoupExtractor().extract(html: repeatLater, source: "test", httpStatus: 200)
    #expect(later.titleRepeatDrops == 0)
    #expect(later.blocks.count == 3)
}

@Test func missingTitleKeepsTheFirstBlock() throws {
    let first = longSentence("The opening paragraph")
    let html = titledPage("", "<p>\(first)</p><p>\(longSentence("The second paragraph"))</p>")
    let result = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    #expect(result.titleRepeatDrops == 0)
    #expect(result.diagnostics["title-repeat-drop"] == 0)
    #expect(result.blocks.first?.text == first)
}

@Test func thinPageWhoseOnlyBodyRepeatsTheTitle() throws {
    let title = "The bench, the model"
    let html = titledPage(title, "<p>\(title).</p>")
    // Below the extractor's article floor: the page has no article body to
    // speak once the repeat is gone, so extraction refuses it instead of
    // handing the reader an empty plan.
    #expect(throws: ExtractionError.emptyDocument) {
        _ = try SwiftSoupExtractor().extract(html: html, source: "test", httpStatus: 200)
    }
}
