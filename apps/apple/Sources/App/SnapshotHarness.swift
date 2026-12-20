#if os(macOS) && (DEBUG || DEVELOPER)
import AppKit
import Foundation
import ReadLaterCore
import ReadLaterUI
import SwiftUI

private struct SnapshotMarker: Codable {
    struct Skipped: Codable {
        let name: String
        let reason: String
    }

    let status: String
    let captured: [String]
    let skipped: [Skipped]
    let failure: String?
    let scale: Double?
    let pixelWidth: Int?
    let pixelHeight: Int?
}

@MainActor
private struct SnapshotContext {
    let app: AppModel
    let registry: PackRegistry
    let telemetry: TelemetryHub
    let directory: URL
}

@MainActor
private struct SnapshotCase {
    enum Surface {
        case window
        case sheet
    }

    typealias Prepare = @MainActor (SnapshotContext) async throws -> Void
    typealias Readiness = @MainActor (SnapshotContext) async -> Bool
    typealias Skip = @MainActor (SnapshotContext) -> String?

    let name: String
    let surface: Surface
    let prepare: Prepare
    let readiness: Readiness?
    let skip: Skip?

    init(
        name: String,
        surface: Surface = .window,
        skip: Skip? = nil,
        readiness: Readiness? = nil,
        prepare: @escaping Prepare
    ) {
        self.name = name
        self.surface = surface
        self.skip = skip
        self.readiness = readiness
        self.prepare = prepare
    }
}

private enum SnapshotError: Error, CustomStringConvertible {
    case nondeterministicLaunch(String)
    case missingWindow(String)
    case windowPinMiss(String, NSSize, NSSize)
    case missingSheet(String)
    case emptyContent(String)
    case pixelSizeMismatch(String, String, String)
    case captureFailed(String, String)
    case readinessFailed(String, String)

    var description: String {
        switch self {
        case let .nondeterministicLaunch(detail):
            return "launch is not deterministic: \(detail)"
        case let .missingWindow(name):
            return "no window for \(name)"
        case let .windowPinMiss(name, actual, expected):
            return "window pin miss for \(name): got \(Int(actual.width))x\(Int(actual.height)), expected \(Int(expected.width))x\(Int(expected.height))"
        case let .missingSheet(name):
            return "no sheet for \(name)"
        case let .emptyContent(name):
            return "no content view for \(name)"
        case let .pixelSizeMismatch(name, actual, expected):
            return "pixel size mismatch for \(name): got \(actual), expected \(expected)"
        case let .captureFailed(name, reason):
            return "capture failed for \(name): \(reason)"
        case let .readinessFailed(name, reason):
            return "readiness failed for \(name): \(reason)"
        }
    }
}

/// Writes PNGs of the running window so the surface can be inspected without a
/// screen-recording permission.
///
/// Runs only when the app is launched with `--debug.snapshot=<dir>`. It drives
/// the same session the reader drives, so what it captures is the real
/// rendering, including the platform text views the wash lives in.
@MainActor
enum SnapshotHarness {
    static var isEnabled: Bool {
        DebugLaunch.options.snapshotDirectory != nil
    }

    private static let pinnedContentSize = NSSize(width: 430, height: 760)
    private static let completeMarkerName = "snapshot-complete.json"
    private static let failureMarkerName = "snapshot-failed.json"
    private static let forcedReadinessFailureKey = "READ_LATER_SNAPSHOT_FAIL_READINESS"

    static func run(app: AppModel, registry: PackRegistry, telemetry: TelemetryHub) async {
        let directory = outputDirectory()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            print("[snapshot] could not create \(directory.path): \(error)")
            NSApp.terminate(nil)
            return
        }
        removeMarkers(in: directory)
        let context = SnapshotContext(app: app, registry: registry, telemetry: telemetry, directory: directory)
        var captured: [String] = []
        var skipped: [SnapshotMarker.Skipped] = []
        var scale: Double?
        var pixelWidth: Int?
        var pixelHeight: Int?

        do {
            try requireDeterministicLaunch()
            // Start from no pack, so the offer is exercised and then resolved by
            // the real installer rather than by whatever a past run left behind.
            registry.remove()

            // Pin the window size before any capture. A restored frame from a
            // past run changes the capture size, and a pixel comparison then
            // fails for a reason that has nothing to do with the change.
            try await pinWindowSize()
            if let window = mainWindow() {
                scale = Double(window.backingScaleFactor)
                let pixels = pixelSize(for: window.backingScaleFactor)
                pixelWidth = pixels.width
                pixelHeight = pixels.height
            }
            await pause(1.4)

            for item in makeCases() {
                if let reason = item.skip?(context) {
                    print("[snapshot] skipped \(item.name): \(reason)")
                    skipped.append(SnapshotMarker.Skipped(name: item.name, reason: reason))
                    continue
                }
                try await item.prepare(context)
                var ready = true
                if let readiness = item.readiness {
                    ready = await readiness(context)
                }
                let forced = forcedReadinessFailureCase() == item.name
                if forced || !ready {
                    let reason = forced
                        ? "forced by \(forcedReadinessFailureKey)"
                        : "readiness check did not become true"
                    throw SnapshotError.readinessFailed(item.name, reason)
                }
                let result = try await capture(item, context: context)
                captured.append(item.name)
                scale = result.scale
                pixelWidth = result.pixelWidth
                pixelHeight = result.pixelHeight
            }

            let marker = SnapshotMarker(
                status: "complete",
                captured: captured,
                skipped: skipped,
                failure: nil,
                scale: scale,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight
            )
            try write(marker, named: completeMarkerName, into: directory)
            print("[snapshot] wrote \(captured.count) captures to \(directory.path)")
        } catch {
            let message = String(describing: error)
            print("[snapshot] failed: \(message)")
            let marker = SnapshotMarker(
                status: "failed",
                captured: captured,
                skipped: skipped,
                failure: message,
                scale: scale,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight
            )
            try? write(marker, named: failureMarkerName, into: directory)
        }

        telemetry.flush()
        NSApp.terminate(nil)
    }

    /// Every capture entry is one app state. Order matters where a case builds
    /// on the state the previous case left; adding a state edits only this list.
    private static func makeCases() -> [SnapshotCase] {
        [
            SnapshotCase(
                name: "01-entry",
                readiness: { _ in
                    await waitUntil { hasDrawableWindow() }
                },
                prepare: { _ in }
            ),
            SnapshotCase(
                name: "01b-library",
                surface: .sheet,
                readiness: { _ in
                    await waitUntil { mainWindow()?.attachedSheet != nil }
                },
                prepare: { context in
                    // The two Tier 2 surfaces both hang off the entry screen.
                    // Capture them here, before the reader covers the entry.
                    context.app.isLibraryPresented = true
                    await pause(0.7)
                }
            ),
            SnapshotCase(
                name: "01c-settings",
                surface: .sheet,
                readiness: { _ in
                    await waitUntil { mainWindow()?.attachedSheet != nil }
                },
                prepare: { context in
                    context.app.isLibraryPresented = false
                    await pause(0.6)
                    context.app.isSettingsPresented = true
                    await pause(0.7)
                }
            ),
            SnapshotCase(
                name: "02-entry-progress",
                prepare: { context in
                    context.app.isSettingsPresented = false
                    await pause(0.6)
                    // Press the real button through the window's event queue;
                    // the progress state lives between the press and the open.
                    try clickPrimaryAction()
                    await pause(0.35)
                }
            ),
            SnapshotCase(
                name: "03-reader",
                readiness: { context in
                    let ready = await waitUntil { context.app.session != nil }
                    if ready { await pause(0.4) }
                    return ready
                },
                prepare: { _ in
                    await pause(1.1)
                }
            ),
            SnapshotCase(
                name: "04-playing",
                readiness: { context in
                    await waitUntil { context.app.session?.playbackState.isPlaying == true }
                },
                prepare: { context in
                    let session = try requireSession(context, "04-playing")
                    session.togglePlay()
                    await pause(0.4)
                }
            ),
            SnapshotCase(
                name: "05-playing-scrolled",
                prepare: { context in
                    let session = try requireSession(context, "05-playing-scrolled")
                    // The audio engine in this launch delivers no word boundaries,
                    // so the wash is advanced here at the measured reference pace
                    // (429 ms a word) instead of waiting for speech callbacks.
                    await advance(24, session: session)
                }
            ),
            SnapshotCase(
                name: "06-hold",
                readiness: { context in
                    await waitUntil { context.app.session?.playbackState.isHeld == true }
                },
                prepare: { context in
                    let session = try requireSession(context, "06-hold")
                    await advance(60, session: session)
                    session.holdFollowing()
                    await pause(0.4)
                }
            ),
            SnapshotCase(
                name: "07-footnote",
                readiness: { context in
                    await waitUntil { context.app.session?.lookup.state.note != nil }
                },
                prepare: { context in
                    let session = try requireSession(context, "07-footnote")
                    session.endHold()
                    session.togglePlay()
                    await pause(0.4)
                    session.openNote(0)
                    await pause(0.8)
                }
            ),
            SnapshotCase(
                name: "07b-after-note",
                readiness: { context in
                    await waitUntil { context.app.session?.lookup.state.note == nil }
                },
                prepare: { context in
                    let session = try requireSession(context, "07b-after-note")
                    session.lookup.closeNote()
                    await pause(0.25)
                }
            ),
            SnapshotCase(
                name: "08-middle-blocks",
                prepare: { context in
                    let session = try requireSession(context, "08-middle-blocks")
                    // The block gallery: tables, code, figures, maths and notes all
                    // live in the middle of the reader fixture.
                    session.scrub(toFraction: 0.62)
                    await pause(0.9)
                }
            ),
            SnapshotCase(
                name: "09-notes",
                prepare: { context in
                    let session = try requireSession(context, "09-notes")
                    session.scrub(toFraction: 0.93)
                    await pause(0.7)
                }
            ),
            SnapshotCase(
                name: "10-miss-offer",
                readiness: { context in
                    await waitUntil { isMissCard(context.app.session?.lookup.state.card) }
                },
                prepare: { context in
                    let session = try requireSession(context, "10-miss-offer")
                    session.scrub(toFraction: 0.05)
                    await pause(0.5)
                    session.lookup.tap(slot: nil, word: "out-argues")
                    await pause(0.9)
                }
            ),
            SnapshotCase(
                name: "11-miss-resolved",
                readiness: { context in
                    await waitUntil { isHitCard(context.app.session?.lookup.state.card) }
                },
                prepare: { context in
                    let session = try requireSession(context, "11-miss-resolved")
                    await session.lookup.installPack()
                    await pause(1.6)
                }
            ),
            SnapshotCase(
                name: "12-hit",
                readiness: { context in
                    await waitUntil { isHitCard(context.app.session?.lookup.state.card) }
                },
                prepare: { context in
                    let session = try requireSession(context, "12-hit")
                    session.lookup.closeCard()
                    await pause(0.3)
                    session.lookup.tap(slot: nil, word: "susurrus")
                    await pause(0.9)
                }
            ),
            SnapshotCase(
                name: "13-wrapping-token",
                skip: { context in
                    guard context.app.session != nil else { return nil }
                    return wrappingTokenSlot(in: context.app) == nil
                        ? "fixture has no wrapping token slot"
                        : nil
                },
                readiness: { context in
                    guard let session = context.app.session,
                          let slot = wrappingTokenSlot(in: context.app)
                    else { return false }
                    return await waitUntil { session.washWordIndex >= slot.index }
                },
                prepare: { context in
                    let session = try requireSession(context, "13-wrapping-token")
                    // The hit card covers the lower half and blocks
                    // wash-following, so close it first. A scrub jump does not
                    // scroll there either: only a visible block asks to be
                    // revealed, and the fixture blocks sit at the end of the
                    // document. Creep the wash forward word by word, as
                    // `advance` does, so following carries the viewport to
                    // them.
                    await closeCardIfNeeded(session)
                    guard let slot = wrappingTokenSlot(in: context.app) else {
                        throw SnapshotError.readinessFailed("13-wrapping-token", "wrapping token slot disappeared")
                    }
                    await creep(to: slot, session: session)
                }
            ),
            SnapshotCase(
                name: "14-cjk",
                skip: { context in
                    guard context.app.session != nil else { return nil }
                    return cjkSlot(in: context.app) == nil ? "fixture has no CJK slot" : nil
                },
                readiness: { context in
                    guard let session = context.app.session,
                          let slot = cjkSlot(in: context.app)
                    else { return false }
                    return await waitUntil { session.washWordIndex >= slot.index }
                },
                prepare: { context in
                    let session = try requireSession(context, "14-cjk")
                    await closeCardIfNeeded(session)
                    guard let slot = cjkSlot(in: context.app) else {
                        throw SnapshotError.readinessFailed("14-cjk", "CJK slot disappeared")
                    }
                    await creep(to: slot, session: session)
                }
            ),
            SnapshotCase(
                name: "15-list-ordered",
                skip: { context in
                    guard context.app.session != nil else { return nil }
                    return listSlot(ordered: true, in: context.app) == nil
                        ? "fixture has no ordered list item"
                        : nil
                },
                readiness: { context in
                    guard let session = context.app.session,
                          let slot = listSlot(ordered: true, in: context.app)
                    else { return false }
                    return await waitUntil { session.washWordIndex >= slot.index }
                },
                prepare: { context in
                    // R8: list markers. The demo's seeded lists sit near the
                    // end. Creep the wash to the first item of each list so
                    // following reveals the gutters: ordinals on the ordered
                    // list, bullets on the unordered.
                    let session = try requireSession(context, "15-list-ordered")
                    await closeCardIfNeeded(session)
                    guard let slot = listSlot(ordered: true, in: context.app) else {
                        throw SnapshotError.readinessFailed("15-list-ordered", "ordered list slot disappeared")
                    }
                    await creep(to: slot, session: session)
                }
            ),
            SnapshotCase(
                name: "16-list-unordered",
                skip: { context in
                    guard context.app.session != nil else { return nil }
                    return listSlot(ordered: false, in: context.app) == nil
                        ? "fixture has no unordered list item"
                        : nil
                },
                readiness: { context in
                    guard let session = context.app.session,
                          let slot = listSlot(ordered: false, in: context.app)
                    else { return false }
                    return await waitUntil { session.washWordIndex >= slot.index }
                },
                prepare: { context in
                    let session = try requireSession(context, "16-list-unordered")
                    await closeCardIfNeeded(session)
                    guard let slot = listSlot(ordered: false, in: context.app) else {
                        throw SnapshotError.readinessFailed("16-list-unordered", "unordered list slot disappeared")
                    }
                    await creep(to: slot, session: session)
                }
            ),
        ]
    }

    private static func requireDeterministicLaunch() throws {
        let options = DebugLaunch.options
        if options.appearance == nil || options.locale == nil || options.animations {
            throw SnapshotError.nondeterministicLaunch(
                "pass --debug.appearance=light|dark, --debug.locale=<locale> and --debug.animations=off"
            )
        }
    }

    private static func forcedReadinessFailureCase() -> String? {
        guard let raw = ProcessInfo.processInfo.environment[forcedReadinessFailureKey],
              !raw.isEmpty
        else { return nil }
        return raw
    }

    private static func requireSession(_ context: SnapshotContext, _ name: String) throws -> ReaderSession {
        guard let session = context.app.session else {
            throw SnapshotError.readinessFailed(name, "no reader session")
        }
        return session
    }

    private static func isMissCard(_ card: PaperCard?) -> Bool {
        guard let card else { return false }
        if case .miss = card { return true }
        return false
    }

    private static func isHitCard(_ card: PaperCard?) -> Bool {
        guard let card else { return false }
        if case .hit = card { return true }
        return false
    }

    private static func wrappingTokenSlot(in app: AppModel) -> WordSlot? {
        app.session?.spoken.words.first {
            $0.text.hasPrefix("supercalifragilisticexpialidocioussupercalifragilisticexpialidocious")
        }
    }

    private static func cjkSlot(in app: AppModel) -> WordSlot? {
        app.session?.spoken.words.first(where: { $0.text.hasPrefix("慢讀") })
    }

    private static func listSlot(ordered: Bool, in app: AppModel) -> WordSlot? {
        guard let session = app.session,
              let block = session.document.readingOrder.first(where: {
                  $0.kind == .list && (($0.ordinal != nil) == ordered)
              })
        else { return nil }
        return session.spoken.words.first(where: { $0.blockID == block.id })
    }

    private static func closeCardIfNeeded(_ session: ReaderSession) async {
        guard session.lookup.state.card != nil else { return }
        session.lookup.closeCard()
        await pause(0.6)
    }

    /// Creeps the wash to `slot` word by word so the case captures once
    /// following has revealed its block. Debug launches get no word boundaries,
    /// so the harness steps the wash like `advance` and lets the reader's own
    /// reveal carry the viewport to the target.
    private static func creep(to slot: WordSlot, session: ReaderSession) async {
        while session.washWordIndex < slot.index {
            session.simulateWash(toWord: min(slot.index, session.washWordIndex + 1))
            await pause(0.02)
        }
        await pause(0.9)
    }

    /// Moves the wash forward by `words`.
    ///
    /// Debug and Developer builds only, and only the wash: the run-loop and the
    /// transport stay real. The pause after the loop is what the screenshots
    /// need, so the platform text view can scroll the new word into place.
    private static func advance(_ words: Int, session: ReaderSession) async {
        for _ in 0 ..< words {
            session.simulateWash(toWord: session.washWordIndex + 1)
            await pause(0.02)
        }
        await pause(0.3)
    }

    /// Sends a click into the window's own event queue. No accessibility
    /// permission is involved, so this works in a headless-ish launch.
    ///
    /// The button is found in this process's own accessibility tree, so the
    /// click follows the layout instead of a remembered coordinate.
    private static func clickPrimaryAction() throws {
        guard let window = mainWindow() else {
            throw SnapshotError.missingWindow("02-entry-progress")
        }
        // SwiftUI does not populate the accessibility tree for a window that
        // was never focused, so the button is found by sweeping the column it
        // must occupy. The form is vertically centred, so the button lies
        // between half and four fifths of the height. A click on anything
        // else on this screen only moves focus.
        let height = window.frame.height
        let width = window.frame.width
        for fraction in stride(from: 0.52, through: 0.80, by: 0.035) {
            click(at: NSPoint(x: width / 2, y: height * (1 - fraction)), in: window)
        }
    }

    private static func click(at point: NSPoint, in window: NSWindow) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ) else { continue }
            window.sendEvent(event)
        }
    }

    private static func scrollOffsetText() -> String {
        guard let window = mainWindow(),
              let scrollView = findScrollView(in: window.contentView)
        else { return "none" }
        let doc = scrollView.documentView?.frame.height ?? -1
        return "offset=\(Int(scrollView.contentView.bounds.origin.y)) clip=\(Int(scrollView.contentSize.height)) doc=\(Int(doc)) count=\(scrollViewCount(in: window.contentView))"
    }

    private static func scrollViewCount(in view: NSView?) -> Int {
        guard let view else { return 0 }
        var total = view is NSScrollView ? 1 : 0
        for child in view.subviews { total += scrollViewCount(in: child) }
        return total
    }

    private static func findScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scrollView = view as? NSScrollView, scrollView.hasVerticalScroller || scrollView.documentView != nil {
            return scrollView
        }
        for child in view.subviews {
            if let hit = findScrollView(in: child) { return hit }
        }
        return nil
    }

    private static func mainWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.sheetParent == nil }
    }

    private static func hasDrawableWindow() -> Bool {
        guard let view = mainWindow()?.contentView else { return false }
        return view.bounds.width > 0 && view.bounds.height > 0
    }

    /// Sets the window to the design's phone-sized frame, and holds it there.
    ///
    /// AppKit can restore a frame from the previous run, and SwiftUI can apply
    /// `.defaultSize` after the first layout pass. Both arrive late, so this
    /// polls until the content size is the one the capture expects.
    private static func pinWindowSize() async throws {
        let size = pinnedContentSize
        func fits(_ actual: NSSize) -> Bool {
            abs(actual.width - size.width) < 1 && abs(actual.height - size.height) < 1
        }
        for _ in 0 ..< 40 {
            guard let window = mainWindow() else {
                await pause(0.05)
                continue
            }
            window.isRestorable = false
            // A resizable titled window is clamped to the screen's visible
            // height. Drop resizability while pinning so a 760-point content
            // frame still fits on a short CI display; the captured content is
            // unchanged, and a window that still refuses the size fails below.
            window.styleMask = window.styleMask.subtracting(.resizable)
            let actual = window.contentView?.bounds.size ?? .zero
            if fits(actual) { return }
            window.setContentSize(size)
            window.setFrameOrigin(NSPoint(x: 80, y: 80))
            await pause(0.05)
        }
        guard let window = mainWindow() else {
            throw SnapshotError.missingWindow("window")
        }
        let actual = window.contentView?.bounds.size ?? .zero
        if fits(actual) { return }
        throw SnapshotError.windowPinMiss("window", actual, size)
    }

    private static func pinSheetSize(_ sheet: NSWindow, named name: String) async throws {
        let size = pinnedContentSize
        func fits(_ actual: NSSize) -> Bool {
            abs(actual.width - size.width) < 1 && abs(actual.height - size.height) < 1
        }
        sheet.isRestorable = false
        sheet.styleMask = sheet.styleMask.subtracting(.resizable)
        for _ in 0 ..< 40 {
            let actual = sheet.contentView?.bounds.size ?? .zero
            if fits(actual) { return }
            sheet.setContentSize(size)
            await pause(0.05)
        }
        guard let view = sheet.contentView else {
            throw SnapshotError.emptyContent(name)
        }
        let actual = view.bounds.size
        if fits(actual) { return }
        throw SnapshotError.windowPinMiss(name, actual, size)
    }

    private static func pixelSize(for scale: CGFloat) -> (width: Int, height: Int) {
        (
            width: Int((pinnedContentSize.width * scale).rounded()),
            height: Int((pinnedContentSize.height * scale).rounded())
        )
    }

    private static func waitUntil(
        seconds: Double = 5,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            await pause(0.05)
        }
        return condition()
    }

    private static func outputDirectory() -> URL {
        if let raw = DebugLaunch.options.snapshotDirectory {
            return URL(fileURLWithPath: raw)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("readlater-snapshots")
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private struct CaptureResult {
        let scale: Double
        let pixelWidth: Int
        let pixelHeight: Int
    }

    private static func capture(_ item: SnapshotCase, context: SnapshotContext) async throws -> CaptureResult {
        guard let main = mainWindow() else {
            throw SnapshotError.missingWindow(item.name)
        }
        let window: NSWindow
        switch item.surface {
        case .window:
            window = main
        case .sheet:
            guard let sheet = main.attachedSheet else {
                throw SnapshotError.missingSheet(item.name)
            }
            try await pinSheetSize(sheet, named: item.name)
            await pause(0.15)
            window = sheet
        }
        guard let view = window.contentView,
              view.bounds.width > 0, view.bounds.height > 0
        else {
            throw SnapshotError.emptyContent(item.name)
        }
        let expected = pinnedContentSize
        if abs(view.bounds.width - expected.width) >= 1 || abs(view.bounds.height - expected.height) >= 1 {
            throw SnapshotError.windowPinMiss(item.name, view.bounds.size, expected)
        }
        let scale = window.backingScaleFactor
        let pixels = pixelSize(for: scale)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw SnapshotError.captureFailed(item.name, "bitmap image rep unavailable")
        }
        if rep.pixelsWide != pixels.width || rep.pixelsHigh != pixels.height {
            throw SnapshotError.pixelSizeMismatch(
                item.name,
                "\(rep.pixelsWide)x\(rep.pixelsHigh)",
                "\(pixels.width)x\(pixels.height)"
            )
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw SnapshotError.captureFailed(item.name, "PNG encoding failed")
        }
        let url = context.directory.appendingPathComponent("\(item.name).png")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw SnapshotError.captureFailed(item.name, "write failed: \(error)")
        }
        print("[snapshot] \(url.path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
        return CaptureResult(scale: Double(scale), pixelWidth: pixels.width, pixelHeight: pixels.height)
    }

    private static func removeMarkers(in directory: URL) {
        for name in [completeMarkerName, failureMarkerName] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static func write(_ marker: SnapshotMarker, named name: String, into directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(marker)
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}
#endif

#if os(macOS) && (DEBUG || DEVELOPER)
import AppKit

extension NSRect {
    var center: NSPoint { NSPoint(x: midX, y: midY) }
}

/// Depth-first search of this process's accessibility tree. SwiftUI builds the
/// tree from the view hierarchy, and a visible button carries its label.
@MainActor
func accessibilityElement(labelled label: String, in window: NSWindow) -> NSAccessibilityElement? {
    guard let root = window.contentView else { return nil }
    return search(element: root, label: label, depth: 0)
}

@MainActor
private func search(element: Any, label: String, depth: Int) -> NSAccessibilityElement? {
    guard depth < 40 else { return nil }
    if let object = element as? NSAccessibilityProtocol,
       object.accessibilityLabel() == label
    {
        // The protocol is shared, but only the concrete element type carries
        // the frame we need for a synthetic click.
        if let concrete = element as? NSAccessibilityElement {
            return concrete
        }
        if let view = element as? NSView {
            let element = NSAccessibilityElement()
            element.setAccessibilityParent(view)
            element.setAccessibilityFrame(view.accessibilityFrame())
            element.setAccessibilityLabel(label)
            return element
        }
    }
    guard let children = (element as? NSAccessibilityProtocol)?.accessibilityChildren() else { return nil }
    for child in children {
        if let hit = search(element: child, label: label, depth: depth + 1) {
            return hit
        }
    }
    return nil
}
#endif
