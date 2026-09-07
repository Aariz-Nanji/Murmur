import XCTest
@testable import MurmurKit

final class RecordingSessionTests: XCTestCase {

    private func session() -> RecordingSession {
        RecordingSession(clientId: UUID(), type: .lecture, startedAt: Date(timeIntervalSince1970: 0))
    }

    func testStartsIdleAndBecomesRecording() {
        var s = session()
        XCTAssertEqual(s.state, .idle)
        s.start(at: 0)
        XCTAssertEqual(s.state, .recording)
    }

    func testElapsedTracksTheClockWhileRecording() {
        var s = session()
        s.start(at: 100)
        XCTAssertEqual(s.elapsed(at: 130), 30, accuracy: 0.001)
    }

    func testInterruptionDoesNotAdvanceElapsedTime() {
        var s = session()
        s.start(at: 0)
        s.interrupt(at: 10)      // phone call
        XCTAssertEqual(s.state, .interrupted)
        // A three-minute call must not appear as three minutes of silent lecture, or every
        // bookmark after it points at the wrong moment.
        XCTAssertEqual(s.elapsed(at: 190), 10, accuracy: 0.001)
        s.resume(at: 190)
        XCTAssertEqual(s.state, .recording)
        XCTAssertEqual(s.elapsed(at: 200), 20, accuracy: 0.001)
    }

    func testInterruptionRecordsASegmentBoundary() {
        var s = session()
        s.start(at: 0)
        s.interrupt(at: 12)
        s.resume(at: 60)
        // §4: the gap is recorded as a boundary rather than silently ignored, so the transcript
        // can show that something was missed.
        XCTAssertEqual(s.segmentBoundariesMs, [12_000])
    }

    func testBookmarksAreRelativeToRecordedTimeNotWallClock() {
        var s = session()
        s.start(at: 0)
        s.addBookmark(at: 30, label: "exam hint")
        s.interrupt(at: 40)
        s.resume(at: 100)        // a minute of phone call
        s.addBookmark(at: 110, label: "after the call")

        XCTAssertEqual(s.bookmarks.count, 2)
        XCTAssertEqual(s.bookmarks[0].atMs, 30_000)
        XCTAssertEqual(s.bookmarks[0].label, "exam hint")
        // 40 s recorded before the call + 10 s after it.
        XCTAssertEqual(s.bookmarks[1].atMs, 50_000)
    }

    func testBookmarkWhileInterruptedIsIgnored() {
        var s = session()
        s.start(at: 0)
        s.interrupt(at: 10)
        s.addBookmark(at: 20, label: "during a call")
        XCTAssertTrue(s.bookmarks.isEmpty)
    }

    func testFinishFreezesTheDuration() {
        var s = session()
        s.start(at: 0)
        s.finish(at: 90)
        XCTAssertEqual(s.state, .finished)
        XCTAssertEqual(s.elapsed(at: 10_000), 90, accuracy: 0.001)
        XCTAssertEqual(s.durationSeconds, 90)
    }

    func testFinishWhileInterruptedStillEndsCleanly() {
        var s = session()
        s.start(at: 0)
        s.interrupt(at: 25)
        s.finish(at: 400)
        // The call never ended; the recording is still 25 seconds long, not 400.
        XCTAssertEqual(s.state, .finished)
        XCTAssertEqual(s.durationSeconds, 25)
    }

    func testDoubleStartIsIgnored() {
        var s = session()
        s.start(at: 0)
        s.start(at: 50)
        XCTAssertEqual(s.elapsed(at: 100), 100, accuracy: 0.001)
    }

    func testResumeWithoutInterruptionIsIgnored() {
        var s = session()
        s.start(at: 0)
        s.resume(at: 10)
        XCTAssertEqual(s.state, .recording)
        XCTAssertTrue(s.segmentBoundariesMs.isEmpty)
    }
}
