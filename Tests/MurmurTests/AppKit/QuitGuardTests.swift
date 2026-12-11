import XCTest
@testable import MurmurCore

/// Quitting while a class records: always asked, and never stuck behind a stop that hangs.
@MainActor
final class QuitGuardTests: XCTestCase {

    func testOnlyARecordingNeedsConfirmation() {
        XCTAssertTrue(QuitGuard.needsConfirmation(isRecordingMeeting: true))
        XCTAssertFalse(QuitGuard.needsConfirmation(isRecordingMeeting: false))
    }

    /// The stop that a quit waits for is bounded: a recorder teardown that never returns must not
    /// make Murmur impossible to quit.
    func testAStopThatHangsIsGivenUpOnAtTheBound() async {
        let started = Date()
        let finished = await BoundedWait.run(timeout: .milliseconds(200)) {
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }  // never resumes
        }
        XCTAssertFalse(finished)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testAStopThatFinishesIsWaitedFor() async {
        var stopped = false
        let finished = await BoundedWait.run(timeout: .seconds(5)) {
            try? await Task.sleep(for: .milliseconds(20))
            stopped = true
        }
        XCTAssertTrue(finished)
        XCTAssertTrue(stopped)
    }
}
