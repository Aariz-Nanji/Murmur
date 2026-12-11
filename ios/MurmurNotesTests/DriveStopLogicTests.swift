import XCTest

/// "Stop export". `DriveStopLogic.swift` is compiled straight into this bundle (no host app).
@MainActor
final class DriveStopLogicTests: XCTestCase {

    private typealias Snap = DriveStopLogic.Snapshot

    /// The bug: Stop was offered only for pending, preparing and running, so a run paused for a
    /// reconnect, which still holds the one bulk slot, could not be stopped.
    func testEveryStatusThatHoldsTheRunCanBeStopped() {
        for status in ["pending", "preparing", "running", "paused_reconnect"] {
            XCTAssertTrue(DriveStopLogic.isCancellable(status: status, isActive: true), status)
        }
        for status in ["finished", "failed", "cancelled"] {
            XCTAssertFalse(DriveStopLogic.isCancellable(status: status, isActive: false), status)
        }
        XCTAssertTrue(DriveStopLogic.isCancellable(status: "something_new", isActive: true))
        XCTAssertFalse(DriveStopLogic.isCancellable(status: "something_new", isActive: false))
    }

    func testSettlement() {
        XCTAssertEqual(DriveStopLogic.settlement(of: Snap(status: "cancelled", isActive: false, running: 0)), .stopped)
        XCTAssertEqual(DriveStopLogic.settlement(of: Snap(status: "cancelled", isActive: false, running: 2)), .stillWriting(2))
        XCTAssertEqual(DriveStopLogic.settlement(of: Snap(status: "finished", isActive: false, running: 0)), .endedFirst)
        XCTAssertEqual(DriveStopLogic.settlement(of: Snap(status: "running", isActive: true, running: 1)), .notStopped)
    }

    /// The bug: the sheet showed the cancel's own answer, which can still list an item being
    /// written; the server records that item as done afterwards.
    func testReconcileReadsUntilNothingIsBeingWritten() async throws {
        var reads = [Snap(status: "cancelled", isActive: false, running: 1),
                     Snap(status: "cancelled", isActive: false, running: 0)]
        var waits = 0
        let result = try await DriveStopLogic.reconcile(
            first: Snap(status: "cancelled", isActive: false, running: 1),
            snapshot: { $0 }, maxReads: 5,
            read: { reads.removeFirst() },
            wait: { waits += 1 }
        )
        XCTAssertEqual(result.settlement, .stopped)
        XCTAssertEqual(waits, 2)
        XCTAssertTrue(reads.isEmpty)
    }

    func testReconcileStopsAfterItsBudgetAndSaysSomethingMayStillArrive() async throws {
        var count = 0
        let result = try await DriveStopLogic.reconcile(
            first: Snap(status: "cancelled", isActive: false, running: 1),
            snapshot: { $0 }, maxReads: 3,
            read: { count += 1; return Snap(status: "cancelled", isActive: false, running: 1) },
            wait: {}
        )
        XCTAssertEqual(count, 3)
        XCTAssertEqual(result.settlement, .stillWriting(1))
        XCTAssertEqual(DriveStopLogic.line(for: result.settlement),
                       "Stopped. 1 lecture was being written when you stopped and may still appear in Drive.")
    }

    /// Merge review, item 2. The phone signs out while a stop is settling. The read in flight
    /// comes back; no further read is sent and there is no result to publish.
    @MainActor
    func testReconcileAbandonsWhenTheAccountChangesDuringARead() async {
        let log = CaptureMutations()
        let fence = AccountFence(log: log)
        var reads = 0
        do {
            _ = try await DriveStopLogic.reconcile(
                first: Snap(status: "cancelled", isActive: false, running: 1),
                snapshot: { $0 }, maxReads: 5,
                holds: { fence.holds },
                read: {
                    reads += 1
                    log.accountChanged()   // `Enrolment.signOut()` while this read was away
                    return Snap(status: "cancelled", isActive: false, running: 0)
                },
                wait: {}
            )
            XCTFail("a result came back for the previous enrolment")
        } catch {
            XCTAssertTrue(error is DriveStopLogic.Abandoned)
        }
        XCTAssertEqual(reads, 1, "no request after the account changed")
    }

    /// The account changes during the wait between reads: the next read is never sent.
    @MainActor
    func testReconcileSendsNoReadAfterTheAccountChangedDuringAWait() async {
        let log = CaptureMutations()
        let fence = AccountFence(log: log)
        do {
            _ = try await DriveStopLogic.reconcile(
                first: Snap(status: "cancelled", isActive: false, running: 1),
                snapshot: { $0 }, maxReads: 5,
                holds: { fence.holds },
                read: { XCTFail("read sent under the next enrolment"); return Snap(status: "", isActive: false, running: 0) },
                wait: { log.accountChanged() }
            )
            XCTFail("a result came back for the previous enrolment")
        } catch {
            XCTAssertTrue(error is DriveStopLogic.Abandoned)
        }
    }

    /// Already settled, but the account changed while the cancel itself was away: no result.
    @MainActor
    func testReconcileAbandonsBeforeItStartsWhenTheFenceIsDown() async {
        let log = CaptureMutations()
        let fence = AccountFence(log: log)
        log.accountChanged()
        do {
            _ = try await DriveStopLogic.reconcile(
                first: Snap(status: "cancelled", isActive: false, running: 0),
                snapshot: { $0 }, maxReads: 5,
                holds: { fence.holds },
                read: { Snap(status: "", isActive: false, running: 0) }, wait: {}
            )
            XCTFail("a result came back for the previous enrolment")
        } catch {
            XCTAssertTrue(error is DriveStopLogic.Abandoned)
        }
    }

    func testReconcileDoesNotReadWhenAlreadySettled() async throws {
        let result = try await DriveStopLogic.reconcile(
            first: Snap(status: "cancelled", isActive: false, running: 0),
            snapshot: { $0 }, maxReads: 3,
            read: { XCTFail("no read needed"); return Snap(status: "", isActive: false, running: 0) },
            wait: {}
        )
        XCTAssertEqual(result.settlement, .stopped)
    }

    func testCancelledWaitEndsQuietlyWithWhatIsKnown() async throws {
        struct Stop: Error {}
        let result = try await DriveStopLogic.reconcile(
            first: Snap(status: "cancelled", isActive: false, running: 1),
            snapshot: { $0 }, maxReads: 3,
            read: { XCTFail("no read after a cancelled wait"); return Snap(status: "", isActive: false, running: 0) },
            wait: { throw Stop() }
        )
        XCTAssertEqual(result.settlement, .stillWriting(1))
    }

    /// A poll that left before the cancel must not bring the run back to "running" on screen.
    func testStaleActiveSummaryIsRefusedOnceStoppedHere() {
        XCTAssertFalse(DriveStopLogic.accepts(incomingIsActive: true, stoppedHere: true))
        XCTAssertTrue(DriveStopLogic.accepts(incomingIsActive: false, stoppedHere: true))
        XCTAssertTrue(DriveStopLogic.accepts(incomingIsActive: true, stoppedHere: false))
    }

    /// The bug: any recorded outcome refused later active polls, so a Stop that failed or didn't
    /// take froze the progress while the run kept going.
    func testOnlyAConfirmedCancelSuppressesActivePolls() {
        XCTAssertTrue(DriveStopLogic.suppressesActivePolls(isStopping: true, outcome: nil))
        XCTAssertTrue(DriveStopLogic.suppressesActivePolls(isStopping: false, outcome: .stopped))
        XCTAssertTrue(DriveStopLogic.suppressesActivePolls(isStopping: false, outcome: .stillWriting(1)))
        XCTAssertFalse(DriveStopLogic.suppressesActivePolls(isStopping: false, outcome: .notStopped))
        XCTAssertFalse(DriveStopLogic.suppressesActivePolls(isStopping: false, outcome: .endedFirst))
        XCTAssertFalse(DriveStopLogic.suppressesActivePolls(isStopping: false, outcome: nil))
    }

    /// A failed Stop: the cancel request threw while the run was still running. The next poll,
    /// still active, must be shown.
    func testAFailedStopLetsTheNextActivePollThrough() {
        let lastKnown = Snap(status: "running", isActive: true, running: 1)
        let outcome = DriveStopLogic.settlement(of: lastKnown)
        XCTAssertEqual(outcome, .notStopped)
        let suppress = DriveStopLogic.suppressesActivePolls(isStopping: false, outcome: outcome)
        XCTAssertTrue(DriveStopLogic.accepts(incomingIsActive: true, stoppedHere: suppress))
    }

    /// The server skips a lecture with no notes while it is transcribing, syncing or generating,
    /// even when a transcript exists (backend run.ts, NOTES_IN_PROGRESS).
    func testTranscriptOnlyExportWaitsWhileTheLectureIsInProgress() {
        for status in ["transcribing", "syncing", "generating"] {
            XCTAssertFalse(LectureExportRule.canExport(hasNotes: false, hasTranscript: true, status: status), status)
            XCTAssertTrue(LectureExportRule.canExport(hasNotes: true, hasTranscript: true, status: status), status)
        }
        XCTAssertTrue(LectureExportRule.canExport(hasNotes: false, hasTranscript: true, status: "transcript_only"))
        XCTAssertTrue(LectureExportRule.canExport(hasNotes: false, hasTranscript: true, status: "failed"))
        XCTAssertFalse(LectureExportRule.canExport(hasNotes: false, hasTranscript: false, status: "ready"))
    }
}
