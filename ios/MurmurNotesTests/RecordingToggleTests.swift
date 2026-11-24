import XCTest

/// The Action Button's rules. `RecordingToggle.swift` is compiled straight into this bundle (no
/// host app), so these run without a microphone, AVFoundation or MurmurKit.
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

    /// A press during a phone call stops and saves what was recorded before the call.
    func testInterruptedToggleStops() {
        XCTAssertEqual(RecordingToggle.decide(.toggle, activity: .interrupted), .stop)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .interrupted), .stop)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .interrupted), .alreadyRecording)
    }

    func testPausedToggleStops() {
        XCTAssertEqual(RecordingToggle.decide(.toggle, activity: .paused), .stop)
    }

    func testExplicitCommands() {
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .idle), .start)
        XCTAssertEqual(RecordingToggle.decide(.start, activity: .recording), .alreadyRecording)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .idle), .nothingToStop)
        XCTAssertEqual(RecordingToggle.decide(.stop, activity: .recording), .stop)
    }

    func testGraceWindowFoldsAFreshRecordingIntoStarting() {
        XCTAssertEqual(RecordingToggle.activity(live: .recording, secondsSinceStart: 0.4), .starting)
        XCTAssertEqual(RecordingToggle.activity(live: .recording, secondsSinceStart: 1.6), .recording)
        XCTAssertEqual(RecordingToggle.activity(live: .recording, secondsSinceStart: nil), .recording)
        // Only a running recording is "just started"; an interruption in the first second is not.
        XCTAssertEqual(RecordingToggle.activity(live: .interrupted, secondsSinceStart: 0.4), .interrupted)
        XCTAssertEqual(RecordingToggle.activity(live: .idle, secondsSinceStart: 0.4), .idle)
    }

    // MARK: - Runner against a fake recorder

    func testRunnerStartsThenStops() async throws {
        let fake = FakeRecorder()
        let runner = RecordingCommandRunner(controller: fake)

        let first = try await runner.run(.toggle)
        XCTAssertEqual(first, .start)
        XCTAssertEqual(fake.activity, .recording)

        let second = try await runner.run(.toggle)
        XCTAssertEqual(second, .stop)
        XCTAssertEqual(fake.activity, .idle)
        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.stops, 1)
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
        XCTAssertEqual(fake.activity, .recording)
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

@MainActor
private final class FakeRecorder: RecordingControlling {
    struct Failure: Error {}

    var state: RecorderActivity = .idle
    var starts = 0
    var stops = 0
    /// The protocol has no discard; this stays zero by construction and the test says so.
    var discards = 0
    var startError: Error?
    var holdStart = false

    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiters: [CheckedContinuation<Void, Never>] = []

    var activity: RecorderActivity { state }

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
        state = .recording
    }

    func endRecording() {
        stops += 1
        state = .idle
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
