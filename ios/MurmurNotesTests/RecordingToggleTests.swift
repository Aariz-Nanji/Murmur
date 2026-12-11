import XCTest

/// The Action Button's rules. `RecordingToggle.swift` is compiled straight into this bundle (no
/// host app), so these run without a microphone, AVFoundation or MurmurKit.
///
/// The gesture under test (DESIGN.md, "Action Button and recording intents"): one activation
/// starts; releasing the button does nothing; while recording, the next activation adds a mark.
/// **Nothing on the Action Button or the Control Center tile stops a recording.** Only the
/// explicit Stop command (a Shortcut or Siri phrase that says "stop") does.
@MainActor
final class RecordingToggleTests: XCTestCase {

    private let everyActivity: [RecorderActivity] = [
        .idle, .starting, .justStopped, .recording, .paused, .interrupted, .orphaned,
    ]

    // MARK: - Decisions

    /// The bug: a press while recording used to decide `.stop` and end the lecture.
    func testRecordOrMarkNeverStopsARecording() {
        for activity in everyActivity {
            let decision = RecordingToggle.decide(.recordOrMark, activity: activity)
            XCTAssertNotEqual(decision, .stop, "a press while \(activity) must not stop")
            XCTAssertNotEqual(decision, .recoverOrphan, "a press while \(activity) must not stop")
        }
    }

    func testIdlePressStarts() {
        XCTAssertEqual(RecordingToggle.decide(.recordOrMark, activity: .idle), .start)
    }

    func testRecordingPressMarks() {
        XCTAssertEqual(RecordingToggle.decide(.recordOrMark, activity: .recording), .mark)
    }

    func testStartingPressIsIgnored() {
        XCTAssertEqual(RecordingToggle.decide(.recordOrMark, activity: .starting), .alreadyStarting)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .starting), .alreadyStarting)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .starting), .alreadyStarting)
    }

    func testJustStoppedPressIsIgnoredButExplicitCommandsAreNot() {
        XCTAssertEqual(RecordingToggle.decide(.recordOrMark, activity: .justStopped), .alreadyStopped)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .justStopped), .start)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .justStopped), .nothingToStop)
    }

    /// Paused or interrupted: nothing is being captured, so there is no moment to mark, and the
    /// press must not stop or resume either. Explicit Stop still stops and keeps the audio.
    func testPausedOrInterruptedPressDoesNothing() {
        XCTAssertEqual(RecordingToggle.decide(.recordOrMark, activity: .paused), .notMarkedWhilePaused)
        XCTAssertEqual(RecordingToggle.decide(.recordOrMark, activity: .interrupted), .notMarkedWhilePaused)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .interrupted), .stop)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .interrupted), .alreadyRecording)
    }

    /// A dead process's Live Activity still says "Recording", but nothing is. A press starts a
    /// new recording, so the rest of the lecture is captured; the dead one's audio is saved from
    /// disk either way. An explicit Stop still recovers it.
    func testOrphanedRecordingPressStartsAgain() {
        XCTAssertEqual(RecordingToggle.decide(.recordOrMark, activity: .orphaned), .start)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .orphaned), .recoverOrphan)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .orphaned), .start)
    }

    func testExplicitCommands() {
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .idle), .start)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .recording), .alreadyRecording)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .idle), .nothingToStop)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .recording), .stop)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .paused), .stop)
    }

    func testDebounceFoldsAFreshRecordingIntoStarting() {
        XCTAssertEqual(RecordingToggle.activity(live: .recording, secondsSinceStart: 0.4), .starting)
        XCTAssertEqual(RecordingToggle.activity(live: .recording, secondsSinceStart: 1.6), .recording)
        XCTAssertEqual(RecordingToggle.activity(live: .recording, secondsSinceStart: nil), .recording)
        // Only a running recording is "just started"; an interruption in the first second is not.
        XCTAssertEqual(RecordingToggle.activity(live: .interrupted, secondsSinceStart: 0.4), .interrupted)
        XCTAssertEqual(RecordingToggle.activity(live: .idle, secondsSinceStart: 0.4), .idle)
    }

    func testDebounceFoldsAFreshStopIntoJustStopped() {
        XCTAssertEqual(RecordingToggle.activity(live: .idle, secondsSinceStart: nil, secondsSinceStop: 0.3), .justStopped)
        XCTAssertEqual(RecordingToggle.activity(live: .idle, secondsSinceStart: nil, secondsSinceStop: 2), .idle)
        // A clock that went backwards is not "just".
        XCTAssertEqual(RecordingToggle.activity(live: .idle, secondsSinceStart: nil, secondsSinceStop: -5), .idle)
    }

    func testTheRecorderWinsOverStaleTimers() {
        // A start timestamp left over from an earlier recording must not make a recorder that is
        // idle *now* look busy, and a stop timestamp must not hide a recording that is running.
        XCTAssertEqual(RecordingToggle.activity(live: .idle, secondsSinceStart: 0.2), .idle)
        XCTAssertEqual(RecordingToggle.activity(live: .recording, secondsSinceStart: nil, secondsSinceStop: 0.2), .recording)
        XCTAssertEqual(RecordingToggle.activity(live: .recording, secondsSinceStart: nil, orphanedRecording: true), .recording)
        XCTAssertEqual(RecordingToggle.activity(live: .idle, secondsSinceStart: nil, orphanedRecording: true), .orphaned)
    }

    // MARK: - Microphone permission

    func testDeniedMicrophoneRefusesEveryStart() {
        XCTAssertEqual(MicrophoneGate.refusal(for: .denied, canAsk: true), .denied)
        XCTAssertEqual(MicrophoneGate.refusal(for: .denied, canAsk: false), .denied)
    }

    func testUnaskedMicrophoneIsRefusedOnlyWhereThePromptCannotShow() {
        XCTAssertNil(MicrophoneGate.refusal(for: .undetermined, canAsk: true))
        XCTAssertEqual(MicrophoneGate.refusal(for: .undetermined, canAsk: false), .notAskedYet)
    }

    func testGrantedMicrophoneStarts() {
        XCTAssertNil(MicrophoneGate.refusal(for: .granted, canAsk: true))
        XCTAssertNil(MicrophoneGate.refusal(for: .granted, canAsk: false))
    }

    // MARK: - Runner against a fake recorder

    private func expect(
        _ runner: RecordingCommandRunner, _ command: RecordingCommand, _ decision: RecordingDecision,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let actual = try await runner.run(command)
        XCTAssertEqual(actual, decision, file: file, line: line)
    }

    /// The whole gesture: activation starts; the button is released (no event reaches the app,
    /// time passes); the recording is still going; the next activation marks and the lecture
    /// carries on.
    func testStartReleaseStillRecordingThenSecondActivationMarks() async throws {
        let fake = FakeRecorder()
        let runner = RecordingCommandRunner(controller: fake)

        let first = try await runner.run(.recordOrMark)
        XCTAssertEqual(first, .start)
        XCTAssertTrue(fake.isCapturing)

        // The release. Nothing is called, because nothing is delivered; the lecture runs on.
        fake.advance(by: 45 * 60)
        XCTAssertTrue(fake.isCapturing, "releasing the button must not stop the recording")
        XCTAssertEqual(runner.activity, .recording)

        let second = try await runner.run(.recordOrMark)
        XCTAssertEqual(second, .mark)
        XCTAssertTrue(fake.isCapturing, "a second press must not stop the lecture")
        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.marks, 1)
        XCTAssertEqual(fake.stops, 0)
        XCTAssertEqual(fake.discards, 0)
    }

    func testEveryLaterPressAddsAnotherMark() async throws {
        let fake = FakeRecorder()
        let runner = RecordingCommandRunner(controller: fake)

        try await expect(runner, .recordOrMark, .start)
        for _ in 0..<3 {
            fake.advance(by: 120)
            try await expect(runner, .recordOrMark, .mark)
        }
        XCTAssertEqual(fake.marks, 3)
        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.stops, 0)
        XCTAssertTrue(fake.isCapturing)
    }

    /// Only the explicit Stop command stops, and it saves.
    func testExplicitStopStillStopsAndSaves() async throws {
        let fake = FakeRecorder()
        let runner = RecordingCommandRunner(controller: fake)

        try await expect(runner, .recordOrMark, .start)
        fake.advance(by: 600)
        try await expect(runner, .stop, .stop)
        XCTAssertFalse(fake.isCapturing)
        XCTAssertEqual(fake.saved, 1, "a stop goes through the save path, like the Stop button")
        XCTAssertEqual(fake.discards, 0)
    }

    /// One press delivered twice (or a nervous double press) inside the debounce window starts
    /// exactly one recording and does not mark it a second in.
    func testDoubleFireWithinDebounceAfterStartIsIgnored() async throws {
        let fake = FakeRecorder()
        let runner = RecordingCommandRunner(controller: fake)

        try await expect(runner, .recordOrMark, .start)
        fake.advance(by: 0.3)
        try await expect(runner, .recordOrMark, .alreadyStarting)
        fake.advance(by: 0.9)
        try await expect(runner, .recordOrMark, .alreadyStarting)

        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.marks, 0)
        XCTAssertEqual(fake.stops, 0)
        XCTAssertTrue(fake.isCapturing)

        // Past the window, the next activation is a real mark.
        fake.advance(by: 1)
        try await expect(runner, .recordOrMark, .mark)
        XCTAssertEqual(fake.marks, 1)
        XCTAssertEqual(fake.stops, 0)
    }

    /// Right after an explicit Stop, a press must not start an empty recording a moment later.
    func testPressWithinDebounceAfterStopIsIgnored() async throws {
        let fake = FakeRecorder()
        let runner = RecordingCommandRunner(controller: fake)

        try await runner.run(.recordOrMark)
        fake.advance(by: 600)
        try await expect(runner, .stop, .stop)
        fake.advance(by: 0.4)
        try await expect(runner, .recordOrMark, .alreadyStopped)

        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.stops, 1)
        XCTAssertFalse(fake.isCapturing)

        fake.advance(by: 2)
        try await expect(runner, .recordOrMark, .start)
        XCTAssertEqual(fake.starts, 2)
    }

    /// The double-start guard: a second press while the first start is suspended (iOS 17 opening
    /// the app) must not start a second recording, and must not stop the first.
    func testSecondPressDuringSuspendedStartDoesNothing() async throws {
        let fake = FakeRecorder()
        fake.holdStart = true
        let runner = RecordingCommandRunner(controller: fake)

        let firstPress = Task { try await runner.run(.recordOrMark) }
        await fake.waitUntilStartIsHeld()

        XCTAssertEqual(runner.activity, .starting)
        let secondPress = try await runner.run(.recordOrMark)
        XCTAssertEqual(secondPress, .alreadyStarting)

        fake.releaseStart()
        let firstResult = try await firstPress.value
        XCTAssertEqual(firstResult, .start)
        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.stops, 0)
        XCTAssertTrue(fake.isCapturing)
    }

    /// iOS killed Murmur mid-lecture. The relaunched process has a fresh runner and an idle
    /// recorder, but the Live Activity left by the dead process still says "Recording". An
    /// explicit Stop saves that recording from disk and starts nothing.
    func testStopAfterTheAppWasKilledRecoversTheRecordingInsteadOfStartingANewOne() async throws {
        let fake = FakeRecorder()
        fake.orphaned = true
        let relaunchedRunner = RecordingCommandRunner(controller: fake)

        XCTAssertEqual(relaunchedRunner.activity, .orphaned)
        let press = try await relaunchedRunner.run(.stop)
        XCTAssertEqual(press, .recoverOrphan)
        XCTAssertEqual(fake.recovered, 1)
        XCTAssertEqual(fake.starts, 0)
        XCTAssertEqual(fake.discards, 0)
        XCTAssertFalse(fake.orphaned)

        // And the press after that is debounced, then a normal start.
        try await expect(relaunchedRunner, .recordOrMark, .alreadyStopped)
        fake.advance(by: 2)
        try await expect(relaunchedRunner, .recordOrMark, .start)
    }

    /// The same kill, but the next thing is an Action Button press: it records again, so the
    /// rest of the lecture is not lost, and never stops anything.
    func testPressAfterTheAppWasKilledStartsRecordingAgain() async throws {
        let fake = FakeRecorder()
        fake.orphaned = true
        let relaunchedRunner = RecordingCommandRunner(controller: fake)

        try await expect(relaunchedRunner, .recordOrMark, .start)
        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.stops, 0)
        XCTAssertTrue(fake.isCapturing)
    }

    /// A relaunch while the recording survived (the process was only suspended, or the scene was
    /// rebuilt): a new runner reads the real recorder, so the press marks rather than starting a
    /// second recording over the first.
    func testANewRunnerSeesARecordingItDidNotStart() async throws {
        let fake = FakeRecorder()
        fake.state = .recording
        let runner = RecordingCommandRunner(controller: fake)

        try await expect(runner, .recordOrMark, .mark)
        XCTAssertEqual(fake.starts, 0)
        XCTAssertEqual(fake.marks, 1)
        XCTAssertEqual(fake.stops, 0)
    }

    func testFailedStartLeavesRunnerIdle() async {
        let fake = FakeRecorder()
        fake.startError = FakeRecorder.Failure()
        let runner = RecordingCommandRunner(controller: fake)

        do {
            try await runner.run(.recordOrMark)
            XCTFail("expected the start to throw")
        } catch {}
        XCTAssertFalse(runner.isStarting)
        XCTAssertEqual(runner.activity, .idle)
    }

    /// A press during a phone call neither stops nor marks: the lecture is still there afterwards.
    func testInterruptedPressLeavesTheRecordingAlone() async throws {
        let fake = FakeRecorder()
        fake.state = .interrupted
        let runner = RecordingCommandRunner(controller: fake)

        let result = try await runner.run(.recordOrMark)
        XCTAssertEqual(result, .notMarkedWhilePaused)
        XCTAssertEqual(fake.stops, 0)
        XCTAssertEqual(fake.marks, 0)
        XCTAssertTrue(fake.isCapturing)
    }

    /// Explicit Stop during a phone call stops and keeps what was recorded before it.
    func testInterruptedExplicitStopStopsAndKeepsAudio() async throws {
        let fake = FakeRecorder()
        fake.state = .interrupted
        let runner = RecordingCommandRunner(controller: fake)

        let result = try await runner.run(.stop)
        XCTAssertEqual(result, .stop)
        XCTAssertEqual(fake.stops, 1)
        XCTAssertEqual(fake.discards, 0)
    }
}

/// The Dynamic Island and Lock Screen timer while paused or interrupted. Running, the system's
/// `Text(timerInterval:)` reads "4:07" under an hour and "1:05:12" past it; the frozen text must
/// read the same, and lectures run 50 to 90 minutes.
final class RecordingActivityTimerTests: XCTestCase {

    private func frozen(_ seconds: TimeInterval) -> String {
        RecordingActivityAttributes.ContentState(
            status: .paused, elapsedSeconds: seconds, capturedAt: Date(), marks: 0
        ).frozenTimerText
    }

    func testUnderAnHourIsMinutesAndSeconds() {
        XCTAssertEqual(frozen(0), "0:00")
        XCTAssertEqual(frozen(247), "4:07")
        XCTAssertEqual(frozen(59 * 60 + 59.9), "59:59")
    }

    func testAnHourOrMoreShowsHours() {
        XCTAssertEqual(frozen(3600), "1:00:00")
        XCTAssertEqual(frozen(3600 + 5 * 60 + 12), "1:05:12")
        XCTAssertEqual(frozen(90 * 60), "1:30:00")
    }
}

/// A recorder with a hand-driven clock, folding its state through the same
/// `RecordingToggle.activity` the real `RecordingRemote` uses.
@MainActor
private final class FakeRecorder: RecordingControlling {
    struct Failure: Error {}

    /// What the recorder itself reports — the equivalent of `AudioRecorderService.session`.
    var state: RecorderActivity = .idle
    /// A dead process's recording is still on the Lock Screen.
    var orphaned = false
    var starts = 0
    var stops = 0
    var marks = 0
    /// Recordings handed to the save → outbox path.
    var saved = 0
    var recovered = 0
    /// The protocol has no discard; this stays zero by construction and the tests say so.
    var discards = 0
    var startError: Error?
    var holdStart = false

    private var now: TimeInterval = 1_000
    private var lastStart: TimeInterval?
    private var lastStop: TimeInterval?

    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiters: [CheckedContinuation<Void, Never>] = []

    var isCapturing: Bool { [.recording, .paused, .interrupted].contains(state) }

    var activity: RecorderActivity {
        RecordingToggle.activity(
            live: state,
            secondsSinceStart: lastStart.map { now - $0 },
            secondsSinceStop: lastStop.map { now - $0 },
            orphanedRecording: orphaned
        )
    }

    func advance(by seconds: TimeInterval) { now += seconds }

    func beginRecording() async throws {
        if let startError { throw startError }
        if holdStart {
            await withCheckedContinuation { continuation in
                held = continuation
                heldWaiters.forEach { $0.resume() }
                heldWaiters.removeAll()
            }
        }
        starts += 1
        orphaned = false
        state = .recording
        lastStart = now
        lastStop = nil
    }

    func endRecording() {
        stops += 1
        saved += 1
        state = .idle
        lastStart = nil
        lastStop = now
    }

    func markRecording() {
        marks += 1
    }

    func recoverOrphanedRecording() async {
        recovered += 1
        saved += 1
        orphaned = false
        lastStop = now
    }

    func waitUntilStartIsHeld() async {
        if held != nil { return }
        await withCheckedContinuation { heldWaiters.append($0) }
    }

    func releaseStart() {
        held?.resume()
        held = nil
    }
}

/// What Murmur offers the system: Shortcuts, Siri, Spotlight and Settings › Action Button.
/// The intents themselves link AppIntents and the app, which this logic bundle cannot, so these
/// read the source, as `BackgroundTranscriptionConfigTests` reads the Info.plist.
///
/// DESIGN.md: nothing on the Action Button stops a recording. Anything an intent can do, a
/// person can put on the Action Button, so no intent may stop one; stopping is the app's Stop.
final class PublishedIntentsTests: XCTestCase {

    private var intentsDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("MurmurNotes/Intents", isDirectory: true)
    }

    private func source(_ name: String) throws -> String {
        try String(contentsOf: intentsDirectory.appendingPathComponent(name), encoding: .utf8)
    }

    private func allIntentSources() throws -> [String: String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: intentsDirectory.path)
            .filter { $0.hasSuffix(".swift") }
        XCTAssertFalse(names.isEmpty, "found no intent sources at \(intentsDirectory.path)")
        return try Dictionary(uniqueKeysWithValues: names.map { ($0, try source($0)) })
    }

    /// The App Shortcuts block: what appears with no setup in Siri, Spotlight and the Action
    /// Button's Shortcut list.
    private func appShortcutsBlock() throws -> String {
        let text = try source("RecordingIntents.swift")
        let start = try XCTUnwrap(text.range(of: "static var appShortcuts"))
        return String(text[start.lowerBound...])
    }

    func testNoIntentStopsARecording() throws {
        for (name, text) in try allIntentSources() {
            XCTAssertFalse(text.contains(".run(.stop"), "\(name) has an intent that stops a recording")
            XCTAssertFalse(text.contains("StopRecordingIntent"), "\(name) still declares or names a Stop intent")
        }
    }

    func testOnlyStartAndRecordOrMarkArePublished() throws {
        let block = try appShortcutsBlock()
        let published = block.components(separatedBy: "intent: ").dropFirst()
            .map { String($0.prefix { $0.isLetter }) }
        XCTAssertEqual(Set(published), ["RecordOrMarkIntent", "StartRecordingIntent"])
    }

    /// Every phrase says what the intent does when nothing is recording. A phrase that names
    /// only marking ("Mark this in Murmur") would open the microphone when idle.
    func testNoPublishedPhraseIsMarkOnlyOrStop() throws {
        let block = try appShortcutsBlock()
        let phrases = block.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("\"") && $0.contains(".applicationName") }
        XCTAssertFalse(phrases.isEmpty)
        for phrase in phrases {
            let words = phrase.lowercased()
            XCTAssertFalse(words.contains("stop"), "\(phrase) offers to stop a recording")
            if words.contains("mark") {
                XCTAssertTrue(words.contains("record"), "\(phrase) is mark-only but starts recording when idle")
            }
        }
    }
}
