import Foundation
import ReadLaterCore

#if os(macOS)
import CoreServices
#endif

public struct AppleDictionaryLookup: LookupProvider, Sendable {
    public init() {}

    public func lookup(_ word: String) async -> LookupOutcome {
        let token = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TokenShape.shape(of: token) == .word else {
            return .miss(.notAWord)
        }
        #if os(macOS)
        if let gloss = Self.macOSDefinition(for: token) {
            return .hit(LookupResult(word: token, gloss: gloss, source: .apple))
        }
        return .miss(.notInDictionary)
        #else
        return .miss(.notInDictionary)
        #endif
    }

    #if os(macOS)
    private static func macOSDefinition(for word: String) -> String? {
        let cfWord: CFString = word as NSString
        let range = CFRangeMake(0, CFStringGetLength(cfWord))
        guard let unmanaged = DCSCopyTextDefinition(nil, cfWord, range) else { return nil }
        let text = (unmanaged.takeRetainedValue() as String)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, containsCJK(text) else { return nil }
        return text
    }

    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3400 ... 0x4DBF,
                 0x4E00 ... 0x9FFF,
                 0xF900 ... 0xFAFF,
                 0x20000 ... 0x2FA1F:
                return true
            default:
                return false
            }
        }
    }
    #endif
}
