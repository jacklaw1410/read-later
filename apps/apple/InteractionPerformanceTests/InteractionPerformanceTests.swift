import Foundation
import ReadLaterCore
import ReadLaterUI
import XCTest

/// The single interaction measurement harness.
///
/// XCUITest drives every interaction through the real reader controls;
/// XCTest signpost metrics measure the intervals the app emits around
/// product work (`play`, `pause`, `scrub`, `speed`, `lookup.hit`,
/// `lookup.miss`, `lookup.present`, `lookup.resume`, `card.close` on
/// `app.readlater` / `interaction`). The test is a driver and collector,
/// not a judge: each act waits for its observed state change before
/// returning, and the signpost interval — not the wait — is the sample.
///
/// XCTest records one metric set per test method, so each kind is its
/// own test method — but the app launch is shared: `setUp` launches
/// once for the whole class and every method reuses that process
/// (relaunching only if a latency leg terminated it). One
/// `measure(metrics:)` block per kind, manual start/stop, and warm-ups
/// plus precondition resets before `startMeasuring()` — setup intervals
/// never enter the measured kind's sample set. The guarded destination
/// is macOS; the same class runs on a device destination as a separate,
/// manual run (see the latency extension in
/// `LatencyDeviceTests.swift`).
final class InteractionPerformanceTests: XCTestCase {
    private static let subsystem = "app.readlater"
    private static let category = "interaction"
    private let pace = 2000

    /// The presentation fixture's linked block: one word per line, so the
    /// tap point for a hit (`susurrus`, line one) and a miss (`zxqv`,
    /// line two) is deterministic. SetUp calibration proves which
    /// candidate point lands each word (ground truth: `lookup.start`
    /// telemetry), and the measured iterations reuse that one point.
    private let hitWord = "susurrus"
    private let missWord = "zxqv"
    private let hitPointY: CGFloat = 0.25
    private let missPointY: CGFloat = 0.75
    private let candidateXs: [CGFloat] = [0.1, 0.05, 0.02, 0.08]

    /// The harness methods that need the setUp launch. The latency
    /// extension methods launch their own app (or skip before touching
    /// it), so setUp stays out of their way.
    private static let harnessMethods: Set<String> = [
        "testPlayPerformance", "testPausePerformance", "testScrubPerformance",
        "testSpeedPerformance", "testLookupHitPerformance",
        "testLookupMissPerformance", "testLookupPresentPerformance",
        "testLookupResumePerformance", "testCardClosePerformance",
    ]
    private static let lookupMethods: Set<String> = [
        "testLookupHitPerformance", "testLookupMissPerformance",
        "testLookupPresentPerformance", "testLookupResumePerformance",
        "testCardClosePerformance",
    ]

    private var app: XCUIApplication!
    private var directory: URL!
    private var store: URL!
    private var warmups = 2
    private var measured = 10
    private var hitPoint = CGVector(dx: 0.1, dy: 0.25)
    private var missPoint = CGVector(dx: 0.1, dy: 0.75)
    private var speedUpNext = true
    private var scrubForwardNext = true
    /// Which scrub iteration is running, for failure messages only.
    private var scrubIteration = 0

    /// The one shared launch for the whole class. The latency legs
    /// terminate the app by bundle id in their own runs, so reuse is
    /// state-checked on every setUp and relaunched when dead.
    private static var sharedApp: XCUIApplication?
    private static var sharedDirectory: URL?
    private static var sharedStore: URL?
    private static var sharedHitPoint = CGVector(dx: 0.1, dy: 0.25)
    private static var sharedMissPoint = CGVector(dx: 0.1, dy: 0.75)
    private static var calibrated = false

    override func setUpWithError() throws {
        guard Self.harnessMethods.contains(where: { name.contains($0) }) else { return }
        warmups = max(0, Self.integerEnvironment("READ_LATER_BENCH_WARMUPS", fallback: 2))
        measured = max(1, Self.integerEnvironment("READ_LATER_BENCH_ITERATIONS", fallback: 10))

        if let sharedApp = Self.sharedApp, sharedApp.state == .runningForeground {
            app = sharedApp
            directory = Self.sharedDirectory
            store = Self.sharedStore
            hitPoint = Self.sharedHitPoint
            missPoint = Self.sharedMissPoint
            // A previous method may have left a card open or playback
            // running (it asserts its own end state, but a failure can
            // strand either), and the shared voice has been advancing
            // through the article the whole suite. Reset to the paused,
            // card-closed, article-start state every method assumes:
            // scrubbing to the top while paused latches word zero
            // without playing.
            closeCardIfOpen(app)
            ensurePaused(app)
            resetPositionToStart(app)
        } else {
            Self.sharedApp = nil
            Self.calibrated = false
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("readlater-interactions-\(UUID().uuidString)", isDirectory: true)
            store = directory.appendingPathComponent("store", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            // A run left over from an earlier suite makes launch() fail
            // with "Failed to terminate"; clear it first, as the device
            // latency legs do.
            XCUIApplication(bundleIdentifier: "app.readlater.reader").terminate()
            app = AppLauncher.launch(extraArguments: [
                "--debug.article=reader-presentation-fixture",
                "--debug.voice=scripted",
                "--debug.voice-pace=\(pace)",
                "--debug.telemetryDir=\(directory.path)",
                "--debug.storeDir=\(store.path)",
            ])
            Self.sharedApp = app
            Self.sharedDirectory = directory
            Self.sharedStore = store
            openFixture(app)
        }

        // Calibration runs before any manualStart: excluded from every
        // sample set by construction. Once per shared launch.
        if Self.lookupMethods.contains(where: { name.contains($0) }), !Self.calibrated {
            calibrateLookupPoints(app)
            Self.sharedHitPoint = hitPoint
            Self.sharedMissPoint = missPoint
            Self.calibrated = true
        }
    }

    override func tearDownWithError() throws {
        // Frame counters (#174) publish cumulative snapshots after every
        // harness method, before class tearDown deletes the shared
        // telemetry directory. Order-independent: the workflow recovers
        // the latest `frame-counters_` / `interaction-telemetry_`
        // attachments by manifest timestamp. Diagnostic only, warn-only.
        if Self.harnessMethods.contains(where: { name.contains($0) }), directory != nil {
            publishFrameCounters()
        }
        // The shared launch outlives instance tearDown by design; class
        // tearDown terminates it once for the suite.
        app = nil
        directory = nil
        store = nil
    }

    override class func tearDown() {
        Self.sharedApp?.terminate()
        if let directory = Self.sharedDirectory {
            try? FileManager.default.removeItem(at: directory)
        }
        Self.sharedApp = nil
        Self.sharedDirectory = nil
        Self.sharedStore = nil
        Self.calibrated = false
        super.tearDown()
    }

    // MARK: - Measured kinds

    func testPlayPerformance() {
        for _ in 0 ..< warmups {
            ensurePaused(app)
            playAct(app)
            ensurePaused(app)
        }
        measureKind("play") { ensurePaused(app) } act: { playAct(app) }
        assertStoreUsed()
    }

    func testPausePerformance() {
        for _ in 0 ..< warmups {
            ensurePlaying(app)
            pauseAct(app)
        }
        measureKind("pause") { ensurePlaying(app) } act: { pauseAct(app) }
        assertStoreUsed()
    }

    func testScrubPerformance() {
        for _ in 0 ..< warmups {
            ensurePlaying(app)
            scrubAct(app)
        }
        // TEMPORARY CALIBRATION (#184 stage B, remove before final head).
        measureKind("scrub", precondition: { ensurePlaying(app) }, act: { scrubAct(app) }, includeHitchMetric: true)
        assertStoreUsed()
    }

    // TEMPORARY CALIBRATION (#184 stage B, remove before final head):
    // prove XCTHitchMetric registers a known main-thread freeze under
    // continuous animation, and stays quiet without one. Metric values
    // are read from the xcresult/artifacts, not asserted, so a zero
    // reading still yields decisive data; the trigger-consumption
    // assertion (debug.hitchDone telemetry) is the hard gate.
    #if os(macOS)
    @available(macOS 26.0, *)
    func testXCTHitchMetricCalibrationNoHitch() {
        calibrationRun(triggerFreeze: false)
    }

    @available(macOS 26.0, *)
    func testXCTHitchMetricCalibrationHitch() {
        calibrationRun(triggerFreeze: true)
    }

    @available(macOS 26.0, *)
    private func calibrationRun(triggerFreeze: Bool) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("readlater-hitch-cal-\(UUID().uuidString)", isDirectory: true)
        let store = dir.appendingPathComponent("store", isDirectory: true)
        let triggerPath = dir.appendingPathComponent("hitch-trigger").path
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            XCTFail("calibration setup failed: \(error)")
            return
        }
        XCUIApplication(bundleIdentifier: "app.readlater.reader").terminate()
        Thread.sleep(forTimeInterval: 0.5)
        // NoHitch must not arm the trigger at all: with a trigger path
        // set, the app disables its repeating frame timer (the watcher
        // owns windows), leaving NoHitch with nothing to prove frames.
        var calibArguments = [
            "--debug.article=reader-presentation-fixture",
            "--debug.voice=scripted",
            "--debug.voice-pace=2000",
            // Own temp dir: sharing the harness telemetry dir with the
            // just-terminated shared app hung the launch on an earlier wave.
            "--debug.telemetryDir=\(dir.path)",
            "--debug.storeDir=\(store.path)",
            "--debug.calibrationAnimation=1",
            "--debug.hitchMs=250",
        ]
        if triggerFreeze {
            calibArguments.append("--debug.hitchTrigger=\(triggerPath)")
        }
        let calib = AppLauncher.launch(extraArguments: calibArguments)
        defer { calib.terminate() }
        openFixture(calib)
        ensurePlaying(calib)
        // Animation settling outside the measure (WWDC25 pattern).
        Thread.sleep(forTimeInterval: 0.6)
        let options = XCTMeasureOptions()
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        options.iterationCount = 2
        measure(metrics: [XCTHitchMetric(application: calib)], options: options) {
            startMeasuring()
            if triggerFreeze {
                let doneBaseline = calibrationEventCount(directory: dir) { $0.event == TelemetryName.debugHitchDone }
                let gapBaseline = calibrationEventCount(directory: dir, Self.freezeGapEvent)
                let playbackBaseline = calibrationEventCount(directory: dir) {
                    $0.event == TelemetryName.framePlaybackWindow
                }
                FileManager.default.createFile(atPath: triggerPath, contents: Data())
                let consumed = waitForNewCalibrationEvent(
                    directory: dir, baseline: doneBaseline, timeout: 5) { $0.event == TelemetryName.debugHitchDone }
                XCTAssertTrue(
                    consumed,
                    "calibration trigger was not consumed: no new debug.hitchDone in telemetry")
                // Let the 1 s playback window (opened ~0.3 s before the
                // freeze) emit before asserting on it.
                Thread.sleep(forTimeInterval: 1.5)
                let gapSeen = calibrationEventCount(directory: dir, Self.freezeGapEvent) > gapBaseline
                let observedGap = calibrationEvents(directory: dir)
                    .filter { $0.event == TelemetryName.framePlaybackWindow }
                    .dropFirst(playbackBaseline)
                    .compactMap { Double($0.fields["longestGapMs"] ?? "") }
                    .max() ?? -1
                print("CALIBRATION freeze-gap observed longestGapMs=\(observedGap)")
                XCTAssertTrue(
                    gapSeen,
                    "freeze gap not observed: max new longestGapMs = \(observedGap), expected >= 150")
            } else {
                let frameBaseline = calibrationEventCount(directory: dir, Self.activeFramesEvent)
                let framesSeen = waitForNewCalibrationEvent(
                    directory: dir, baseline: frameBaseline, timeout: 4, predicate: Self.activeFramesEvent)
                XCTAssertTrue(
                    framesSeen,
                    "frames not demonstrably active: no new frame.playback_window with frames > 0")
            }
            Thread.sleep(forTimeInterval: 1.0)
            stopMeasuring()
        }
    }
    #endif

    // TEMPORARY CALIBRATION (#184 stage B, remove before final head):
    // frame-proof predicates over the shared telemetry file. Baselines
    // are counted before each iteration's trigger, so a historical
    // event can never satisfy a later iteration.
    private static func activeFramesEvent(_ event: TelemetryEvent) -> Bool {
        event.event == TelemetryName.framePlaybackWindow
            && Int(event.fields["frames"] ?? "") != nil
            && (Int(event.fields["frames"] ?? "") ?? 0) > 0
    }

    private static func freezeGapEvent(_ event: TelemetryEvent) -> Bool {
        event.event == TelemetryName.framePlaybackWindow
            && (Double(event.fields["longestGapMs"] ?? "") ?? 0) >= 150
    }

    private func calibrationEvents(directory: URL) -> [TelemetryEvent] {
        let url = directory.appendingPathComponent(TelemetryLog.defaultFileName)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)
        else { return [] }
        let decoder = JSONDecoder()
        return text.split(separator: "\n").compactMap {
            try? decoder.decode(TelemetryEvent.self, from: Data($0.utf8))
        }
    }

    private func calibrationEventCount(
        directory: URL, _ predicate: (TelemetryEvent) -> Bool
    ) -> Int {
        calibrationEvents(directory: directory).filter(predicate).count
    }

    private func waitForNewCalibrationEvent(
        directory: URL, baseline: Int, timeout: TimeInterval, predicate: (TelemetryEvent) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if calibrationEventCount(directory: directory, predicate) > baseline { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return calibrationEventCount(directory: directory, predicate) > baseline
    }

    func testSpeedPerformance() {
        for _ in 0 ..< warmups {
            ensurePlaying(app)
            speedAct(app)
        }
        measureKind("speed") { ensurePlaying(app) } act: { speedAct(app) }
        assertStoreUsed()
    }

    func testLookupPresentPerformance() {
        // No live voice needed: the tap opens the card from the paused
        // state, so playback never advances during this method.
        for _ in 0 ..< warmups {
            driveLookup(app, point: hitPoint, word: hitWord, expected: .hit)
        }
        measureKind("lookup.present") {
            closeCardIfOpen(app)
            scrollLinkedBlockIntoView(app)
        } act: { presentAct(app) }
        assertLookupTelemetry(word: hitWord, event: TelemetryName.lookupHit)
    }

    func testLookupHitPerformance() {
        for _ in 0 ..< warmups {
            driveLookup(app, point: hitPoint, word: hitWord, expected: .hit)
        }
        measureKind("lookup.hit") {
            closeCardIfOpen(app)
            scrollLinkedBlockIntoView(app)
        } act: { lookupHitAct(app) }
        assertLookupTelemetry(word: hitWord, event: TelemetryName.lookupHit)
    }

    func testLookupMissPerformance() {
        for _ in 0 ..< warmups {
            driveLookup(app, point: missPoint, word: missWord, expected: .miss)
        }
        measureKind("lookup.miss") {
            closeCardIfOpen(app)
            scrollLinkedBlockIntoView(app)
        } act: { lookupMissAct(app) }
        assertLookupTelemetry(word: missWord, event: TelemetryName.lookupMiss)
    }

    func testLookupResumePerformance() {
        // The one lookup kind that needs a live voice at open, so the
        // close has a resumed speech state to observe.
        for _ in 0 ..< warmups {
            openCardWhilePlaying(app, point: hitPoint)
            resumeAct(app)
        }
        measureKind("lookup.resume") {
            openCardWhilePlaying(app, point: hitPoint)
        } act: { resumeAct(app) }
        assertLookupTelemetry(word: hitWord, event: TelemetryName.lookupHit)
    }

    func testCardClosePerformance() {
        for _ in 0 ..< warmups {
            openCard(app, point: hitPoint)
            cardCloseAct(app)
        }
        measureKind("card.close") {
            openCard(app, point: hitPoint)
        } act: { cardCloseAct(app) }
        assertLookupTelemetry(word: hitWord, event: TelemetryName.lookupHit)
    }

    // MARK: - Measure blocks

    /// One block per kind. The precondition reset runs before
    /// `startMeasuring()`; the act drives the real control and waits for
    /// the observed state change before `stopMeasuring()`.
    private func measureKind(
        _ name: String,
        precondition: () -> Void,
        act: () -> Void,
        includeHitchMetric: Bool = false
    ) {
        let options = XCTMeasureOptions()
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        options.iterationCount = measured
        var metrics: [XCTMetric] = [Self.metric(name)]
        // TEMPORARY CALIBRATION (#184 stage B, remove before final head):
        // sample XCTHitchMetric alongside the signpost on the scrub act.
        #if os(macOS)
        if includeHitchMetric, #available(macOS 26.0, *), let running = app {
            metrics.append(XCTHitchMetric(application: running))
        }
        #endif
        measure(metrics: metrics, options: options) {
            precondition()
            startMeasuring()
            act()
            stopMeasuring()
        }
    }

    private static func metric(_ name: String) -> XCTMetric {
        XCTOSSignpostMetric(subsystem: subsystem, category: category, name: name)
    }

    // MARK: - Acts (measured section: drive, then wait for observed state)

    private func playAct(_ app: XCUIApplication) {
        tapPlayToggle(app, expect: "Pause", message: "play did not reach the speaking state")
    }

    private func pauseAct(_ app: XCUIApplication) {
        tapPlayToggle(app, expect: "Play", message: "pause did not reach the paused state")
    }

    /// One tap, plus one re-tap only when the label provably never
    /// flipped (a lost synthesized click emits no handler interval, so
    /// the measured sample still comes from exactly one handler entry).
    private func tapPlayToggle(_ app: XCUIApplication, expect: String, message: String) {
        let play = playButton(app)
        JourneySteps.tap(app, play)
        if pollReaderLabel(expect, on: play, timeout: 2) { return }
        JourneySteps.tap(app, play)
        waitForReaderLabel(expect, on: app, message)
    }

    private func speedAct(_ app: XCUIApplication) {
        let speed = app.buttons[AccessibilityID.readerSpeed]
        let before = JourneySteps.displayed(speed)
        let stepper = app.buttons[speedUpNext ? AccessibilityID.railSpeedPlus : AccessibilityID.railSpeedMinus]
        XCTAssertTrue(
            stepper.waitForExistence(timeout: Waits.state),
            "the speed stepper is missing"
        )
        JourneySteps.tap(app, stepper)
        speedUpNext.toggle()
        // Observed state: the speed control reads a different value.
        // Poll the displayed text rather than constructing the stepped
        // label, whose wording differs by platform.
        let deadline = Date().addingTimeInterval(Waits.state)
        while Date() < deadline && JourneySteps.displayed(speed) == before {
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertNotEqual(
            JourneySteps.displayed(speed), before,
            "the speed did not change"
        )
    }

    /// #184 stepwise scrub: repeated vertical drags on `readerProgress`
    /// sweep across block boundaries, so wash updates fire like a real
    /// user drag (the M4 latency driver's shape) instead of one tap-to-seek
    /// commit. Each drag releases into one commit; frame windows and the
    /// `scrub` signpost sample the commits the act lands.
    ///
    /// Delivery is judged on the accessibility value, not telemetry: a
    /// preview never updates `progress`, a commit does, so the rail's
    /// value (`"HH:MM left · word/total"`) must reach the word the drag
    /// endpoint fraction implies (`ReaderSession.wordIndex(for:)`).
    /// A drag that misses its expected word fails here with the
    /// iteration, endpoint, and observed value — playback continuing
    /// past the endpoint must not pass as delivery.
    private func scrubAct(_ app: XCUIApplication) {
        let progress = app.descendants(matching: .any)[AccessibilityID.readerProgress]
        XCTAssertTrue(
            progress.waitForExistence(timeout: Waits.screen),
            "the reading progress element is missing"
        )
        let sweep: [CGFloat] = scrubForwardNext ? [0.08, 0.24, 0.40, 0.56, 0.72] : [0.72, 0.56, 0.40, 0.24, 0.08]
        scrubForwardNext.toggle()
        let iteration = scrubIteration
        scrubIteration += 1
        JourneySteps.front(app)
        for index in 0 ..< (sweep.count - 1) {
            let fraction = sweep[index + 1]
            let before = scrubWordState(app, progress)
            guard let total = before.total, total > 0 else {
                XCTFail(
                    "scrub iteration \(iteration) drag \(index): cannot read total words; "
                        + "observed progress value '\(before.observed)'")
                return
            }
            let expected = min(max(Int((Double(fraction) * Double(total)).rounded()), 0), total - 1)
            let start = progress.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: sweep[index]))
            let end = progress.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: fraction))
            #if os(macOS)
            start.click(forDuration: 0.1, thenDragTo: end)
            #else
            start.press(forDuration: 0.1, thenDragTo: end)
            #endif
            let landed = waitForScrubWord(app, progress, expected: expected, total: total, timeout: 5)
            guard landed else {
                let after = scrubWordState(app, progress)
                XCTFail(
                    "scrub iteration \(iteration) drag \(index) to fraction \(fraction) "
                        + "did not commit: expected word \(expected)/\(total), "
                        + "observed progress value '\(after.observed)'")
                return
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
    }

    /// Reads the wash word from whichever accessibility surface XCUI
    /// answers on this platform: the rail's value, the clock's value
    /// (same `timeLabel` text), or the rail's label. macOS XCUI is
    /// known to lag SwiftUI accessibility values (ReadingTests skips
    /// the progress-value journey there), so all three are tried.
    private func scrubWordState(
        _ app: XCUIApplication, _ progress: XCUIElement
    ) -> (word: Int?, total: Int?, observed: String) {
        let clock = app.descendants(matching: .any)[AccessibilityID.clock]
        let candidates = [
            JourneySteps.displayedValue(progress),
            JourneySteps.displayedValue(clock),
            progress.label,
        ]
        for candidate in candidates where !candidate.isEmpty {
            if let parsed = Self.progressWordTotal(candidate) {
                return (parsed.word, parsed.total, candidate)
            }
        }
        let observed = candidates.map { $0.isEmpty ? "<empty>" : $0 }.joined(separator: " | ")
        return (nil, nil, observed)
    }

    /// Polls until either surface reports exactly `expected/total`.
    /// Playback advancing the word is not acceptance: only equality
    /// with the endpoint-implied word lands the drag.
    private func waitForScrubWord(
        _ app: XCUIApplication, _ progress: XCUIElement,
        expected: Int, total: Int, timeout: TimeInterval
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let state = scrubWordState(app, progress)
            if state.word == expected, state.total == total { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }

    /// Parses `"HH:MM left · word/total"` (Finished uses the same tail).
    private static func progressWordTotal(_ value: String) -> (word: Int, total: Int)? {
        guard let tail = value.split(separator: "·").last else { return nil }
        let parts = tail.split(separator: "/")
        guard parts.count == 2,
              let word = Int(parts[0].trimmingCharacters(in: .whitespaces)),
              let total = Int(parts[1].trimmingCharacters(in: .whitespaces))
        else { return nil }
        return (word, total)
    }

    private func presentAct(_ app: XCUIApplication) {
        _ = tapWordUntilLookup(app, at: hitPoint)
        XCTAssertTrue(
            hitCard(app).waitForExistence(timeout: Waits.state),
            "the hit card did not appear"
        )
    }

    private func lookupHitAct(_ app: XCUIApplication) {
        let baseline = tapWordUntilLookup(app, at: hitPoint)
        XCTAssertTrue(
            waitForLookupOutcome(app, word: hitWord, expected: .hit, baseline: baseline),
            "the hit word did not resolve as a hit"
        )
    }

    private func lookupMissAct(_ app: XCUIApplication) {
        let baseline = tapWordUntilLookup(app, at: missPoint)
        XCTAssertTrue(
            waitForLookupOutcome(app, word: missWord, expected: .miss, baseline: baseline),
            "the miss word did not resolve as a miss"
        )
    }

    private func resumeAct(_ app: XCUIApplication) {
        dismissCard(app)
        // A scrim tap can miss under load; re-tapping before the close
        // lands is safe here because the lookup.resume interval begins
        // only when closeCard is actually entered, so exactly one
        // interval per iteration still holds.
        if pollReaderLabel("Pause", on: playButton(app), timeout: 2) { return }
        dismissCard(app)
        waitForReaderLabel("Pause", on: app, "the voice did not resume after the card closed")
    }

    private func cardCloseAct(_ app: XCUIApplication) {
        dismissCard(app)
        XCTAssertTrue(
            eitherCard(app).waitForNonExistence(timeout: Waits.state),
            "the card did not close"
        )
    }

    /// Unmeasured lookup drive used by warm-ups: tap, confirm by
    /// telemetry ground truth, close, and let playback resume.
    private func driveLookup(
        _ app: XCUIApplication, point: CGVector, word: String, expected: LookupKind
    ) {
        scrollLinkedBlockIntoView(app)
        let baseline = tapWordUntilLookup(app, at: point)
        XCTAssertTrue(
            waitForLookupOutcome(app, word: word, expected: expected, baseline: baseline),
            "the lookup did not resolve as expected"
        )
        dismissCard(app)
        XCTAssertTrue(
            eitherCard(app).waitForNonExistence(timeout: Waits.state),
            "the lookup card did not close"
        )
    }

    // MARK: - Preconditions (outside every measured window)

    private func ensurePlaying(_ app: XCUIApplication) {
        let play = playButton(app)
        if play.label == "Pause" { return }
        XCTAssertEqual(play.label, "Play", "the reader is not in a playable state")
        tapUntilLabel("Pause", on: play, app: app, "playback did not start during setup")
    }

    private func ensurePaused(_ app: XCUIApplication) {
        let play = playButton(app)
        if play.label == "Play" { return }
        XCTAssertEqual(play.label, "Pause", "the reader is not playing")
        tapUntilLabel("Play", on: play, app: app, "playback did not pause during setup")
    }

    /// Setup-only tap with one retry: a first click on an activating
    /// macOS window can be swallowed, and a precondition is allowed to
    /// tap twice (its intervals sit outside every measured window).
    private func tapUntilLabel(
        _ expected: String, on play: XCUIElement, app: XCUIApplication, _ message: String
    ) {
        for _ in 0 ..< 2 {
            JourneySteps.tap(app, play)
            if pollReaderLabel(expected, on: play, timeout: 3) { return }
        }
        XCTAssertTrue(pollReaderLabel(expected, on: play, timeout: Waits.state), message)
    }

    private func pollReaderLabel(
        _ expected: String, on element: XCUIElement, timeout: TimeInterval
    ) -> Bool {
        let predicate = NSPredicate(format: "label == %@", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    /// A measured lookup act leaves its card open at stopMeasuring; the
    /// next iteration's precondition closes it (outside the window) so
    /// the play tap is not swallowed by the open card.
    private func closeCardIfOpen(_ app: XCUIApplication) {
        guard eitherCard(app).exists else { return }
        dismissCard(app)
        XCTAssertTrue(
            eitherCard(app).waitForNonExistence(timeout: Waits.state),
            "the previous lookup card did not close during setup"
        )
    }

    /// Opens the card with a live voice, minimizing playing time before
    /// the tap: scroll while paused, start playback, tap at once. The
    /// scripted voice advances a word per pace tick, and burning the
    /// article before the tap would leave nothing to resume.
    private func openCardWhilePlaying(_ app: XCUIApplication, point: CGVector) {
        ensurePaused(app)
        scrollLinkedBlockIntoView(app)
        ensurePlaying(app)
        _ = tapWordUntilLookup(app, at: point)
        XCTAssertTrue(
            eitherCard(app).waitForExistence(timeout: Waits.state),
            "the precondition card did not open"
        )
    }

    /// Paused scrub to the article top, so the shared session's word
    /// cursor restarts for each method instead of running dry. Setup
    /// only: the scrub interval it emits sits outside every window.
    private func resetPositionToStart(_ app: XCUIApplication) {
        let progress = app.descendants(matching: .any)[AccessibilityID.readerProgress]
        guard progress.waitForExistence(timeout: Waits.screen) else { return }
        let commitsBefore = telemetryEvents().filter { $0.event == TelemetryName.scrubCommit }.count
        JourneySteps.front(app)
        let coordinate = progress.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
        #if os(macOS)
        coordinate.click()
        #else
        coordinate.tap()
        #endif
        _ = pollTelemetry(timeout: 3) {
            $0.filter { $0.event == TelemetryName.scrubCommit }.count > commitsBefore
        }
    }

    private func openCard(_ app: XCUIApplication, point: CGVector) {
        scrollLinkedBlockIntoView(app)
        _ = tapWordUntilLookup(app, at: point)
        XCTAssertTrue(
            eitherCard(app).waitForExistence(timeout: Waits.state),
            "the precondition card did not open"
        )
    }

    // MARK: - Lookup tapping and telemetry ground truth

    private enum LookupKind {
        case hit
        case miss
    }

    /// Proves, from `lookup.start` telemetry, which candidate point lands
    /// the hit word and which lands the miss word. Bounded attempts over
    /// the deterministic line points; no grid search.
    private func calibrateLookupPoints(_ app: XCUIApplication) {
        hitPoint = calibrate(app, word: hitWord, y: hitPointY, expected: .hit)
        scrollLinkedBlockIntoView(app)
        missPoint = calibrate(app, word: missWord, y: missPointY, expected: .miss)
        scrollLinkedBlockIntoView(app)
    }

    private func calibrate(
        _ app: XCUIApplication, word: String, y: CGFloat, expected: LookupKind
    ) -> CGVector {
        for dx in candidateXs {
            let point = CGVector(dx: dx, dy: y)
            scrollLinkedBlockIntoView(app)
            let baseline = tapWordUntilLookup(app, at: point)
            if waitForLookupOutcome(app, word: word, expected: expected, timeout: 5, baseline: baseline) {
                if eitherCard(app).exists {
                    dismissCard(app)
                    _ = eitherCard(app).waitForNonExistence(timeout: Waits.state)
                }
                return point
            }
            if eitherCard(app).exists {
                dismissCard(app)
                _ = eitherCard(app).waitForNonExistence(timeout: Waits.state)
            }
            scrollLinkedBlockIntoView(app)
        }
        let kindName = expected == .hit ? "hit" : "miss"
        XCTFail("no candidate point landed the \(kindName) word \(word)")
        return CGVector(dx: candidateXs[0], dy: y)
    }

    /// Taps the word and returns the telemetry baseline captured before
    /// the tap that landed. A synthesized click can vanish under load
    /// (the window was still activating); a tap that never reached the
    /// reader emits no lookup.start, no card and no interval, so one
    /// re-tap — gated on neither having landed — cannot double a
    /// sample. Known residual flake: a tap that reaches the reader but
    /// lands off-word also emits nothing and is re-tapped once at the
    /// same point, which cannot fix a wrong point; calibration's
    /// candidate points and the measured acts' telemetry asserts are
    /// what catch that case.
    @discardableResult
    private func tapWordUntilLookup(_ app: XCUIApplication, at point: CGVector) -> Int {
        var baseline = telemetryEvents().count
        tapWord(app, at: point)
        let landed = pollTelemetry(timeout: 2.5) { events in
            events.dropFirst(min(baseline, events.count))
                .contains { $0.event == TelemetryName.lookupStart }
        }
        if landed || eitherCard(app).exists { return baseline }
        baseline = telemetryEvents().count
        tapWord(app, at: point)
        return baseline
    }

    private func tapWord(_ app: XCUIApplication, at point: CGVector) {
        let block = linkedBlock(app)
        XCTAssertTrue(
            block.waitForExistence(timeout: Waits.screen),
            "the linked-word block never surfaced"
        )
        JourneySteps.front(app)
        let coordinate = block.coordinate(withNormalizedOffset: point)
        #if os(macOS)
        coordinate.click()
        #else
        coordinate.tap()
        #endif
    }

    /// Waits until telemetry pairs a `lookup.start` for `word` with the
    /// expected resolution event. This is the ground truth for hit and
    /// miss; the card element is never the judge.
    @discardableResult
    private func waitForLookupOutcome(
        _ app: XCUIApplication, word: String, expected: LookupKind,
        timeout: TimeInterval = Waits.state, baseline: Int
    ) -> Bool {
        let eventName = expected == .hit ? TelemetryName.lookupHit : TelemetryName.lookupMiss
        // Only events after the pre-tap baseline count: a stale start
        // from an earlier tap must never satisfy this tap's wait.
        let landed = pollTelemetry(timeout: timeout) { events in
            let fresh = events.dropFirst(min(baseline, events.count))
            // Offset within the slice, not its absolute index: dropFirst
            // counts elements from the slice start.
            guard let start = fresh.enumerated().first(where: { _, event in
                event.event == TelemetryName.lookupStart && event.fields["word"] == word
            })?.offset else { return false }
            return fresh.dropFirst(start + 1).contains { $0.event == eventName }
        }
        // Calibration probes wrong points on purpose: a miss here is a
        // failed probe, not a test failure. Measured acts pass the full
        // timeout and fail below when the outcome never lands.
        guard landed else { return false }
        if expected == .hit {
            XCTAssertTrue(hitCard(app).waitForExistence(timeout: Waits.state), "the hit card did not appear")
        } else {
            XCTAssertTrue(missCard(app).waitForExistence(timeout: Waits.state), "the miss card did not appear")
        }
        return true
    }

    private func assertLookupTelemetry(word: String, event: String) {
        let events = telemetryEvents()
        XCTAssertGreaterThan(
            events.filter { $0.event == TelemetryName.lookupStart && $0.fields["word"] == word }.count, 0,
            "no lookup.start for \(word) landed"
        )
        XCTAssertGreaterThan(
            events.filter { $0.event == event }.count, 0,
            "no \(event) landed"
        )
    }

    private func assertStoreUsed() {
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: store.appendingPathComponent("store.sqlite").path),
            "the run did not use the requested store directory"
        )
    }

    // MARK: - Reader fixture and elements

    private func openFixture(_ app: XCUIApplication) {
        let library = app.buttons[AccessibilityID.entryLibrary]
        XCTAssertTrue(
            library.waitForExistence(timeout: Waits.screen),
            "the entry screen did not appear"
        )
        JourneySteps.tap(app, library)
        let row = JourneySteps.texts(app, id: "Reader Presentation Fixture")
        XCTAssertTrue(
            row.waitForExistence(timeout: Waits.screen),
            "the fixture row is missing"
        )
        JourneySteps.tap(app, row)
        let title = JourneySteps.texts(app, id: AccessibilityID.readerTitle)
        XCTAssertTrue(
            title.waitForExistence(timeout: Waits.screen),
            "the reader did not open"
        )
        XCTAssertEqual(
            JourneySteps.displayed(title),
            "Reader Presentation Fixture",
            "the reader presentation fixture is not the open article"
        )
    }

    private func playButton(_ app: XCUIApplication) -> XCUIElement {
        let play = app.buttons[AccessibilityID.readerPlayPause]
        XCTAssertTrue(play.waitForExistence(timeout: Waits.screen), "the play button is missing")
        return play
    }

    private func linkedBlock(_ app: XCUIApplication) -> XCUIElement {
        app.textViews.matching(
            NSPredicate(format: "value CONTAINS[c] %@ OR label CONTAINS[c] %@", missWord, missWord)
        ).firstMatch
    }

    /// Pages the outer wash until the linked block is hittable, as the
    /// lookup journey does. Bounded; setup only, never measured.
    private func scrollLinkedBlockIntoView(_ app: XCUIApplication) {
        let block = linkedBlock(app)
        let wash = app.scrollViews[AccessibilityID.readerWash]
        XCTAssertTrue(
            block.waitForExistence(timeout: Waits.screen),
            "the linked-word block never surfaced"
        )
        for _ in 0 ..< 15 {
            if block.exists, block.isHittable { return }
            wash.swipeUp()
        }
        XCTAssertTrue(block.isHittable, "the linked-word block is not hittable")
    }

    private func hitCard(_ app: XCUIApplication) -> XCUIElement {
        // SwiftUI exposes `.accessibilityElement(children: .contain)` as a
        // group on macOS and as an other element on iOS.
        #if os(macOS)
        app.groups[AccessibilityID.lookupCard]
        #else
        app.otherElements[AccessibilityID.lookupCard]
        #endif
    }

    private func missCard(_ app: XCUIApplication) -> XCUIElement {
        #if os(macOS)
        app.groups[AccessibilityID.missCard]
        #else
        app.otherElements[AccessibilityID.missCard]
        #endif
    }

    private func eitherCard(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier == %@ OR identifier == %@",
                AccessibilityID.lookupCard, AccessibilityID.missCard
            )
        ).firstMatch
    }

    /// Closes the open card through its real dismiss surface: the scrim
    /// tap on macOS, the Close button elsewhere.
    private func dismissCard(_ app: XCUIApplication) {
        guard eitherCard(app).exists else { return }
        JourneySteps.front(app)
        #if os(macOS)
        let wash = app.scrollViews[AccessibilityID.readerWash]
        wash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).click()
        #else
        let close = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Close")
        ).firstMatch
        JourneySteps.tap(app, close)
        #endif
    }

    // MARK: - Waits and telemetry

    private func waitForReaderLabel(
        _ expected: String, on app: XCUIApplication, _ message: String
    ) {
        let target = playButton(app)
        let predicate = NSPredicate(format: "label == %@", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: target)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: Waits.state), .completed,
            message
        )
    }

    private func pollTelemetry(
        timeout: TimeInterval, where predicate: ([TelemetryEvent]) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate(telemetryEvents()) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return predicate(telemetryEvents())
    }

    private func telemetryEvents() -> [TelemetryEvent] {
        let url = directory.appendingPathComponent(TelemetryLog.defaultFileName)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)
        else { return [] }
        let decoder = JSONDecoder()
        return text.split(separator: "\n").compactMap {
            try? decoder.decode(TelemetryEvent.self, from: Data($0.utf8))
        }
    }

    // MARK: - Frame counters (#174, diagnostics)

    /// Tap/scrub (and speed/playback) frames-over-budget counts from the
    /// shared run's telemetry, published as kept attachments before class
    /// tearDown deletes the telemetry directory. The new harness emits no
    /// `benchmark.interaction` rows to pair tap windows against (the old
    /// driver is gone), so warm-up exclusion is per-type drop-first-N in
    /// file order: tap drops `2 * warmups` (play + pause warm-up acts),
    /// the other windows drop `warmups`. Counts cover the whole shared
    /// run (measured acts plus resets/calibration windows) and are
    /// diagnostics: warn-only, never a gate, never a failed run.
    private func publishFrameCounters() {
        let report = Self.frameCounterReport(
            telemetryEvents(), warmups: warmups, measured: measured)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(report) else { return }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "frame-counters.json"
        attachment.lifetime = .keepAlways
        XCTContext.runActivity(named: "frame counters") { activity in
            activity.add(attachment)
        }
        if let out = Self.environment("READ_LATER_BENCH_FRAME_COUNTERS_OUT") {
            let url = URL(fileURLWithPath: out)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
        }
        let telemetryURL = directory.appendingPathComponent(TelemetryLog.defaultFileName)
        if let telemetry = try? Data(contentsOf: telemetryURL) {
            let raw = XCTAttachment(
                data: telemetry, uniformTypeIdentifier: "public.jsonl")
            raw.name = "interaction-telemetry.jsonl"
            raw.lifetime = .keepAlways
            XCTContext.runActivity(named: "interaction telemetry") { activity in
                activity.add(raw)
            }
            if let out = Self.environment("READ_LATER_BENCH_TELEMETRY_OUT") {
                let url = URL(fileURLWithPath: out)
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? telemetry.write(to: url)
            }
        }
    }

    private struct FrameCounterReport: Codable {
        struct Counter: Codable {
            var over: Int
            var n: Int
        }

        var budgetMs: Double
        var warmups: Int
        var measured: Int
        var counting: String
        var counters: [String: Counter]
    }

    private static let frameBudgetMs = 16.68

    private static func frameCounterReport(
        _ events: [TelemetryEvent], warmups: Int, measured: Int
    ) -> FrameCounterReport {
        var counters: [String: FrameCounterReport.Counter] = [:]
        func count(_ key: String, _ windows: [TelemetryEvent]) {
            guard !windows.isEmpty else { return }
            counters[key] = FrameCounterReport.Counter(
                over: windows.map(overBudgetFrames).reduce(0, +),
                n: windows.count
            )
        }
        func windows(_ name: String, drop: Int) -> [TelemetryEvent] {
            Array(events.filter { $0.event == name }.dropFirst(drop))
        }
        count("tap.framesOverBudget", windows(TelemetryName.frameTapWindow, drop: warmups * 2))
        count("scrub.framesOverBudget", windows(TelemetryName.frameScrubWindow, drop: warmups))
        count("speed.framesOverBudget", windows("frame.speed_window", drop: warmups))
        count("playback.framesOverBudget", windows("frame.playback_window", drop: warmups))
        return FrameCounterReport(
            budgetMs: frameBudgetMs, warmups: warmups, measured: measured,
            counting: "per-type drop-first-N over the shared run (new harness; "
                + "no benchmark.interaction pairing)",
            counters: counters)
    }

    /// One over-budget frame is one adjacent gap above the 60 Hz budget. The
    /// ordered list is authoritative; old windows without it fall back to
    /// their worst gap and contribute at most one. An empty `gapsMs` counts
    /// zero (matching the Rust judge, which parses the empty string to no
    /// over-budget gaps rather than falling back); current windows always
    /// carry at least one gap, so this only matters for foreign telemetry.
    private static func overBudgetFrames(_ window: TelemetryEvent) -> Int {
        if let gaps = window.fields["gapsMs"] {
            return gaps.split(separator: ",")
                .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                .filter { $0 > frameBudgetMs }
                .count
        }
        guard let longest = window.fields["longestGapMs"].flatMap(Double.init) else { return 0 }
        return longest > frameBudgetMs ? 1 : 0
    }

    /// UI-test runners forward `TEST_RUNNER_`-prefixed variables (stripped)
    /// into the test process; also accept the older `TESTRUNNER_` spelling
    /// and the plain name, first present wins.
    private static func environment(_ name: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        for key in ["TEST_RUNNER_\(name)", "TESTRUNNER_\(name)", name] {
            let value = env[key]
            if value?.isEmpty == false { return value }
        }
        return nil
    }

    private static func integerEnvironment(_ name: String, fallback: Int) -> Int {
        // UI-test runners forward only TEST_RUNNER_-prefixed variables
        // (stripped) into the test process; check that spelling first so
        // CI can set counts that actually arrive.
        let env = ProcessInfo.processInfo.environment
        return env["TEST_RUNNER_\(name)"].flatMap(Int.init)
            ?? env[name].flatMap(Int.init)
            ?? fallback
    }
}
