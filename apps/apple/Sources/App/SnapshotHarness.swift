#if (os(macOS) || os(iOS)) && DEVELOPER
import Foundation
import ReadLaterCore
import ReadLaterUI
import SwiftUI

struct SnapshotSystemLookup: LookupProvider {
    func lookup(_ word: String) async -> LookupOutcome { .miss(.notInDictionary) }
}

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

@MainActor
private struct SnapshotCase {
    typealias Prepare = @MainActor (SnapshotContext) async throws -> Void
    typealias Readiness = @MainActor (SnapshotContext) async -> Bool

    let name: String
    let surface: SnapshotSurface
    let prepare: Prepare
    let readiness: Readiness?

    init(
        name: String,
        surface: SnapshotSurface = .window,
        readiness: Readiness? = nil,
        prepare: @escaping Prepare
    ) {
        self.name = name
        self.surface = surface
        self.prepare = prepare
        self.readiness = readiness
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

@MainActor
enum SnapshotHarness {
    nonisolated static var appearance: Appearance {
        switch DebugLaunch.options.appearance {
        case .dark: return .dark
        case .light, .system, nil: return .light
        }
    }

    static var isEnabled: Bool {
        DebugLaunch.options.snapshotDirectory != nil
    }

    private static let completeMarkerName = "snapshot-complete.json"
    private static let failureMarkerName = "snapshot-failed.json"
    private static let forcedReadinessFailureKey = "READ_LATER_SNAPSHOT_FAIL_READINESS"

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
            registry.remove()

            await SnapshotCapture.pinWindowSize()
            if let metrics = SnapshotCapture.windowMetrics() {
                scale = metrics.scale
                pixelWidth = metrics.width
                pixelHeight = metrics.height
            }
            await pause(1.4)

            for item in makeCases() {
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

    private static func makeCases() -> [SnapshotCase] {
        [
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

    private static func creep(to slot: WordSlot, session: ReaderSession) async {
        while session.washWordIndex < slot.index {
            session.simulateWash(toWord: min(slot.index, session.washWordIndex + 1))
            await pause(0.02)
        }
        await pause(0.9)
    }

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
        let result = try await SnapshotCapture.capture(name: item.name, surface: item.surface)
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
