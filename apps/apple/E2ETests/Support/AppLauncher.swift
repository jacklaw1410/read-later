import XCTest
#if os(macOS)
import AppKit
#endif

enum AppLauncher {
    static func launch(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--debug.preset=e2e"] + extraArguments
        app.launch()
        app.activate()
        frontForTaps()
        return app
    }

    static func relaunch(_ app: XCUIApplication) {
        app.terminate()
        app.launch()
        app.activate()
        frontForTaps()
    }

    private static func frontForTaps() {
        #if os(macOS)
        let appURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("ReadLater.app", isDirectory: true)
        NSWorkspace.shared.hideOtherApplications()
        for running in NSWorkspace.shared.runningApplications
            where running.bundleURL?.standardizedFileURL == appURL.standardizedFileURL
        {
            running.unhide()
        }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-a", appURL.path]
        try? open.run()
        Thread.sleep(forTimeInterval: 2)
        #endif
    }
}
