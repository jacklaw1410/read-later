import Foundation
import XCTest

enum Waits {
    static let screen: TimeInterval = 20
    static let state: TimeInterval = 10

    private static let pollInterval: TimeInterval = 0.05

    static func poll(timeout: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if condition() { return true }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return false }
            Thread.sleep(forTimeInterval: min(Self.pollInterval, remaining))
        }
    }
}

extension XCUIElement {
    func waitUntilExists(timeout: TimeInterval) -> Bool {
        Waits.poll(timeout: timeout) { self.exists }
    }

    func waitUntilGone(timeout: TimeInterval) -> Bool {
        Waits.poll(timeout: timeout) { !self.exists }
    }

    func waitUntilLabel(_ expected: String, timeout: TimeInterval) -> Bool {
        Waits.poll(timeout: timeout) { self.label == expected }
    }
}
