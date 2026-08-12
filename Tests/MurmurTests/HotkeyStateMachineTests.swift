import XCTest
@testable import MurmurCore

/// Covers every case listed in PRD §7.1. No OS involvement: the state machine is fed
/// synthetic timestamps, so these run headless with no permissions granted.
final class HotkeyStateMachineTests: XCTestCase {

    private var sm = HotkeyStateMachine()

    override func setUp() {
        super.setUp()
        sm = HotkeyStateMachine()
    }

    // MARK: - §7.1: short tap alone → discard

    func testShortTapAloneIsDiscarded() {
        XCTAssertEqual(sm.handle(.keyDown, at: 0), .startRecording)
        XCTAssertEqual(sm.handle(.keyUp, at: 0.1), .none, "still waiting for a possible second tap")
        XCTAssertTrue(sm.isCapturing, "audio keeps buffering while the gesture is ambiguous")

        XCTAssertEqual(sm.tick(at: 0.3), .none, "double-tap window is still open")
        XCTAssertEqual(sm.tick(at: 0.55), .discard, "window closed with no second tap")
        XCTAssertFalse(sm.isCapturing)
        XCTAssertEqual(sm.state, .idle)
    }

    // MARK: - §7.1: hold 2 s → start then stop-and-transcribe

    func testHoldStartsThenTranscribes() {
        XCTAssertEqual(sm.handle(.keyDown, at: 0), .startRecording)
        XCTAssertEqual(sm.tick(at: 0.5), .none)
        XCTAssertEqual(sm.state, .holding(startedAt: 0), "held past the threshold → committed to hold")
        XCTAssertEqual(sm.tick(at: 1.5), .none)
        XCTAssertEqual(sm.handle(.keyUp, at: 2.0), .stopAndTranscribe)
        XCTAssertEqual(sm.state, .idle)
    }

    /// A long hold where no timer tick happened to land between down and up still counts as a hold.
    func testHoldWithoutAnyTickStillTranscribes() {
        XCTAssertEqual(sm.handle(.keyDown, at: 0), .startRecording)
        XCTAssertEqual(sm.handle(.keyUp, at: 2.0), .stopAndTranscribe)
    }

    // MARK: - §7.1: two taps in 300 ms → toggle; next single tap → stop

    func testDoubleTapEntersToggleAndSingleTapStops() {
        XCTAssertEqual(sm.handle(.keyDown, at: 0), .startRecording)
        XCTAssertEqual(sm.handle(.keyUp, at: 0.1), .none)
        XCTAssertEqual(sm.handle(.keyDown, at: 0.3), .enterToggle, "second press within 400 ms of release")
        XCTAssertTrue(sm.isToggling)

        // The key-up belonging to the second tap must not stop the session.
        XCTAssertEqual(sm.handle(.keyUp, at: 0.35), .none)
        XCTAssertTrue(sm.isToggling)

        // Long hands-free stretch; ticks must not end it.
        XCTAssertEqual(sm.tick(at: 30), .none)
        XCTAssertTrue(sm.isCapturing)

        XCTAssertEqual(sm.handle(.keyDown, at: 45), .stopAndTranscribe)
        XCTAssertEqual(sm.handle(.keyUp, at: 45.1), .none, "trailing key-up of the stopping tap is ignored")
        XCTAssertEqual(sm.state, .idle)
    }

    /// Toggle mode keeps the audio captured between the two taps, so nothing spoken is lost.
    func testToggleKeepsCaptureStartFromFirstKeyDown() {
        _ = sm.handle(.keyDown, at: 10)
        _ = sm.handle(.keyUp, at: 10.1)
        _ = sm.handle(.keyDown, at: 10.3)
        XCTAssertEqual(sm.captureStartedAt, 10)
    }

    // MARK: - §7.1: two taps 900 ms apart → two discards, no toggle

    func testTwoSlowTapsAreTwoDiscards() {
        XCTAssertEqual(sm.handle(.keyDown, at: 0), .startRecording)
        XCTAssertEqual(sm.handle(.keyUp, at: 0.1), .none)
        XCTAssertEqual(sm.tick(at: 0.55), .discard, "first tap expires")

        XCTAssertEqual(sm.handle(.keyDown, at: 0.9), .startRecording)
        XCTAssertEqual(sm.handle(.keyUp, at: 1.0), .none)
        XCTAssertEqual(sm.tick(at: 1.45), .discard, "second tap expires")
        XCTAssertFalse(sm.isToggling)
    }

    /// Same gesture, but with no tick between the taps — the late second press must start a
    /// fresh gesture rather than being mistaken for a double-tap.
    func testLateSecondPressWithoutTickDoesNotToggle() {
        _ = sm.handle(.keyDown, at: 0)
        _ = sm.handle(.keyUp, at: 0.1)
        XCTAssertEqual(sm.handle(.keyDown, at: 0.9), .startRecording)
        XCTAssertFalse(sm.isToggling)
        XCTAssertEqual(sm.captureStartedAt, 0.9, "the stale buffer is dropped, capture restarts")
    }

    // MARK: - §7.1: key-down with no key-up for 5 minutes → auto-stop

    func testHoldAutoStopsAtMaxDuration() {
        XCTAssertEqual(sm.handle(.keyDown, at: 0), .startRecording)
        XCTAssertEqual(sm.tick(at: 1), .none)
        XCTAssertEqual(sm.tick(at: 299), .none)
        XCTAssertEqual(sm.tick(at: 300), .stopAndTranscribe)
        XCTAssertEqual(sm.state, .idle)
    }

    func testToggleAutoStopsAtMaxDuration() {
        _ = sm.handle(.keyDown, at: 0)
        _ = sm.handle(.keyUp, at: 0.1)
        _ = sm.handle(.keyDown, at: 0.3)
        XCTAssertEqual(sm.tick(at: 299), .none)
        XCTAssertEqual(sm.tick(at: 300), .stopAndTranscribe)
    }

    // MARK: - §7.1 / §3.3: Escape cancels from any recording state

    func testEscapeCancelsFromPendingHold() {
        _ = sm.handle(.keyDown, at: 0)
        XCTAssertEqual(sm.handle(.escape, at: 0.1), .discard)
        XCTAssertEqual(sm.state, .idle)
    }

    func testEscapeCancelsFromHold() {
        _ = sm.handle(.keyDown, at: 0)
        _ = sm.tick(at: 0.5)
        XCTAssertEqual(sm.handle(.escape, at: 1.0), .discard)
        XCTAssertEqual(sm.state, .idle)
    }

    func testEscapeCancelsFromToggle() {
        _ = sm.handle(.keyDown, at: 0)
        _ = sm.handle(.keyUp, at: 0.1)
        _ = sm.handle(.keyDown, at: 0.3)
        XCTAssertEqual(sm.handle(.escape, at: 5), .discard)
        XCTAssertEqual(sm.state, .idle)
    }

    func testEscapeWhileIdleDoesNothing() {
        XCTAssertEqual(sm.handle(.escape, at: 0), .none)
    }

    // MARK: - §7.1: stale modifier state

    func testStateLostResetsToIdleAndDiscards() {
        _ = sm.handle(.keyDown, at: 0)
        _ = sm.tick(at: 0.5)
        XCTAssertEqual(sm.handle(.stateLost, at: 1.0), .discard)
        XCTAssertEqual(sm.state, .idle)
        XCTAssertFalse(sm.isCapturing)
    }

    func testStrayKeyUpWhileIdleIsIgnored() {
        // Happens after the app misses a key-down (e.g. tap was disabled at the time).
        XCTAssertEqual(sm.handle(.keyUp, at: 0), .none)
        XCTAssertEqual(sm.state, .idle)
    }

    func testKeyDownRepeatWhileHoldingIsIgnored() {
        _ = sm.handle(.keyDown, at: 0)
        _ = sm.tick(at: 0.5)
        XCTAssertEqual(sm.handle(.keyDown, at: 0.6), .none, "auto-repeat must not restart capture")
        XCTAssertEqual(sm.captureStartedAt, 0)
    }

    func testTickWhileIdleIsInert() {
        XCTAssertEqual(sm.tick(at: 0), .none)
        XCTAssertEqual(sm.tick(at: 10_000), .none)
    }

    // MARK: - Boundary conditions

    func testReleaseExactlyAtHoldThresholdCountsAsHold() {
        _ = sm.handle(.keyDown, at: 0)
        XCTAssertEqual(sm.handle(.keyUp, at: 0.4), .stopAndTranscribe)
    }

    func testSecondPressExactlyAtWindowEdgeStillToggles() {
        _ = sm.handle(.keyDown, at: 0)
        _ = sm.handle(.keyUp, at: 0.1)
        XCTAssertEqual(sm.handle(.keyDown, at: 0.5), .enterToggle)
    }

    func testCustomConfigurationIsRespected() {
        var fast = HotkeyStateMachine(
            configuration: .init(holdThreshold: 0.2, doubleTapWindow: 0.15, maxRecordingDuration: 10)
        )
        _ = fast.handle(.keyDown, at: 0)
        XCTAssertEqual(fast.handle(.keyUp, at: 0.25), .stopAndTranscribe, "0.25 s exceeds the 0.2 s hold threshold")

        _ = fast.handle(.keyDown, at: 1)
        _ = fast.handle(.keyUp, at: 1.05)
        XCTAssertEqual(fast.tick(at: 1.3), .discard, "0.15 s double-tap window has closed")
    }
}
