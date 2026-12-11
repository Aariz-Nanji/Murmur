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
}
