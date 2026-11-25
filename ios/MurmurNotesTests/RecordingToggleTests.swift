import XCTest

/// The Action Button's rules. `RecordingToggle.swift` is compiled straight into this bundle (no
/// host app), so these run without a microphone, AVFoundation or MurmurKit.
///
/// The gesture under test: one activation starts, releasing the button does nothing, the next
/// activation stops and saves. There is no "release" command because iOS delivers none.
@MainActor
final class RecordingToggleTests: XCTestCase {

    // MARK: - Decisions

    func testIdleToggleStarts() {
        XCTAssertEqual(RecordingToggle.decide(.toggle, activity: .idle), .start)
    }

    func testRecordingToggleStops() {
        XCTAssertEqual(RecordingToggle.decide(.toggle, activity: .recording), .stop)
    }

    func testStartingToggleIsIgnored() {
        XCTAssertEqual(RecordingToggle.decide(.toggle, activity: .starting), .alreadyStarting)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .starting), .alreadyStarting)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .starting), .alreadyStarting)
    }

    func testJustStoppedToggleIsIgnoredButExplicitCommandsAreNot() {
        XCTAssertEqual(RecordingToggle.decide(.toggle, activity: .justStopped), .alreadyStopped)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .justStopped), .start)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .justStopped), .nothingToStop)
    }

    /// A press during a phone call stops and saves what was recorded before the call.
    func testInterruptedToggleStops() {
        XCTAssertEqual(RecordingToggle.decide(.toggle, activity: .interrupted), .stop)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .interrupted), .stop)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .interrupted), .alreadyRecording)
    }

    func testPausedToggleStops() {
        XCTAssertEqual(RecordingToggle.decide(.toggle, activity: .paused), .stop)
    }

    func testOrphanedRecordingIsStoppedNotRestarted() {
        XCTAssertEqual(RecordingToggle.decide(.toggle, activity: .orphaned), .recoverOrphan)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .orphaned), .recoverOrphan)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .orphaned), .start)
    }

    func testExplicitCommands() {
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .idle), .start)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .recording), .alreadyRecording)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .idle), .nothingToStop)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .recording), .stop)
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

    // MARK: - Runner against a fake recorder

    private func expect(
        _ runner: RecordingCommandRunner, _ command: RecordingCommand, _ decision: RecordingDecision,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let actual = try await runner.run(command)
        XCTAssertEqual(actual, decision, file: file, line: line)
    }

    /// The whole gesture: activation starts; the button is released (no event reaches the app,
    /// time passes); the recording is still going; the next activation stops and saves it.
    func testStartReleaseStillRecordingThenSecondActivationStopsAndSaves() async throws {
        let fake = FakeRecorder()
        let runner = RecordingCommandRunner(controller: fake)

        let first = try await runner.run(.toggle)
        XCTAssertEqual(first, .start)
        XCTAssertTrue(fake.isCapturing)

        // The release. Nothing is called, because nothing is delivered; the lecture runs on.
        fake.advance(by: 45 * 60)
        XCTAssertTrue(fake.isCapturing, "releasing the button must not stop the recording")
        XCTAssertEqual(runner.activity, .recording)
        XCTAssertEqual(fake.stops, 0)

        let second = try await runner.run(.toggle)
        XCTAssertEqual(second, .stop)
        XCTAssertFalse(fake.isCapturing)
        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.stops, 1)
        XCTAssertEqual(fake.saved, 1, "a stop goes through the save path, like the Stop button")
        XCTAssertEqual(fake.discards, 0)
    }

    func testRunnerStartsThenStops() async throws {
        let fake = FakeRecorder()
        let runner = RecordingCommandRunner(controller: fake)

        let first = try await runner.run(.toggle)
        XCTAssertEqual(first, .start)
        XCTAssertTrue(fake.isCapturing)

        fake.advance(by: 2)
        let second = try await runner.run(.toggle)
        XCTAssertEqual(second, .stop)
        XCTAssertFalse(fake.isCapturing)
        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.stops, 1)
    }

    /// One press delivered twice (or a nervous double press) inside the debounce window starts
    /// exactly one recording and does not stop it.
    func testDoubleFireWithinDebounceAfterStartIsIgnored() async throws {
        let fake = FakeRecorder()
        let runner = RecordingCommandRunner(controller: fake)

        try await expect(runner, .toggle, .start)
        fake.advance(by: 0.3)
        try await expect(runner, .toggle, .alreadyStarting)
        fake.advance(by: 0.9)
        try await expect(runner, .toggle, .alreadyStarting)

        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.stops, 0)
        XCTAssertTrue(fake.isCapturing)

        // Past the window, the next activation is a real stop.
        fake.advance(by: 1)
        try await expect(runner, .toggle, .stop)
        XCTAssertEqual(fake.stops, 1)
    }

    /// The same on the way out: a doubled stop must not start an empty recording a moment later.
    func testDoubleFireWithinDebounceAfterStopIsIgnored() async throws {
        let fake = FakeRecorder()
        let runner = RecordingCommandRunner(controller: fake)

        try await runner.run(.toggle)
        fake.advance(by: 600)
        try await expect(runner, .toggle, .stop)
        fake.advance(by: 0.4)
        try await expect(runner, .toggle, .alreadyStopped)

        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.stops, 1)
        XCTAssertFalse(fake.isCapturing)

        fake.advance(by: 2)
        try await expect(runner, .toggle, .start)
        XCTAssertEqual(fake.starts, 2)
    }

    /// The double-start guard: a second press while the first start is suspended (iOS 17 opening
    /// the app) must not start a second recording, and must not stop the first.
    func testSecondPressDuringSuspendedStartDoesNothing() async throws {
        let fake = FakeRecorder()
        fake.holdStart = true
        let runner = RecordingCommandRunner(controller: fake)

        let firstPress = Task { try await runner.run(.toggle) }
        await fake.waitUntilStartIsHeld()

        XCTAssertEqual(runner.activity, .starting)
        let secondPress = try await runner.run(.toggle)
        XCTAssertEqual(secondPress, .alreadyStarting)

        fake.releaseStart()
        let firstResult = try await firstPress.value
        XCTAssertEqual(firstResult, .start)
        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.stops, 0)
        XCTAssertTrue(fake.isCapturing)
    }

    /// iOS killed Murmur mid-lecture. The relaunched process has a fresh runner and an idle
    /// recorder, but the Live Activity left by the dead process still says "Recording". The next
    /// activation saves that recording from disk and starts nothing.
    func testStopAfterTheAppWasKilledRecoversTheRecordingInsteadOfStartingANewOne() async throws {
        let fake = FakeRecorder()
        fake.orphaned = true
        let relaunchedRunner = RecordingCommandRunner(controller: fake)

        XCTAssertEqual(relaunchedRunner.activity, .orphaned)
        let press = try await relaunchedRunner.run(.toggle)
        XCTAssertEqual(press, .recoverOrphan)
        XCTAssertEqual(fake.recovered, 1)
        XCTAssertEqual(fake.starts, 0)
        XCTAssertEqual(fake.discards, 0)
        XCTAssertFalse(fake.orphaned)

        // And the press after that is debounced, then a normal start.
        try await expect(relaunchedRunner, .toggle, .alreadyStopped)
        fake.advance(by: 2)
        try await expect(relaunchedRunner, .toggle, .start)
    }

    /// A relaunch while the recording survived (the process was only suspended, or the scene was
    /// rebuilt): a new runner reads the real recorder, so the press stops rather than starting a
    /// second recording over the first.
    func testANewRunnerSeesARecordingItDidNotStart() async throws {
        let fake = FakeRecorder()
        fake.state = .recording
        let runner = RecordingCommandRunner(controller: fake)

        try await expect(runner, .toggle, .stop)
        XCTAssertEqual(fake.starts, 0)
        XCTAssertEqual(fake.stops, 1)
    }

    func testFailedStartLeavesRunnerIdle() async {
        let fake = FakeRecorder()
        fake.startError = FakeRecorder.Failure()
        let runner = RecordingCommandRunner(controller: fake)

        do {
            try await runner.run(.toggle)
            XCTFail("expected the start to throw")
        } catch {}
        XCTAssertFalse(runner.isStarting)
        XCTAssertEqual(runner.activity, .idle)
    }

    func testInterruptedRunnerStopsAndKeepsAudio() async throws {
        let fake = FakeRecorder()
        fake.state = .interrupted
        let runner = RecordingCommandRunner(controller: fake)

        let result = try await runner.run(.toggle)
        XCTAssertEqual(result, .stop)
        XCTAssertEqual(fake.stops, 1)
        XCTAssertEqual(fake.discards, 0)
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
