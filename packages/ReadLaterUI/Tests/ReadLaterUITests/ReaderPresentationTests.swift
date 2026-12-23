import ReadLaterCore
import ReadLaterUI
import XCTest
import Foundation

final class ReaderPresentationTests: XCTestCase {

    func testEverySkipLabelIsSentenceCase() {
        for kind in BlockKind.allCases {
            guard let label = kind.skipChipLabel else { continue }
            XCTAssertFalse(label.isEmpty, "\(kind)")
            XCTAssertTrue(label.first?.isUppercase == true, "\(kind): \(label)")
            XCTAssertTrue(
                !label.dropFirst().contains(where: { $0.isUppercase }),
                "\(kind) shouts: \(label)"
            )
            XCTAssertFalse(label.contains("SKIPPED"), "\(kind): \(label)")
        }
    }

    func testSpeakingKindsCarryNoLabel() {
        XCTAssertNil(BlockKind.heading.skipChipLabel)
        XCTAssertNil(BlockKind.footnoteMarker.skipChipLabel)
    }

    func testSkipLabelCatalog() {
        XCTAssertEqual(BlockKind.code.skipChipLabel, "Code block · skipped by audio")
        XCTAssertEqual(BlockKind.table.skipChipLabel, "Table · skipped by audio")
        XCTAssertEqual(BlockKind.math.skipChipLabel, "Formula · skipped by audio")
        XCTAssertEqual(BlockKind.embed.skipChipLabel, "Embed · skipped by audio")
        XCTAssertEqual(BlockKind.pullQuote.skipChipLabel, "Pull quote · skipped by audio")
        XCTAssertEqual(BlockKind.aside.skipChipLabel, "Aside · skipped by audio")
        XCTAssertEqual(BlockKind.nav.skipChipLabel, "Navigation · skipped by audio")
        XCTAssertEqual(BlockKind.footnoteBody.skipChipLabel, "Note · not read aloud")
        XCTAssertEqual(BlockKind.prose.skipChipLabel, "Skipped by audio")
        XCTAssertEqual(BlockKind.quote.skipChipLabel, "Skipped by audio")
        XCTAssertEqual(BlockKind.list.skipChipLabel, "Skipped by audio")
        XCTAssertEqual(BlockKind.cjk.skipChipLabel, "Skipped by audio")
    }

    func testShellAndTableFigureIDsAreDistinct() {
        let ids: Set<String> = [
            AccessibilityID.skipShell,
            AccessibilityID.tableScroll,
            AccessibilityID.tableCaption,
            AccessibilityID.figurePlaceholder,
            AccessibilityID.figureEnlarge,
            AccessibilityID.figureZoomIn,
            AccessibilityID.figureZoomOut,
            AccessibilityID.figureEnlargeClose,
        ]
        XCTAssertEqual(ids.count, 8)
        XCTAssertTrue(ids.allSatisfy { !$0.isEmpty })
    }

    func testCaptionStaysOutOfGridRows() {
        let display = tableDisplay(
            caption: "Table 1 — Validation metrics, three seeds.",
            rows: [
                ["Table 1 — Validation metrics, three seeds."],
                ["Model", "Top-1", "Top-5"],
                ["ResNet-50", "76.1", "92.9"],
            ]
        )
        XCTAssertEqual(display.caption, "Table 1 — Validation metrics, three seeds.")
        XCTAssertEqual(display.rows, [["Model", "Top-1", "Top-5"], ["ResNet-50", "76.1", "92.9"]])
    }

    func testScrollHintShowsOnlyOnOverflow() {
        XCTAssertTrue(tableContentOverflows(contentWidth: 560, viewportWidth: 390))
        XCTAssertFalse(tableContentOverflows(contentWidth: 390, viewportWidth: 390))
        XCTAssertFalse(tableContentOverflows(contentWidth: 200, viewportWidth: 390))
        XCTAssertFalse(tableContentOverflows(contentWidth: 390.5, viewportWidth: 390))
    }

    func testEnlargeLabelNamesAlt() {
        XCTAssertEqual(figureEnlargeLabel(alt: "Loss curves"), "Enlarge image: Loss curves")
        XCTAssertEqual(figureEnlargeLabel(alt: nil), "Enlarge image")
        XCTAssertEqual(figureEnlargeLabel(alt: ""), "Enlarge image")
    }

    func testDialogHeightIsViewport88CappedAt700() {
        XCTAssertEqual(figureDialogHeight(viewportHeight: 1000), 700)
        XCTAssertEqual(figureDialogHeight(viewportHeight: 800), 700)
        XCTAssertEqual(figureDialogHeight(viewportHeight: 700), 616, accuracy: 0.001)
        XCTAssertEqual(figureDialogHeight(viewportHeight: 500), 440, accuracy: 0.001)
    }
}
