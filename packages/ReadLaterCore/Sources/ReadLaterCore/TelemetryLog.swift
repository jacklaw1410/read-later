import Foundation

public struct TelemetryEvent: Codable, Sendable, Hashable {
    public var t: Double
    public var iso: String
    public var session: String
    public var event: String
    public var fields: [String: String]

    public init(t: Double, iso: String, session: String, event: String, fields: [String: String] = [:]) {
        self.t = t
        self.iso = iso
        self.session = session
        self.event = event
        self.fields = fields
    }
}

public enum TelemetryName {
    public static let processStart = "launch.process_start"
    public static let entryReady = "launch.entry_ready"
    public static let firstFrame = "launch.first_frame"
    public static let entryTap = "entry.tap"
    public static let fetchStart = "fetch.start"
    public static let fetchHeaders = "fetch.headers"
    public static let fetchBodyDone = "fetch.body_done"
    public static let extractParsed = "extract.parsed"
    public static let planReady = "plan.ready"
    public static let speakEnqueued = "speech.enqueued"
    public static let firstWord = "speech.first_word"
    public static let runEnd = "run.end"
    public static let fetchSkipped = "fetch.skipped"
    public static let fetchFailed = "fetch.failed"
    public static let extractStart = "extract.start"
    public static let extractFailed = "extract.failed"
    public static let articleReady = "article.ready"
    public static let readerEntered = "reader.entered"
    public static let speechDidStart = "speech.did_start"
    public static let utteranceStart = "speech.utterance_start"
    public static let cardClose = "card.close"
    public static let readerOpen = "reader.open"
    public static let readerOpenBegin = "reader.open.begin"
    public static let readerOpenHoldStart = "reader.open.hold_start"
    public static let readerOpenHoldEnd = "reader.open.hold_end"
    public static let readerOpenAbort = "reader.open.abort"
    public static let playbackPlay = "playback.play"
    public static let playbackPause = "playback.pause"
    public static let playbackFinished = "playback.finished"
    public static let finishedMark = "finished.mark"
    public static let finishedUndo = "finished.undo"
    public static let lookupStart = "lookup.start"
    public static let lookupHit = "lookup.hit"
    public static let lookupMiss = "lookup.miss"
    public static let cardShown = "card.shown"
    public static let speedChange = "playback.speed_change"
    public static let holdStart = "hold.start"
    public static let holdEnd = "hold.end"
    public static let appHide = "app.hide"
    public static let appReturn = "app.return"
    public static let launchBuild = "launch.build"
    public static let tapPlay = "tap.play"
    public static let tapPause = "tap.pause"
    public static let scrubCommit = "scrub.commit"
    public static let scrubBegin = "scrub.begin"
    public static let speechDidPause = "speech.did_pause"
    public static let speechDidResume = "speech.did_resume"
    public static let speechEnqueue = "speech.enqueue"
    public static let speechDidFinish = "speech.did_finish"
    public static let speechWord = "speech.word"
    public static let speechHeartbeat = "speech.heartbeat"
    public static let speechDidCancel = "speech.did_cancel"
    public static let audioInterruption = "audio.interruption"
    public static let storeWrite = "store.write"
    public static let markerRequest = "marker.request"
    public static let frameSecond = "frame.second"
    public static let frameTapWindow = "frame.tap_window"
    public static let frameScrubWindow = "frame.scrub_window"
    public static let frameSpeedWindow = "frame.speed_window"
    public static let framePlaybackWindow = "frame.playback_window"
    public static let readerFirstFrame = "reader.first_frame"
}

public final class TelemetryLog: @unchecked Sendable {
    public static let defaultFileName = "telemetry.jsonl"
    public static let defaultMaxBytes = 1_048_576
    public static let defaultMaxFiles = 5
    public static let defaultRingCapacity = 200
    public static let defaultFlushDelay: TimeInterval = 1.0

    private static let stem = "telemetry"

    private let lock = NSLock()
    private let writeLock = NSLock()
    private let encoderLock = NSLock()
    private let queue = DispatchQueue(label: "app.readlater.telemetry", qos: .utility)

    private let encoder = JSONEncoder()
    /// UTC, with fractional seconds, and no trailing `Z`. The trailing `Z`
    /// may be absent; parsers must not require it.
    private let isoStyle: Date.ISO8601FormatStyle =
        .iso8601.year().month().day().time(includingFractionalSeconds: true)

    private var pending: [String] = []
    private var deadline: TimeInterval?
    private var flushScheduled = false
    private var ring: [TelemetryEvent] = []

    private var directory: URL?
    private let sessionID: String
    private let maxBytes: Int
    private let maxFiles: Int
    private let ringCapacity: Int
    private let flushDelay: TimeInterval
    private let clock: @Sendable () -> TimeInterval
    private let wall: @Sendable () -> Date
    private let originUptime: TimeInterval

    public init(
        directory: URL? = nil,
        sessionID: String = String(UUID().uuidString.prefix(8)),
        maxBytes: Int = defaultMaxBytes,
        maxFiles: Int = defaultMaxFiles,
        ringCapacity: Int = defaultRingCapacity,
        flushDelay: TimeInterval = defaultFlushDelay,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        wall: @escaping @Sendable () -> Date = Date.init,
        originUptime: TimeInterval? = nil
    ) {
        self.directory = directory
        self.sessionID = sessionID
        self.maxBytes = maxBytes
        self.maxFiles = maxFiles
        self.ringCapacity = ringCapacity
        self.flushDelay = flushDelay
        self.clock = clock
        self.wall = wall
        self.originUptime = originUptime ?? ProcessStart.uptime() ?? clock()
    }

    public var session: String { sessionID }

    public static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Telemetry", isDirectory: true)
    }

    public func setDirectory(_ url: URL?) {
        lock.withLock { directory = url }
    }

    public var configuredDirectory: URL? {
        lock.withLock { directory }
    }

    public func contains(event name: String, atOrAfter t: TimeInterval = 0) -> Bool {
        lock.withLock {
            ring.contains { $0.event == name && $0.t >= t }
        }
    }

    public func record(_ name: String, fields: [String: String] = [:]) {
        let event = TelemetryEvent(
            t: clock() - originUptime,
            iso: isoStyle.format(wall()),
            session: sessionID,
            event: name,
            fields: fields
        )
        let line: String = encoderLock.withLock {
            guard let data = try? encoder.encode(event),
                  let text = String(data: data, encoding: .utf8)
            else { return "" }
            return text
        }
        lock.withLock {
            if !line.isEmpty { pending.append(line) }
            ring.append(event)
            if ring.count > ringCapacity { ring.removeFirst(ring.count - ringCapacity) }
            if deadline == nil { deadline = clock() + flushDelay }
            if !flushScheduled {
                flushScheduled = true
                queue.asyncAfter(deadline: .now() + flushDelay) { [weak self] in
                    self?.flushAsync()
                }
            }
        }
    }

    public var pendingCount: Int {
        lock.withLock { pending.count }
    }

    public func tail(_ n: Int) -> [TelemetryEvent] {
        lock.withLock { Array(ring.suffix(max(0, n))) }
    }

    public func flushNow() {
        let lines = lock.withLock { () -> [String] in
            deadline = nil
            let out = pending
            pending = []
            return out
        }
        write(lines: lines)
    }

    public func flushIfDue() {
        let lines = lock.withLock { () -> [String] in
            guard let due = deadline, clock() >= due else { return [] }
            deadline = nil
            let out = pending
            pending = []
            return out
        }
        guard !lines.isEmpty else { return }
        write(lines: lines)
    }

    public func logFiles() -> [URL] {
        guard let dir = lock.withLock({ directory }) else { return [] }
        var out: [URL] = []
        let current = dir.appendingPathComponent(Self.fileName(stem: Self.stem))
        if FileManager.default.fileExists(atPath: current.path) { out.append(current) }
        for i in 1 ..< maxFiles {
            let url = dir.appendingPathComponent(Self.fileName(stem: Self.stem, index: i))
            if FileManager.default.fileExists(atPath: url.path) { out.append(url) }
        }
        return out
    }

    private func flushAsync() {
        let lines = lock.withLock { () -> [String] in
            flushScheduled = false
            deadline = nil
            let out = pending
            pending = []
            return out
        }
        write(lines: lines)
        lock.withLock {
            if !pending.isEmpty, !flushScheduled {
                flushScheduled = true
                queue.asyncAfter(deadline: .now() + flushDelay) { [weak self] in
                    self?.flushAsync()
                }
            }
        }
    }

    private func write(lines: [String]) {
        guard !lines.isEmpty else { return }
        guard let dir = lock.withLock({ directory }) else { return }
        writeLock.withLock {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                return
            }
            let current = dir.appendingPathComponent(Self.defaultFileName)
            rotateIfNeeded(current: current, incomingBytes: lines.joined(separator: "\n").utf8.count + 1)
            let text = lines.joined(separator: "\n") + "\n"
            guard let data = text.data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: current.path) {
                guard let handle = try? FileHandle(forWritingTo: current) else { return }
                defer { try? handle.close() }
                do {
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                } catch {
                    return
                }
            } else {
                try? data.write(to: current, options: .atomic)
            }
        }
    }

    private func rotateIfNeeded(current: URL, incomingBytes: Int) {
        let manager = FileManager.default
        let size = (try? manager.attributesOfItem(atPath: current.path)[.size] as? Int) ?? 0
        guard size + incomingBytes > maxBytes else { return }
        guard let dir = lock.withLock({ directory }) else { return }
        for i in stride(from: maxFiles - 1, through: 2, by: -1) {
            let older = dir.appendingPathComponent(Self.fileName(stem: Self.stem, index: i - 1))
            let newer = dir.appendingPathComponent(Self.fileName(stem: Self.stem, index: i))
            try? manager.removeItem(at: newer)
            if manager.fileExists(atPath: older.path) { try? manager.moveItem(at: older, to: newer) }
        }
        if maxFiles > 1 {
            let first = dir.appendingPathComponent(Self.fileName(stem: Self.stem, index: 1))
            try? manager.removeItem(at: first)
            if manager.fileExists(atPath: current.path) { try? manager.moveItem(at: current, to: first) }
        } else {
            try? manager.removeItem(at: current)
        }
    }

    private static func fileName(stem: String, index: Int? = nil) -> String {
        let base = index.map { "\(stem).\($0)" } ?? stem
        return "\(base).jsonl"
    }
}
