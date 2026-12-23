import ReadLaterCore
import ReadLaterUI
import XCTest
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

final class EntryPasteTests: XCTestCase {
    func testHTTPSLinkIsOpenable() {
        XCTAssertEqual(
            EntryPaste.openableLink(from: "https://example.com/article"),
            "https://example.com/article"
        )
    }

    func testHTTPLinkIsOpenable() {
        XCTAssertEqual(
            EntryPaste.openableLink(from: "  http://example.com  "),
            "http://example.com"
        )
    }

    func testLinkWithQueryAndFragmentIsKept() {
        let link = "https://example.com/a?b=1#c"
        XCTAssertEqual(EntryPaste.openableLink(from: link), link)
    }

    func testPastedProseIsNotOpenable() {
        XCTAssertNil(EntryPaste.openableLink(from: "A paragraph about reading."))
    }

    func testBareHostIsNotOpenable() {
        XCTAssertNil(EntryPaste.openableLink(from: "example.com/article"))
    }

    func testNonWebSchemeIsNotOpenable() {
        XCTAssertNil(EntryPaste.openableLink(from: "file:///etc/passwd"))
        XCTAssertNil(EntryPaste.openableLink(from: "mailto:someone@example.com"))
    }

    func testEmptyAndWhitespaceAreNotOpenable() {
        XCTAssertNil(EntryPaste.openableLink(from: ""))
        XCTAssertNil(EntryPaste.openableLink(from: "   \n "))
    }

    func testSchemeIsCaseInsensitive() {
        XCTAssertEqual(
            EntryPaste.openableLink(from: "HTTPS://example.com/x"),
            "HTTPS://example.com/x"
        )
    }

    func testXComLinkIsOpenableAtPasteLayer() {
        XCTAssertEqual(
            EntryPaste.openableLink(from: "https://x.com/someone/status/123"),
            "https://x.com/someone/status/123"
        )
    }

    func testBareHostNeedsSchemeEvenWhenShort() {
        XCTAssertNil(EntryPaste.openableLink(from: "example.com/article"))
        XCTAssertNil(EntryPaste.openableLink(from: "example.com/a b"))
    }
}

final class EntryPasteItemTests: XCTestCase {
    private static let rtfBytes = Data(
        #"{\rtf1\ansi\deff0{\fonttbl{\f0 Helvetica;}}\f0\fs28 https://example.com/article}"#.utf8
    )

    func testStringIsDelivered() {
        XCTAssertEqual(EntryPaste.text(fromItem: "A paragraph."), "A paragraph.")
    }

    func testEmptyStringIsNil() {
        XCTAssertNil(EntryPaste.text(fromItem: ""))
    }

    func testPlainDataIsDecoded() {
        XCTAssertEqual(
            EntryPaste.text(fromItem: Data("https://example.com".utf8)),
            "https://example.com"
        )
    }

    func testURLIsAbsolute() {
        XCTAssertEqual(
            EntryPaste.text(fromItem: URL(string: "https://example.com/a?b=1")!),
            "https://example.com/a?b=1"
        )
    }

    func testRTFStripsToPlainText() {
        XCTAssertEqual(
            EntryPaste.text(fromItem: Self.rtfBytes),
            "https://example.com/article"
        )
    }

    func testAttributedStringStripsToPlainText() {
        #if canImport(AppKit)
        let attributed = NSAttributedString(
            string: "A paragraph.",
            attributes: [.foregroundColor: NSColor.red]
        )
        #elseif canImport(UIKit)
        let attributed = NSAttributedString(
            string: "A paragraph.",
            attributes: [.foregroundColor: UIColor.red]
        )
        #else
        let attributed = NSAttributedString(string: "A paragraph.")
        #endif
        XCTAssertEqual(EntryPaste.text(fromItem: attributed), "A paragraph.")
    }

    func testJunkYieldsNothing() {
        XCTAssertNil(EntryPaste.text(fromItem: NSObject()))
    }

    func testMalformedRTFYieldsNothing() {
        XCTAssertNil(EntryPaste.text(fromItem: Data("{\\rtf".utf8)))
    }
}
