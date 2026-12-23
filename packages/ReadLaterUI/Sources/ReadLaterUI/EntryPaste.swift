import Foundation
import ReadLaterCore
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UniformTypeIdentifiers
import UIKit
#endif

public enum EntryPaste {
    private static let rtfHeader = Data([0x7B, 0x5C, 0x72, 0x74, 0x66])

    private static func rtfText(_ data: Data) -> String? {
        #if canImport(AppKit) || canImport(UIKit)
        guard let rich = try? NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.rtf],
            documentAttributes: nil
        ), !rich.string.isEmpty else { return nil }
        return rich.string
        #else
        return rtfPlainText(data)
        #endif
    }

    #if !canImport(AppKit) && !canImport(UIKit)
    /// Foundation on Linux has no RTF importer. This reads the small subset a
    /// clipboard produces: visible text, control symbols, hex escapes, and
    /// balanced groups. Font, colour and style groups are skipped. Nil on an
    /// unbalanced group, so truncated RTF never becomes raw markup.
    private static func rtfPlainText(_ data: Data) -> String? {
        var output = ""
        var depth = 0
        var skipping = false
        var skipStack: [Bool] = []
        var index = data.startIndex
        let bytes = [UInt8](data)
        let destinations: Set<String> = [
            "fonttbl", "colortbl", "stylesheet", "info", "pict", "object",
            "header", "footer", "footnote", "field", "listtable", "listoverridetable",
        ]
        func isLetter(_ byte: UInt8) -> Bool {
            (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
        }
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "{"):
                depth += 1
                skipStack.append(skipping)
            case UInt8(ascii: "}"):
                depth -= 1
                guard depth >= 0, let previous = skipStack.popLast() else { return nil }
                skipping = previous
            case UInt8(ascii: "\\"):
                index += 1
                guard index < bytes.count else { return nil }
                let escaped = bytes[index]
                if isLetter(escaped) {
                    var name = ""
                    while index < bytes.count, isLetter(bytes[index]) {
                        name.append(Character(UnicodeScalar(bytes[index])))
                        index += 1
                    }
                    if destinations.contains(name) { skipping = true }
                    if name == "par" || name == "line" {
                        if !skipping { output.append("\n") }
                    }
                    while index < bytes.count, bytes[index] == UInt8(ascii: "-")
                        || (bytes[index] >= 48 && bytes[index] <= 57)
                    {
                        index += 1
                    }
                    if index < bytes.count, bytes[index] == UInt8(ascii: " ") {
                        index += 1
                    }
                    index -= 1
                } else if escaped == UInt8(ascii: "'") {
                    guard index + 2 < bytes.count else { return nil }
                    let hex = String(bytes[index + 1 ... index + 2].map { Character(UnicodeScalar($0)) })
                    if let value = UInt8(hex, radix: 16), !skipping {
                        output.append(Character(UnicodeScalar(value)))
                    }
                    index += 2
                } else if escaped == UInt8(ascii: "*") {
                    skipping = true
                } else if !skipping {
                    switch escaped {
                    case UInt8(ascii: "\\"), UInt8(ascii: "{"), UInt8(ascii: "}"):
                        output.append(Character(UnicodeScalar(escaped)))
                    case UInt8(ascii: "n"):
                        output.append("\n")
                    default:
                        break
                    }
                }
            default:
                if !skipping {
                    output.append(Character(UnicodeScalar(byte)))
                }
            }
            index += 1
        }
        guard depth == 0 else { return nil }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    #endif

    public static func openableLink(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty
        else { return nil }
        return trimmed
    }

    public static func text(fromItem item: Any) -> String? {
        switch item {
        case let string as String:
            return string.isEmpty ? nil : string
        case let attributed as NSAttributedString:
            let string = attributed.string
            return string.isEmpty ? nil : string
        case let url as URL:
            return url.absoluteString
        case let data as Data:
            if data.starts(with: rtfHeader) {
                return rtfText(data)
            }
            let plain = String(decoding: data, as: UTF8.self)
            return plain.isEmpty ? nil : plain
        default:
            return nil
        }
    }

    #if os(macOS)
    public static func appKitBoardText() -> String? {
        let board = NSPasteboard.general
        if let text = board.string(forType: .string), !text.isEmpty {
            return text
        }
        if let rtf = board.data(forType: .rtf),
           let text = text(fromItem: rtf), !text.isEmpty
        {
            return text
        }
        if let urls = board.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           let url = urls.first
        {
            return url.absoluteString
        }
        return nil
    }
    #endif

    private static func diag(_ telemetry: TelemetryHub, _ name: String, _ fields: [String: String] = [:]) {
        telemetry.record(name, fields: fields)
    }

    #if canImport(UIKit)
    private static let promptWait: TimeInterval = 6

    public static func pasteFromBoard(
        telemetry: TelemetryHub,
        deliver: @escaping @Sendable (String) -> Void,
        fail: @escaping @Sendable () -> Void
    ) {
        diag(telemetry, "paste.tap", ["source": "button"])
        readBoardWithPrompt(telemetry: telemetry, deliver: deliver, fail: fail)
    }

    private static func readBoardWithPrompt(
        telemetry: TelemetryHub,
        deliver: @escaping @Sendable (String) -> Void,
        fail: @escaping @Sendable () -> Void
    ) {
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(promptWait)
            while Date() < deadline {
                if let text = EntryPaste.boardText() {
                    diag(telemetry, "paste.delivered", [
                        "branch": "prompt",
                        "chars": String(text.count),
                    ])
                    deliver(text)
                    return
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            diag(telemetry, "paste.blocked")
            telemetry.flush()
            fail()
        }
    }

    private static func boardText() -> String? {
        let board = UIPasteboard.general
        if let string = board.string, !string.isEmpty {
            return string
        }
        if let rtf = board.data(forPasteboardType: UTType.rtf.identifier),
           let text = text(fromItem: rtf), !text.isEmpty
        {
            return text
        }
        if let url = board.url?.absoluteString, !url.isEmpty {
            return url
        }
        return nil
    }
    #endif
}

public enum EntryKind: String, Sendable, CaseIterable {
    case empty
    case link
    case text
}

public enum EntryDetector {
    public static func classify(_ raw: String) -> EntryKind {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard isLink(trimmed) else { return .text }
        return .link
    }

    public static func isLink(_ trimmed: String) -> Bool {
        if trimmed.range(
            of: #"^https?://\S+$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return true
        }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        guard words.count < 3,
              trimmed.range(
                  of: #"^[\w\-]+\.[\w.\-]+\/\S*$"#,
                  options: [.regularExpression, .caseInsensitive]
              ) != nil
        else {
            return false
        }
        return true
    }

    public static func domain(of raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        if let host = URL(string: candidate)?.host, !host.isEmpty {
            return host
        }
        return trimmed
    }

    public static func words(in raw: String) -> [String] {
        raw.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func preview(of raw: String, count: Int = 6) -> String {
        words(in: raw).prefix(count).joined(separator: " ")
    }

    public static func linkTarget(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(
            of: #"^[A-Za-z][A-Za-z0-9+.\-]*://"#,
            options: .regularExpression
        ) != nil {
            return trimmed
        }
        return "https://" + trimmed
    }
}
