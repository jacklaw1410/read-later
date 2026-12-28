import Foundation
import XCTest

enum Waits {
    static let screen: TimeInterval = 20
    static let state: TimeInterval = 10

    private static let pollInterval: TimeInterval = 0.05

    static func poll(timeout: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            if condition() { return true }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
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

    func waitUntilEnabled(_ enabled: Bool = true, timeout: TimeInterval) -> Bool {
        Waits.poll(timeout: timeout) { self.isEnabled == enabled }
    }
}
