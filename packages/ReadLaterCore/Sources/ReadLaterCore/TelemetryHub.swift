import Dispatch
import Foundation

#if canImport(os)
import os
#endif

/// True process start as uptime seconds, via sysctl. `ProcessInfo.systemUptime`
/// is seconds since boot, so start minus boot time lands on the same basis.
/// Falls back to nil; the caller then uses hub init time and says so.
enum ProcessStart {
    static func uptime() -> TimeInterval? {
        #if canImport(Darwin)
        let start = procStartTime()
        let boot = bootTime()
        guard start.tv_sec != 0, boot.tv_sec != 0 else { return nil }
        let startEpoch = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        let bootEpoch = Double(boot.tv_sec) + Double(boot.tv_usec) / 1_000_000
        let uptime = startEpoch - bootEpoch
        guard uptime >= 0, uptime < ProcessInfo.processInfo.systemUptime + 1 else { return nil }
        return uptime
        #else
        return nil
        #endif
    }

    #if canImport(Darwin)
    private static func procStartTime() -> timeval {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let result: Int32 = mib.withUnsafeMutableBufferPointer { ptr in
            sysctl(ptr.baseAddress, 4, &info, &size, nil, 0)
        }
        guard result == 0 else { return timeval() }
        return info.kp_proc.p_starttime
    }

    private static func bootTime() -> timeval {
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        let result: Int32 = mib.withUnsafeMutableBufferPointer { ptr in
            sysctl(ptr.baseAddress, 2, &boot, &size, nil, 0)
        }
        guard result == 0 else { return timeval() }
        return boot
    }
    #endif
}

final class SignpostEmitter: @unchecked Sendable {
    private let lock = NSLock()
    #if canImport(os)
    private let poster = OSSignposter(subsystem: "app.readlater", category: "ttfw")
    private let interactionPoster = OSSignposter(subsystem: "app.readlater", category: "interaction")
    private var run: OSSignpostIntervalState?
    private var runID: OSSignpostID?
    private var launch: OSSignpostIntervalState?
    private var launchID: OSSignpostID?
    private var interactionActive: [String: OSSignpostIntervalState] = [:]
    #else
    private var runActive = false
    private var interactionActiveNames: Set<String> = []
    #endif

    static let interactionNames: Set<String> = [
        "play", "pause", "scrub", "speed",
        "lookup.hit", "lookup.miss", "lookup.present", "lookup.resume", "card.close",
        "reader.open",
    ]

    func beginInteraction(_ name: String) {
        guard Self.interactionNames.contains(name) else { return }
        lock.withLock {
            #if canImport(os)
            if let dangling = interactionActive[name] {
                endNamedInteraction(name, dangling)
            }
            interactionActive[name] = beginNamedInteraction(name)
            #else
            _ = interactionActiveNames.insert(name)
            #endif
        }
    }

    func endInteraction(_ name: String) {
        lock.withLock {
            #if canImport(os)
            if let state = interactionActive.removeValue(forKey: name) {
                endNamedInteraction(name, state)
            }
            #else
            _ = interactionActiveNames.remove(name)
            #endif
        }
    }

    #if canImport(os)
    private func beginNamedInteraction(_ name: String) -> OSSignpostIntervalState {
        let id = interactionPoster.makeSignpostID()
        switch name {
        case "play": return interactionPoster.beginInterval("play", id: id)
        case "pause": return interactionPoster.beginInterval("pause", id: id)
        case "scrub": return interactionPoster.beginInterval("scrub", id: id)
        case "speed": return interactionPoster.beginInterval("speed", id: id)
        case "lookup.hit": return interactionPoster.beginInterval("lookup.hit", id: id)
        case "lookup.miss": return interactionPoster.beginInterval("lookup.miss", id: id)
        case "lookup.present": return interactionPoster.beginInterval("lookup.present", id: id)
        case "lookup.resume": return interactionPoster.beginInterval("lookup.resume", id: id)
        case "card.close": return interactionPoster.beginInterval("card.close", id: id)
        case "reader.open": return interactionPoster.beginInterval("reader.open", id: id)
        default: return interactionPoster.beginInterval("play", id: id)
        }
    }

    private func endNamedInteraction(_ name: String, _ state: OSSignpostIntervalState) {
        switch name {
        case "play": interactionPoster.endInterval("play", state)
        case "pause": interactionPoster.endInterval("pause", state)
        case "scrub": interactionPoster.endInterval("scrub", state)
        case "speed": interactionPoster.endInterval("speed", state)
        case "lookup.hit": interactionPoster.endInterval("lookup.hit", state)
        case "lookup.miss": interactionPoster.endInterval("lookup.miss", state)
        case "lookup.present": interactionPoster.endInterval("lookup.present", state)
        case "lookup.resume": interactionPoster.endInterval("lookup.resume", state)
        case "card.close": interactionPoster.endInterval("card.close", state)
        case "reader.open": interactionPoster.endInterval("reader.open", state)
        default: break
        }
    }
    #endif

    var hasActiveRun: Bool {
        lock.withLock {
            #if canImport(os)
            run != nil
            #else
            runActive
            #endif
        }
    }

    func beginLaunch() {
        lock.withLock {
            #if canImport(os)
            if launch == nil {
                let id = poster.makeSignpostID()
                launchID = id
                launch = poster.beginInterval("launch", id: id)
            }
            #endif
        }
    }

    func endLaunch() {
        lock.withLock {
            #if canImport(os)
            if let state = launch {
                launch = nil
                launchID = nil
                poster.endInterval("launch", state)
            }
            #endif
        }
    }

    func beginRun() {
        lock.withLock {
            #if canImport(os)
            if let state = run {
                run = nil
                runID = nil
                poster.endInterval("ttfw", state)
            }
            let id = poster.makeSignpostID()
            runID = id
            run = poster.beginInterval("ttfw", id: id)
            #else
            runActive = true
            #endif
        }
    }

    func endRun() {
        lock.withLock {
            #if canImport(os)
            if let state = run {
                run = nil
                runID = nil
                poster.endInterval("ttfw", state)
            }
            #else
            runActive = false
            #endif
        }
    }

    func event(_ name: String) {
        lock.withLock {
            #if canImport(os)
            switch name {
            case TelemetryName.entryReady:
                if let id = launchID { poster.emitEvent("launch.entry_ready", id: id) }
            case TelemetryName.firstFrame:
                if let id = launchID { poster.emitEvent("launch.first_frame", id: id) }
            case TelemetryName.entryTap:
                if let id = runID { poster.emitEvent("entry.tap", id: id) }
            case TelemetryName.fetchStart:
                if let id = runID { poster.emitEvent("fetch.start", id: id) }
            case TelemetryName.fetchHeaders:
                if let id = runID { poster.emitEvent("fetch.headers", id: id) }
            case TelemetryName.fetchBodyDone:
                if let id = runID { poster.emitEvent("fetch.body_done", id: id) }
            case TelemetryName.extractParsed:
                if let id = runID { poster.emitEvent("extract.parsed", id: id) }
            case TelemetryName.planReady:
                if let id = runID { poster.emitEvent("plan.ready", id: id) }
            case TelemetryName.speakEnqueued:
                if let id = runID { poster.emitEvent("speech.enqueued", id: id) }
            case TelemetryName.firstWord:
                if let id = runID { poster.emitEvent("speech.first_word", id: id) }
            default:
                break
            }
            #endif
        }
    }
}

public final class TelemetryHub: @unchecked Sendable {
    public static let shared = TelemetryHub()

    public let telemetryLog: TelemetryLog
    private let emitter = SignpostEmitter()
    private var observers: [NSObjectProtocol] = []
    private let observerLock = NSLock()
    private var readerOpenAttempt: String?
    private let readerOpenLock = NSLock()

    public init(
        directory: URL? = nil,
        sessionID: String = String(UUID().uuidString.prefix(8)),
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        wall: @escaping @Sendable () -> Date = Date.init,
        originUptime: TimeInterval? = nil
    ) {
        telemetryLog = TelemetryLog(
            directory: directory, sessionID: sessionID, clock: clock, wall: wall,
            originUptime: originUptime
        )
        let center = NotificationCenter.default
        for raw in [
            "UIApplicationDidEnterBackgroundNotification",
            "UIApplicationWillEnterForegroundNotification",
            "NSApplicationDidResignActiveNotification",
            "NSApplicationWillBecomeActiveNotification",
        ] {
            let token = center.addObserver(forName: Notification.Name(raw), object: nil, queue: nil) { [weak self] _ in
                self?.telemetryLog.flushNow()
            }
            observerLock.withLock { observers.append(token) }
        }
    }

    deinit {
        let tokens = observerLock.withLock { observers }
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }

    public func configure(directory: URL? = TelemetryLog.defaultDirectory()) {
        telemetryLog.setDirectory(directory)
    }

    public var hasActiveRun: Bool { emitter.hasActiveRun }

    public func beginInteraction(_ name: String) {
        emitter.beginInteraction(name)
    }

    public func endInteraction(_ name: String) {
        emitter.endInteraction(name)
    }

    public func beginReaderOpen(attempt: String, source: String) {
        let previous = readerOpenLock.withLock { () -> String? in
            let old = readerOpenAttempt
            readerOpenAttempt = attempt
            return old
        }
        if let previous, previous != attempt {
            emitter.endInteraction("reader.open")
            telemetryLog.record(TelemetryName.readerOpenAbort, fields: [
                "attempt": previous,
                "reason": "superseded",
            ])
        }
        emitter.beginInteraction("reader.open")
        telemetryLog.record(TelemetryName.readerOpenBegin, fields: [
            "attempt": attempt,
            "source": source,
        ])
    }

    public func abortReaderOpen(attempt: String, reason: String) {
        let matched = readerOpenLock.withLock { () -> Bool in
            guard readerOpenAttempt == attempt else { return false }
            readerOpenAttempt = nil
            return true
        }
        guard matched else { return }
        emitter.endInteraction("reader.open")
        telemetryLog.record(TelemetryName.readerOpenAbort, fields: [
            "attempt": attempt,
            "reason": reason,
        ])
    }

    public func abortActiveReaderOpen(reason: String) {
        let attempt = readerOpenLock.withLock { () -> String? in
            let active = readerOpenAttempt
            readerOpenAttempt = nil
            return active
        }
        guard let attempt else { return }
        emitter.endInteraction("reader.open")
        telemetryLog.record(TelemetryName.readerOpenAbort, fields: [
            "attempt": attempt,
            "reason": reason,
        ])
    }

    public func record(_ name: String, fields: [String: String] = [:]) {
        switch name {
        case TelemetryName.processStart:
            emitter.beginLaunch()
        case TelemetryName.entryTap:
            if emitter.hasActiveRun {
                telemetryLog.record(TelemetryName.runEnd, fields: ["outcome": "superseded"])
                emitter.endRun()
            }
            emitter.beginRun()
        case TelemetryName.firstFrame:
            emitter.event(name)
            emitter.endLaunch()
        case TelemetryName.firstWord:
            emitter.event(name)
            emitter.endRun()
        case TelemetryName.readerFirstFrame:
            emitter.endInteraction("reader.open")
            let attempt = readerOpenLock.withLock { () -> String? in
                let active = readerOpenAttempt
                readerOpenAttempt = nil
                return active
            }
            if let attempt {
                var tagged = fields
                tagged["attempt"] = attempt
                telemetryLog.record(name, fields: tagged)
                return
            }
        case TelemetryName.cardShown:
            emitter.endInteraction("lookup.present")
        default:
            emitter.event(name)
        }
        telemetryLog.record(name, fields: fields)
    }

    public func endRunIfActive(outcome: String) {
        guard emitter.hasActiveRun else { return }
        telemetryLog.record(TelemetryName.runEnd, fields: ["outcome": outcome])
        emitter.endRun()
    }

    public func markEntryReady() {
        record(TelemetryName.entryReady)
        DispatchQueue.main.async { [weak self] in
            self?.record(TelemetryName.firstFrame)
        }
    }

    public func markReaderEntered(source: String) {
        DispatchQueue.main.async { [weak self] in
            self?.record(TelemetryName.readerEntered, fields: ["source": source])
        }
    }

    public func flush() {
        telemetryLog.flushNow()
    }
}
