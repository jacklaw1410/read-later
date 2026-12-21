#if (os(macOS) || os(iOS)) && (DEBUG || DEVELOPER)
import Foundation
import ReadLaterCore
import ReadLaterUI
import SwiftUI

private struct SnapshotMarker: Codable {
    let status: String
    let captured: [String]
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

enum SnapshotSurface {
    case window
    case sheet
}

/// One appearance a snapshot can pin, independent of the launch mode.
enum SnapshotAppearance {
    case light
    case dark
}

@MainActor
private struct SnapshotCase {
    typealias Prepare = @MainActor (SnapshotContext) async throws -> Void
    typealias Readiness = @MainActor (SnapshotContext) async -> Bool

    let name: String
    let surface: SnapshotSurface
    let prepare: Prepare
    let readiness: Readiness?
    let size: CGSize?
    let appearance: SnapshotAppearance?

    init(
        name: String,
        surface: SnapshotSurface = .window,
        readiness: Readiness? = nil,
        size: CGSize? = nil,
        appearance: SnapshotAppearance? = nil,
        prepare: @escaping Prepare
    ) {
        self.name = name
        self.surface = surface
        self.prepare = prepare
        self.readiness = readiness
        self.size = size
        self.appearance = appearance
    }
}

struct SnapshotCaptureResult {
    let pngData: Data
    let scale: Double
    let pixelWidth: Int
    let pixelHeight: Int
}

enum SnapshotError: Error, CustomStringConvertible {
    case missingWindow(String)
    case missingSheet(String)
    case emptyContent(String)
    case pixelSizeMismatch(String, String, String)
    case captureFailed(String, String)
    case readinessFailed(String, String)

    var description: String {
        switch self {
        case let .missingWindow(name):
            return "no window for \(name)"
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
    /// The appearance every snapshot uses. Modes select it through
    /// `--debug.appearance=light|dark` after the e2e preset; unset or `system`
    /// resolves to light so host settings cannot change pixels. Each mode owns
    /// its platform and SwiftUI appearance here.
    nonisolated static var appearance: Appearance {
        switch DebugLaunch.options.appearance {
        case .dark: return .dark
        case .light, .system, nil: return .light
        }
    }

    static var isEnabled: Bool {
        DebugLaunch.options.snapshotDirectory != nil
    }

    /// The phone frame every capture pins to, shared by the capture adapters.
    static let phoneContentSize = CGSize(width: 430, height: 760)

    private static let completeMarkerName = "snapshot-complete.json"
    private static let failureMarkerName = "snapshot-failed.json"
    private static let forcedReadinessFailureKey = "READ_LATER_SNAPSHOT_FAIL_READINESS"
    /// The E2E test opts into the sheet matrix; the visual suite keeps its
    /// fixed phone frame and committed baselines.
    private static let matrixEnvironmentKey = "READ_LATER_SNAPSHOT_MATRIX"

    static func run(app: AppModel, registry: PackRegistry, telemetry: TelemetryHub) async {
        let directory = outputDirectory()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            print("[snapshot] could not create \(directory.path): \(error)")
            SnapshotCapture.terminate()
            return
        }
        removeMarkers(in: directory)
        let context = SnapshotContext(app: app, registry: registry, telemetry: telemetry, directory: directory)
        var captured: [String] = []
        var scale: Double?
        var pixelWidth: Int?
        var pixelHeight: Int?

        do {
            SnapshotCapture.configureAppearance()
            defer { SnapshotCapture.configureAppearance() }
            // Start from no pack, so the offer is exercised and then resolved by
            // the real installer rather than by whatever a past run left behind.
            registry.remove()

            // Pin the window size before any capture. A restored frame from a
            // past run changes the capture size, and a pixel comparison then
            // fails for a reason that has nothing to do with the change.
            await SnapshotCapture.pinWindowSize()
            if let metrics = SnapshotCapture.windowMetrics() {
                scale = metrics.scale
                pixelWidth = metrics.width
                pixelHeight = metrics.height
            }
            await pause(1.4)

            for item in makeCases() {
                if let appearance = item.appearance {
                    SnapshotCapture.applyAppearance(appearance)
                    await pause(0.25)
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
                failure: message,
                scale: scale,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight
            )
            try? write(marker, named: failureMarkerName, into: directory)
        }

        telemetry.flush()
        SnapshotCapture.terminate()
    }

    /// Every capture entry is one app state. Order matters where a case builds
    /// on the state the previous case left; adding a state edits only this list.
    private static func makeCases() -> [SnapshotCase] {
        var cases: [SnapshotCase] = [
            SnapshotCase(
                name: "01-entry",
                readiness: { _ in
                    await waitUntil { SnapshotCapture.hasDrawableWindow() }
                },
                prepare: { _ in }
            ),
            SnapshotCase(
                name: "01b-library",
                surface: .sheet,
                readiness: { _ in
                    await waitUntil { SnapshotCapture.isSheetPresented() }
                },
                prepare: { context in
                    // The two Tier 2 surfaces both hang off the entry screen.
                    // Capture them here, before the reader covers the entry.
                    context.app.isLibraryPresented = true
                    await pause(1.0)
                }
            ),
            SnapshotCase(
                name: "01c-settings",
                surface: .sheet,
                readiness: { _ in
                    await waitUntil { SnapshotCapture.isSheetPresented() }
                },
                prepare: { context in
                    context.app.isLibraryPresented = false
                    await pause(0.6)
                    context.app.isSettingsPresented = true
                    await pause(1.0)
                }
            ),
            SnapshotCase(
                name: "02-entry-progress",
                prepare: { context in
                    context.app.isSettingsPresented = false
                    await pause(0.6)
                    // macOS presses the real button through the window's event
                    // queue; the progress state lives between the press and the
                    // open. iOS has no public in-process event injection, so its
                    // adapter invokes the same sample-open path the button uses.
                    let since = context.telemetry.telemetryLog.tail(1).last?.t ?? 0
                    try await SnapshotCapture.triggerPrimaryAction(app: context.app, name: "02-entry-progress")
                    let ready = await waitUntil {
                        context.telemetry.telemetryLog.contains(
                            event: TelemetryName.readerFirstFrame,
                            atOrAfter: since
                        )
                    }
                    guard ready else {
                        throw SnapshotError.readinessFailed(
                            "02-entry-progress",
                            "reader.first_frame was not recorded"
                        )
                    }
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
                    session.detachVoiceWashCallbacks()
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
                    // Cycle Hold once so the wash reveal settles on the same
                    // scroll offset every run; coalesced SwiftUI updates can
                    // otherwise skip the reveal after leaving hold.
                    session.holdFollowing()
                    await pause(0.2)
                    session.endHold()
                    await pause(0.2)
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
                    await waitUntil { context.app.session?.lookup.state.card != nil }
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
                    if let slot = wrappingTokenSlot(in: context.app) {
                        await creep(to: slot, session: session)
                    }
                }
            ),
            SnapshotCase(
                name: "14-cjk",
                readiness: { context in
                    guard let session = context.app.session,
                          let slot = cjkSlot(in: context.app)
                    else { return false }
                    return await waitUntil { session.washWordIndex >= slot.index }
                },
                prepare: { context in
                    let session = try requireSession(context, "14-cjk")
                    await closeCardIfNeeded(session)
                    if let slot = cjkSlot(in: context.app) {
                        await creep(to: slot, session: session)
                    }
                }
            ),
            SnapshotCase(
                name: "15-list-ordered",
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
                    if let slot = listSlot(ordered: true, in: context.app) {
                        await creep(to: slot, session: session)
                    }
                }
            ),
            SnapshotCase(
                name: "16-list-unordered",
                readiness: { context in
                    guard let session = context.app.session,
                          let slot = listSlot(ordered: false, in: context.app)
                    else { return false }
                    return await waitUntil { session.washWordIndex >= slot.index }
                },
                prepare: { context in
                    let session = try requireSession(context, "16-list-unordered")
                    await closeCardIfNeeded(session)
                    if let slot = listSlot(ordered: false, in: context.app) {
                        await creep(to: slot, session: session)
                    }
                }
            ),
        ]
        #if os(macOS)
        if ProcessInfo.processInfo.environment[matrixEnvironmentKey] == "1",
           let index = cases.firstIndex(where: { $0.name == "01c-settings" }) {
            cases.insert(contentsOf: sheetMatrixCases(), at: index + 1)
        }
        #endif
        return cases
    }

    /// The sheet chrome matrix: both sheets at both phone widths, in both
    /// appearances. Every entry pins its own size and appearance, so the
    /// captures prove the chrome at each combination instead of one.
    private static func sheetMatrixCases() -> [SnapshotCase] {
        let widths: [CGFloat] = [390, 430]
        let appearances: [(SnapshotAppearance, String)] = [(.light, "light"), (.dark, "dark")]
        func ensure(
            _ present: @escaping @MainActor (SnapshotContext) -> Bool,
            show: @escaping @MainActor (SnapshotContext) -> Void
        ) -> SnapshotCase.Prepare {
            { context in
                guard !present(context) else { return }
                show(context)
                await pause(0.9)
            }
        }
        let showLibrary = ensure({ $0.app.isLibraryPresented }) { context in
            context.app.isSettingsPresented = false
            context.app.isLibraryPresented = true
        }
        let showSettings = ensure({ $0.app.isSettingsPresented }) { context in
            context.app.isLibraryPresented = false
            context.app.isSettingsPresented = true
        }
        let bases: [(String, SnapshotCase.Prepare)] = [
            ("01b-library", showLibrary),
            ("01c-settings", showSettings),
        ]
        return bases.flatMap { entry in
            let (base, prepare) = entry
            return appearances.flatMap { entry in
                let (appearance, label) = entry
                return widths.map { width in
                    SnapshotCase(
                        name: "\(base)-\(Int(width))-\(label)",
                        surface: .sheet,
                        readiness: { _ in
                            await waitUntil { SnapshotCapture.isSheetPresented() }
                        },
                        size: CGSize(width: width, height: phoneContentSize.height),
                        appearance: appearance,
                        prepare: prepare
                    )
                }
            }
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

    static func waitUntil(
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

    static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func capture(_ item: SnapshotCase, context: SnapshotContext) async throws -> SnapshotCaptureResult {
        let result = try await SnapshotCapture.capture(name: item.name, surface: item.surface, size: item.size)
        let url = context.directory.appendingPathComponent("\(item.name).png")
        do {
            try result.pngData.write(to: url, options: .atomic)
        } catch {
            throw SnapshotError.captureFailed(item.name, "write failed: \(error)")
        }
        print("[snapshot] \(url.path) \(result.pixelWidth)x\(result.pixelHeight)")
        return result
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
