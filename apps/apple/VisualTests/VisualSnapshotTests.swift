import CoreGraphics
import ImageIO
import XCTest

final class VisualSnapshotTests: XCTestCase {
    /// Mirrors the SnapshotHarness registry. The marker's `captured` list and
    /// the PNG directory must match this list exactly.
    private static let expectedCases = [
        "01-entry",
        "01b-library",
        "01c-settings",
        "02-entry-progress",
        "03-reader",
        "04-playing",
        "05-playing-scrolled",
        "06-hold",
        "07-footnote",
        "07b-after-note",
        "08-middle-blocks",
        "09-notes",
        "10-miss-offer",
        "11-miss-resolved",
        "12-hit",
        "13-wrapping-token",
        "14-cjk",
        "15-list-ordered",
        "16-list-unordered",
    ]

    private let referenceStore = VisualReferenceStore(root: VisualReferenceStore.defaultRoot)

    func test_capturesMatchCommittedBaselines() throws {
        let selection = VisualSelection()
        validate(selection: selection)

        let modes = VisualMode.all.filter {
            $0.runsOnCurrentPlatform && selection.includes(modeID: $0.id)
        }
        XCTAssertFalse(modes.isEmpty, "no visual mode selected")

        let expectedPNGFiles = Set(Self.expectedCases.map { "\($0).png" })
        var capturesByMode: [String: HarnessCapture] = [:]
        for mode in modes {
            let capture: HarnessCapture
            do {
                capture = try captureMode(mode)
            } catch {
                XCTFail("snapshot harness failed for \(mode.id): \(error)")
                continue
            }
            capturesByMode[mode.id] = capture

            XCTAssertEqual(
                capture.marker.captured,
                Self.expectedCases,
                "marker capture registry differs from the visual suite list"
            )
            XCTAssertEqual(
                capture.pngFiles,
                expectedPNGFiles,
                "capture set differs from the expected \(Self.expectedCases.count) cases"
            )
            for caseName in Self.expectedCases {
                guard let png = capture.pngs["\(caseName).png"] else {
                    XCTFail("missing capture for \(caseName) in mode \(mode.id)")
                    continue
                }
                let update = try referenceStore.update(
                    actualPNG: png,
                    mode: mode,
                    caseName: caseName,
                    selection: selection
                )
                handle(update, actualPNG: png, caseName: caseName, mode: mode)
            }
        }

        for (lightID, darkID) in [
            ("macos-430x760-light", "macos-430x760-dark"),
            ("iphone17-light", "iphone17-dark"),
        ] {
            if let light = capturesByMode[lightID], let dark = capturesByMode[darkID] {
                XCTAssertNotEqual(
                    light.pngs,
                    dark.pngs,
                    "\(lightID) and \(darkID) captures must differ; --debug.appearance was not applied"
                )
            }
        }
    }

    /// Proves the mode matrix lists both platforms' appearances and pins the
    /// selected appearance on the harness launch.
    func test_visualModesCoverPlatformsAndAppearances() {
        XCTAssertEqual(
            VisualMode.all.map(\.id),
            [
                "macos-430x760-light", "macos-430x760-dark",
                "iphone17-light", "iphone17-dark",
            ]
        )
        for mode in VisualMode.all {
            let arguments = Self.launchArguments(
                for: mode,
                snapshots: URL(fileURLWithPath: "/tmp/snapshots"),
                store: URL(fileURLWithPath: "/tmp/store")
            )
            XCTAssertTrue(
                arguments.contains("--debug.appearance=\(mode.appearance)"),
                "mode \(mode.id) must pin its appearance on the harness launch"
            )
        }
    }

    /// Proves two update-mode invariants without launching the app:
    /// update mode writes only the selected case/mode pair, and verify mode
    /// never creates a missing reference.
    func test_updateModeUpdatesOnlySelectedCaseAndMode() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "readlater-visual-update-\(UUID().uuidString)",
                isDirectory: true
            )
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VisualReferenceStore(root: root)

        let selectedMode = VisualMode(venue: "macos", viewport: "430x760", appearance: "light")
        let otherMode = VisualMode(venue: "macos", viewport: "390x844", appearance: "light")
        let unreferencedMode = VisualMode(
            venue: "macos",
            viewport: "1024x768",
            appearance: "light"
        )

        let first = try solidPNG(red: 1, green: 0, blue: 0)
        let second = try solidPNG(red: 0, green: 0, blue: 1)
        let replacement = try solidPNG(red: 0, green: 1, blue: 0)

        try store.record(actualPNG: first, mode: selectedMode, caseName: "01-entry")
        try store.record(actualPNG: second, mode: selectedMode, caseName: "01b-library")
        try store.record(actualPNG: second, mode: otherMode, caseName: "01-entry")

        let selection = VisualSelection(
            environment: [
                VisualSelection.updateKey: "1",
                VisualSelection.caseKey: "01-entry",
                VisualSelection.modeKey: selectedMode.id,
            ]
        )
        XCTAssertTrue(selection.isUpdating)
        XCTAssertTrue(selection.records(caseName: "01-entry", modeID: selectedMode.id))
        XCTAssertFalse(selection.records(caseName: "01b-library", modeID: selectedMode.id))
        XCTAssertFalse(selection.records(caseName: "01-entry", modeID: otherMode.id))

        let prefixed = VisualSelection(
            environment: [
                "TEST_RUNNER_\(VisualSelection.updateKey)": "1",
                "TEST_RUNNER_\(VisualSelection.caseKey)": "01-entry",
                "TEST_RUNNER_\(VisualSelection.modeKey)": selectedMode.id,
            ]
        )
        XCTAssertTrue(prefixed.isUpdating)
        XCTAssertTrue(prefixed.records(caseName: "01-entry", modeID: selectedMode.id))
        XCTAssertFalse(prefixed.records(caseName: "01b-library", modeID: selectedMode.id))
        XCTAssertFalse(prefixed.records(caseName: "01-entry", modeID: otherMode.id))

        let recorded = try store.update(
            actualPNG: replacement,
            mode: selectedMode,
            caseName: "01-entry",
            selection: selection
        )
        XCTAssertEqual(recorded, .recorded)

        let skippedCase = try store.update(
            actualPNG: replacement,
            mode: selectedMode,
            caseName: "01b-library",
            selection: selection
        )
        XCTAssertEqual(skippedCase, .skipped)

        let skippedMode = try store.update(
            actualPNG: replacement,
            mode: otherMode,
            caseName: "01-entry",
            selection: selection
        )
        XCTAssertEqual(skippedMode, .skipped)

        XCTAssertEqual(
            try Data(
                contentsOf: store.referenceURL(mode: selectedMode, caseName: "01-entry")
            ),
            replacement
        )
        XCTAssertEqual(
            try Data(
                contentsOf: store.referenceURL(mode: selectedMode, caseName: "01b-library")
            ),
            second
        )
        XCTAssertEqual(
            try Data(
                contentsOf: store.referenceURL(mode: otherMode, caseName: "01-entry")
            ),
            second
        )

        let verifySelection = VisualSelection(
            environment: [VisualSelection.updateKey: "0"]
        )
        XCTAssertFalse(verifySelection.isUpdating)
        let missing = try store.update(
            actualPNG: replacement,
            mode: unreferencedMode,
            caseName: "01-entry",
            selection: verifySelection
        )
        guard case .compared(.missingReference(path: _)) = missing else {
            XCTFail("verify mode should report a missing reference, got \(missing)")
            return
        }
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: store.referenceURL(mode: unreferencedMode, caseName: "01-entry").path
            ),
            "verify mode must never write a reference"
        )
    }

    /// Focused mismatch proof: a changed capture fails with actual and diff
    /// image attachments, and a matching capture passes.
    func test_changedCaptureReportsMismatchWithActualAndDiffAttachments() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "readlater-visual-mismatch-\(UUID().uuidString)",
                isDirectory: true
            )
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VisualReferenceStore(root: root)
        let mode = VisualMode(venue: "macos", viewport: "430x760", appearance: "light")
        let reference = try solidPNG(red: 1, green: 0, blue: 0)
        let changed = try solidPNG(red: 0, green: 1, blue: 0)
        try store.record(actualPNG: reference, mode: mode, caseName: "01-entry")

        let matched = store.compare(actualPNG: reference, mode: mode, caseName: "01-entry")
        XCTAssertEqual(matched, .matched)

        let mismatched = store.compare(actualPNG: changed, mode: mode, caseName: "01-entry")
        guard case let .mismatch(message, attachments) = mismatched else {
            XCTFail("changed capture should mismatch, got \(mismatched)")
            return
        }
        XCTAssertFalse(message.isEmpty)
        let names = Set(attachments.map(\.name))
        XCTAssertTrue(names.contains("01-entry-actual.png"))
        XCTAssertTrue(names.contains("01-entry-diff.png"))
        XCTAssertEqual(
            attachments.first { $0.name == "01-entry-actual.png" }?.data,
            changed
        )
        let diff = attachments.first { $0.name == "01-entry-diff.png" }?.data
        XCTAssertNotNil(diff)
        XCTAssertNotEqual(diff, changed)
    }

    private func validate(selection: VisualSelection) {
        let knownModes = Set(VisualMode.all.map(\.id))
        if let modeFilter = selection.modeFilter {
            let unknown = modeFilter.subtracting(knownModes)
            XCTAssertTrue(
                unknown.isEmpty,
                "unknown \(VisualSelection.modeKey): \(unknown.sorted().joined(separator: ", "))"
            )
        }
        if let caseFilter = selection.caseFilter {
            let unknown = caseFilter.subtracting(Self.expectedCases)
            XCTAssertTrue(
                unknown.isEmpty,
                "unknown \(VisualSelection.caseKey): \(unknown.sorted().joined(separator: ", "))"
            )
        }
    }

    private func handle(
        _ update: VisualUpdate,
        actualPNG: Data,
        caseName: String,
        mode: VisualMode
    ) {
        switch update {
        case .recorded, .skipped:
            return
        case let .compared(comparison):
            switch comparison {
            case .matched:
                return
            case let .missingReference(path):
                attach(actualPNG, name: "\(caseName)-actual.png")
                XCTFail(
                    "missing reference for \(caseName) in \(mode.id) at \(path); "
                        + "update with \(VisualSelection.updateKey)=1"
                )
            case let .unreadableReference(path):
                attach(actualPNG, name: "\(caseName)-actual.png")
                XCTFail("reference for \(caseName) in \(mode.id) is not a PNG: \(path)")
            case .unreadableCapture:
                XCTFail("captured PNG for \(caseName) in \(mode.id) could not be decoded")
            case let .mismatch(message, attachments):
                for attachment in attachments {
                    attach(attachment.data, name: attachment.name)
                }
                let precision = VisualTolerance.precision(for: caseName)
                XCTFail(
                    "\(caseName) in \(mode.id) differs at precision \(precision): \(message)"
                )
            }
        }
    }

    private func attach(_ data: Data, name: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private static func launchArguments(
        for mode: VisualMode,
        snapshots: URL,
        store: URL
    ) -> [String] {
        [
            "--debug.snapshot=\(snapshots.path)",
            "--debug.storeDir=\(store.path)",
            "--debug.preset=e2e",
            "--debug.appearance=\(mode.appearance)",
        ]
    }

    private func captureMode(_ mode: VisualMode) throws -> HarnessCapture {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent(
                "readlater-visual-\(mode.id)-\(UUID().uuidString)",
                isDirectory: true
            )
        let home = root.appendingPathComponent("home", isDirectory: true)
        let store = root.appendingPathComponent("store", isDirectory: true)
        let snapshots = root.appendingPathComponent("snapshots", isDirectory: true)
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: store, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: snapshots, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let app = XCUIApplication()
        app.launchArguments = Self.launchArguments(
            for: mode,
            snapshots: snapshots,
            store: store
        )
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.path
        app.launch()
        defer {
            // The snapshot harness exits itself after writing its terminal
            // marker. Wait for that exit instead of racing it with terminate().
            _ = app.wait(for: .notRunning, timeout: 10)
        }

        guard let markerURL = waitForMarker(in: snapshots, timeout: 180) else {
            throw VisualHarnessError.timedOut(
                "no snapshot marker for \(mode.id) within 180s"
            )
        }
        let markerData = try Data(contentsOf: markerURL)
        guard let marker = try? JSONDecoder().decode(HarnessMarker.self, from: markerData) else {
            throw VisualHarnessError.unreadableMarker(markerURL.path)
        }
        if markerURL.lastPathComponent != "snapshot-complete.json" || marker.status != "complete" {
            throw VisualHarnessError.failed(marker.failure ?? marker.status)
        }

        let files = Set(try fileManager.contentsOfDirectory(atPath: snapshots.path))
        let pngFiles = Set(files.filter { $0.hasSuffix(".png") })
        var pngs: [String: Data] = [:]
        for name in pngFiles {
            pngs[name] = try Data(contentsOf: snapshots.appendingPathComponent(name))
        }
        return HarnessCapture(marker: marker, pngFiles: pngFiles, pngs: pngs)
    }

    private func waitForMarker(in directory: URL, timeout: TimeInterval) -> URL? {
        let complete = directory.appendingPathComponent("snapshot-complete.json")
        let failed = directory.appendingPathComponent("snapshot-failed.json")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: failed.path) { return failed }
            if FileManager.default.fileExists(atPath: complete.path) { return complete }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        if FileManager.default.fileExists(atPath: failed.path) { return failed }
        if FileManager.default.fileExists(atPath: complete.path) { return complete }
        return nil
    }

    private func solidPNG(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 16,
                height: 16,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

private struct HarnessMarker: Decodable {
    let status: String
    let captured: [String]
    let failure: String?
    let scale: Double?
    let pixelWidth: Int?
    let pixelHeight: Int?
}

private struct HarnessCapture {
    let marker: HarnessMarker
    let pngFiles: Set<String>
    let pngs: [String: Data]
}

private enum VisualHarnessError: Error, CustomStringConvertible {
    case timedOut(String)
    case unreadableMarker(String)
    case failed(String)

    var description: String {
        switch self {
        case let .timedOut(reason):
            return reason
        case let .unreadableMarker(path):
            return "could not decode marker at \(path)"
        case let .failed(reason):
            return "snapshot harness failed: \(reason)"
        }
    }
}
