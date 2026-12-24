import ReadLaterUI
#if canImport(SwiftUI)
import SwiftUI
#endif
import XCTest

final class AppearanceTests: XCTestCase {
    #if canImport(SwiftUI)
    func testSystemFollowsTheOS() {
        XCTAssertNil(Appearance.system.colorScheme)
    }

    func testPinnedValuesMapToAScheme() {
        XCTAssertEqual(Appearance.light.colorScheme, .light)
        XCTAssertEqual(Appearance.dark.colorScheme, .dark)
    }
    #endif

    func testEveryCaseHasATitle() {
        for option in Appearance.allCases {
            XCTAssertFalse(option.title.isEmpty)
        }
    }

    func testStoredFallsBackToSystem() {
        let defaults = UserDefaults(suiteName: "AppearanceTests")!
        defaults.removePersistentDomain(forName: "AppearanceTests")
        XCTAssertEqual(Appearance.stored(in: defaults), .system)
        defaults.set("sepia", forKey: Appearance.storageKey)
        XCTAssertEqual(Appearance.stored(in: defaults), .system)
        defaults.set(Appearance.dark.rawValue, forKey: Appearance.storageKey)
        XCTAssertEqual(Appearance.stored(in: defaults), .dark)
        defaults.removePersistentDomain(forName: "AppearanceTests")
    }
}
