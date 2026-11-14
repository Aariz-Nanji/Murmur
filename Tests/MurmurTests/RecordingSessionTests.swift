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

    // MARK: - A pause the user asked for

    func testPausedTimeIsNotCounted() {
        var s = session()
        s.start(at: 0)
        s.pause(at: 20)
        XCTAssertEqual(s.state, .paused)
        // Five minutes with the recorder paused. The timer on screen reads this, so if paused time
        // counted, a lecture would claim minutes of audio that were never captured — and every
        // bookmark dropped after the pause would point past the end of the file.
        XCTAssertEqual(s.elapsed(at: 320), 20, accuracy: 0.001)
        s.resumeFromPause(at: 320)
        XCTAssertEqual(s.state, .recording)
        XCTAssertEqual(s.elapsed(at: 350), 50, accuracy: 0.001)
    }

    func testSeveralPausesEachExcludeTheirOwnSpan() {
        var s = session()
        s.start(at: 0)
        s.pause(at: 10)          // 10 s captured
        s.resumeFromPause(at: 40)   // 30 s paused
        s.pause(at: 55)          // 15 s more captured, 25 total
        s.resumeFromPause(at: 100)  // 45 s paused
        // 25 s banked plus 12 s of the current run. The wall clock says 112.
        XCTAssertEqual(s.elapsed(at: 112), 37, accuracy: 0.001)
    }

    func testPauseRecordsASegmentBoundary() {
        var s = session()
        s.start(at: 0)
        s.pause(at: 12)
        s.resumeFromPause(at: 300)
        // The same treatment a phone call gets: the gap is recorded at the offset where capture
        // stopped, rather than leaving silence nobody knows about. The boundary is in *recorded*
        // time, so it is 12 s and not the 300 s the clock moved.
        XCTAssertEqual(s.segmentBoundariesMs, [12_000])
    }

    func testEachPauseAddsItsOwnBoundaryAtRecordedTime() {
        var s = session()
        s.start(at: 0)
        s.pause(at: 10)
        s.resumeFromPause(at: 40)
        s.pause(at: 55)
        s.resumeFromPause(at: 100)
        // 10 s of audio before the first gap, 25 s before the second.
        XCTAssertEqual(s.segmentBoundariesMs, [10_000, 25_000])
    }

    func testPauseAndInterruptionShareTheOneTimeline() {
        var s = session()
        s.start(at: 0)
        s.pause(at: 10)             // user pause at 10 s of audio
        s.resumeFromPause(at: 70)
        s.interrupt(at: 80)         // phone call at 20 s of audio
        s.resume(at: 200)
        XCTAssertEqual(s.segmentBoundariesMs, [10_000, 20_000])
        XCTAssertEqual(s.elapsed(at: 210), 30, accuracy: 0.001)
    }

    func testResumingAPauseKeepsTheSameRecording() {
        var s = session()
        let id = s.clientId
        let startedAt = s.startedAt
        s.start(at: 0)
        s.addBookmark(at: 5, label: "before")
        s.pause(at: 10)
        s.resumeFromPause(at: 90)
        s.addBookmark(at: 100, label: "after")

        // Same recording, so: same clientId (which is the audio file's name on disk), same wall
        // clock start, and the bookmarks from before the pause still there. A resume that started
        // a new recording would show up here as a lost first bookmark.
        XCTAssertEqual(s.clientId, id)
        XCTAssertEqual(s.startedAt, startedAt)
        XCTAssertEqual(s.bookmarks.map(\.label), ["before", "after"])
        XCTAssertEqual(s.bookmarks[1].atMs, 20_000)
    }

    func testBookmarkWhilePausedIsIgnored() {
        var s = session()
        s.start(at: 0)
        s.pause(at: 10)
        s.addBookmark(at: 30, label: "during the pause")
        XCTAssertTrue(s.bookmarks.isEmpty)
    }

    func testFinishWhilePausedFreezesTheCapturedLength() {
        var s = session()
        s.start(at: 0)
        s.pause(at: 25)
        s.finish(at: 4_000)
        // Stopped from the paused screen, an hour later. The recording is 25 seconds long.
        XCTAssertEqual(s.state, .finished)
        XCTAssertEqual(s.durationSeconds, 25)
    }

    func testPauseIsNotEndedByTheInterruptionRecoveryPath() {
        var s = session()
        s.start(at: 0)
        s.pause(at: 10)
        // `resume(at:)` is what fires on every foregrounding and on `.ended`. It must not end a
        // pause the user asked for — otherwise walking to the lectern and back resumes a recording
        // the user deliberately stopped.
        s.resume(at: 60)
        XCTAssertEqual(s.state, .paused)
        XCTAssertEqual(s.elapsed(at: 60), 10, accuracy: 0.001)
    }

    func testResumeFromPauseDoesNotEndAnInterruption() {
        var s = session()
        s.start(at: 0)
        s.interrupt(at: 10)
        // The mirror of the above: pressing Resume must not claim the microphone back from a call
        // that still owns it. Only the interruption path may end an interruption.
        s.resumeFromPause(at: 60)
        XCTAssertEqual(s.state, .interrupted)
    }

    func testInterruptWhilePausedHandsOverWithoutASecondBoundary() {
        var s = session()
        s.start(at: 0)
        s.pause(at: 10)
        s.interruptWhilePaused()
        XCTAssertEqual(s.state, .interrupted)
        // One gap, one boundary. The audio missing from 10 s onward is one stretch, however many
        // reasons it had, and a second boundary at the same offset would claim two.
        XCTAssertEqual(s.segmentBoundariesMs, [10_000])
        // And no time was banked by the handover.
        XCTAssertEqual(s.elapsed(at: 500), 10, accuracy: 0.001)
        // Now the system's own recovery can finish the job.
        s.resume(at: 500)
        XCTAssertEqual(s.state, .recording)
        XCTAssertEqual(s.elapsed(at: 510), 20, accuracy: 0.001)
    }

    func testInterruptWhilePausedIgnoresEverythingElse() {
        var s = session()
        s.start(at: 0)
        s.interruptWhilePaused()
        XCTAssertEqual(s.state, .recording)
        XCTAssertTrue(s.segmentBoundariesMs.isEmpty)
    }

    func testPauseIsIgnoredUnlessRecording() {
        var s = session()
        s.pause(at: 10)                 // idle
        XCTAssertEqual(s.state, .idle)
        s.start(at: 20)
        s.interrupt(at: 30)
        s.pause(at: 40)                 // interrupted
        XCTAssertEqual(s.state, .interrupted)
        s.resume(at: 50)
        s.pause(at: 60)
        s.pause(at: 70)                 // already paused
        XCTAssertEqual(s.state, .paused)
        // One boundary for the call, one for the pause. The ignored calls added none.
        XCTAssertEqual(s.segmentBoundariesMs, [10_000, 20_000])
    }

    // MARK: - A discard the user asked for, and confirmed

    /// The three states a lecture can be in when somebody decides to throw it away, and all three
    /// have to work.
    ///
    /// Written as one test over the three rather than three near-identical ones because the thing
    /// being asserted is that they do not differ. The interrupted case is the one that would be
    /// missed by a `guard state == .recording`, and it is arguably the likeliest moment to want
    /// this — "that call ruined it, start again" is a real thought.
    func testDiscardWorksFromRecordingPausedAndInterrupted() {
        let reachThe: [(state: RecordingSession.State, prepare: (inout RecordingSession) -> Void)] = [
            (.recording, { _ in }),
            (.paused, { $0.pause(at: 30) }),
            (.interrupted, { $0.interrupt(at: 30) }),
        ]

        for (expected, prepare) in reachThe {
            var s = session()
            s.start(at: 0)
            prepare(&s)
            // The fixture is what it claims to be. Without this the loop would still pass if
            // `pause` and `interrupt` had quietly stopped working.
            XCTAssertEqual(s.state, expected)

            s.discard(at: 60)
            XCTAssertEqual(s.state, .discarded, "discarding from \(expected)")
            XCTAssertFalse(s.isLive, "discarding from \(expected)")
        }
    }

    /// **The guarantee the whole feature rests on.** `CaptureCoordinator.finish` is the only thing
    /// in the app that writes a queue entry, and it is handed a session by `recorder.stop()`. A
    /// discarded session that could still be finished would mean a Stop arriving afterwards — a
    /// queued tap, a shortcut, a call site written next year — could enqueue a capture whose audio
    /// has already been deleted, and the user would find a lecture they destroyed sitting in
    /// "Waiting to upload" failing to upload for ever.
    func testADiscardedRecordingCanNeverBeFinished() {
        var s = session()
        s.start(at: 0)
        s.discard(at: 60)

        s.finish(at: 120)

        XCTAssertEqual(s.state, .discarded)
    }

    /// Nor resumed, paused, restarted or bookmarked. A discard is the end of this session's life.
    func testADiscardedRecordingAcceptsNothingElse() {
        var s = session()
        s.start(at: 0)
        s.discard(at: 60)

        s.resume(at: 70)                // the interruption recovery path, which fires on every foregrounding
        s.resumeFromPause(at: 70)
        s.pause(at: 70)
        s.interrupt(at: 70)
        s.interruptWhilePaused()
        s.start(at: 70)
        s.addBookmark(at: 70, label: "after the discard")
        s.discard(at: 70)

        XCTAssertEqual(s.state, .discarded)
        XCTAssertTrue(s.bookmarks.isEmpty)
        XCTAssertTrue(s.segmentBoundariesMs.isEmpty)
    }

    /// Nothing to discard means nothing happens. A tap on a screen that is already going away, or
    /// a discard after a Stop, must not quietly change a finished recording's state — the library's
    /// own delete is the right door for one of those.
    func testDiscardIsIgnoredWhenThereIsNoLiveRecording() {
        var idle = session()
        idle.discard(at: 10)
        XCTAssertEqual(idle.state, .idle)

        var stopped = session()
        stopped.start(at: 0)
        stopped.finish(at: 90)
        stopped.discard(at: 100)
        XCTAssertEqual(stopped.state, .finished)
        XCTAssertEqual(stopped.durationSeconds, 90)
    }

    /// The number the confirmation quoted back to the user is the number the session keeps.
    ///
    /// Banked the way `finish` banks it, so the pause is still excluded: a discard confirmed as
    /// "47 minutes" must not be recorded as the ninety the wall clock saw.
    func testDiscardBanksTheCapturedLengthTheSameWayStopDoes() {
        var s = session()
        s.start(at: 0)
        s.pause(at: 600)            // ten minutes captured
        s.resumeFromPause(at: 3_000)   // forty minutes paused
        s.discard(at: 3_600)        // ten more captured

        XCTAssertEqual(s.durationSeconds, 1_200)
        XCTAssertEqual(s.elapsed(at: 99_999), 1_200, accuracy: 0.001)
    }

    /// A discard is not a gap in a recording, so it records no segment boundary. The pause before
    /// it is a gap and keeps its own — which is what makes this discriminating rather than a test
    /// of an empty array.
    func testDiscardAddsNoSegmentBoundaryOfItsOwn() {
        var s = session()
        s.start(at: 0)
        s.pause(at: 10)
        s.resumeFromPause(at: 100)
        s.discard(at: 120)
        XCTAssertEqual(s.segmentBoundariesMs, [10_000])
    }

    func testALiveRecordingIsOneNewRecordingMustNotReplace() {
        var s = session()
        XCTAssertFalse(s.isLive)            // idle
        s.start(at: 0)
        XCTAssertTrue(s.isLive)
        s.pause(at: 10)
        XCTAssertTrue(s.isLive)             // the case a `state == .recording` check would miss
        s.resumeFromPause(at: 20)
        s.interrupt(at: 30)
        XCTAssertTrue(s.isLive)
        s.finish(at: 40)
        XCTAssertFalse(s.isLive)
    }
}
