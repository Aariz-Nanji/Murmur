import XCTest
@testable import MurmurKit

/// What can and cannot be tested here, said up front, because the honest answer shapes the file.
///
/// The bug these tests are about was a `SIGABRT` inside `UICollectionView`: swipe a recording,
/// tap Delete, and one user action changed the list's rows twice while the row-removal animation
/// was still running, so the item count UIKit had computed no longer matched the data source.
///
/// **That abort is not reachable from a unit test, and nothing below claims to reproduce it.**
/// It needs a real `UICollectionView` mid-animation, which needs UIKit, a run loop and a host
/// application; the two runners this suite has compile a plain macOS binary against `MurmurKit`
/// and neither can link UIKit at all. A test that "passed" by not crashing would pass equally
/// well with the bug present, which is worse than no test.
///
/// What *is* testable is the decision underneath it — how many times one user action is allowed
/// to change the rows — because that decision was moved out of the view and into `LibraryAction`
/// and `LibraryContents` precisely so it could be. `testNoActionChangesTheRowsTwice` is the
/// regression test: the shipped code answered "twice" for a delete, and that combination of
/// answers is what this refuses. The rest pin down the value type the screen now assigns through.
final class LibraryContentsTests: XCTestCase {

    // MARK: - The decision that crashed

    /// The regression test.
    ///
    /// `delete` used to remove the row locally **and** publish `.capturesChanged`, which this
    /// screen is the only subscriber to — so it was telling itself to throw the list away and
    /// fetch it again. Expressed in this table that is `rewritesRowsOnTheSpot == true` alongside
    /// `refresh.rows == true`, and it is the pair that aborts the process.
    ///
    /// Written over `allCases` rather than over `.deleteCapture`, because the point is not that
    /// today's delete is fixed — it is that the next action added to this screen cannot be
    /// written the way delete was without this failing.
    func testNoActionChangesTheRowsTwice() {
        for action in LibraryAction.allCases {
            XCTAssertFalse(
                action.rewritesRowsOnTheSpot && action.refresh.rows,
                """
                \(action) puts the rows right on the spot and also asks for them to be re-read. \
                That is two changes to the rows for one user action, and UICollectionView aborts \
                the process when the second lands during the first one's animation.
                """
            )
        }
    }

    /// The other half, and the reason the fix could not simply be "stop doing the second one".
    /// An action that neither puts the rows right nor re-reads them leaves the screen showing
    /// something that is no longer true.
    func testEveryActionLeavesTheRowsRight() {
        for action in LibraryAction.allCases {
            XCTAssertTrue(
                action.rewritesRowsOnTheSpot || action.refresh.rows,
                "\(action) neither updates the rows nor re-reads them, so the list goes stale."
            )
        }
    }

    /// The constraint that makes the fix non-trivial: deleting a recording changes a folder's
    /// `captureCount`, and the phone cannot derive that count because the capture list is paged
    /// and the count is not. Dropping the reload without putting something in its place would
    /// have traded a crash for a folder menu reading "Week 3 (7)" over six recordings — quieter,
    /// and worse, because nothing on screen looks wrong enough to report.
    func testEveryActionRefreshesFolderState() {
        for action in LibraryAction.allCases {
            XCTAssertTrue(
                action.refresh.folders,
                "\(action) never re-reads folders, so a folder's count can be left wrong."
            )
        }
    }

    /// Delete is the only action allowed to second-guess the server about what the list holds.
    /// Not a style rule: a local edit is an opinion about server state, and the two can disagree.
    /// It is worth it for delete because a recording the user just confirmed deleting must not
    /// sit there looking alive; nothing else has a reason that good.
    func testOnlyDeleteRewritesRowsWithoutAsking() {
        let local = LibraryAction.allCases.filter(\.rewritesRowsOnTheSpot)
        XCTAssertEqual(local, [.deleteCapture])
    }

    // MARK: - The value the rows are assigned through

    /// The local edit a delete makes. One recording goes, the rest keep their order — an
    /// unrelated row moving would be a change to the rows in its own right.
    func testRemovingACaptureDropsOnlyThatOne() {
        let contents = LibraryContents(captures: [
            summary(id: "a"), summary(id: "b"), summary(id: "c"),
        ])

        let after = contents.removingCapture(id: "b")

        XCTAssertEqual(after.captures.map(\.id), ["a", "c"])
        XCTAssertEqual(after.rowCount, 2)
    }

    /// Removing something the list does not hold gives back an equal value, which is what lets
    /// the screen's `show(_:)` skip the assignment entirely. A delete confirmed twice — two taps
    /// racing, or a row deleted on another device first — must not send `List` through a second
    /// batch update to change nothing.
    func testRemovingACaptureThatIsNotThereChangesNothing() {
        let contents = LibraryContents(captures: [summary(id: "a")])

        XCTAssertEqual(contents.removingCapture(id: "nope"), contents)
    }

    /// A delete leaves the outbox alone. The two halves are held in one value so they can be
    /// *replaced* together, not so that touching one disturbs the other.
    func testRemovingACaptureLeavesTheWaitingRowsAlone() {
        let queued = waitingItem()
        let contents = LibraryContents(waiting: [queued], captures: [summary(id: "a")])

        let after = contents.removingCapture(id: "a")

        XCTAssertEqual(after.waiting.map(\.payload.clientId), [queued.payload.clientId])
        XCTAssertTrue(after.captures.isEmpty)
        XCTAssertFalse(after.isEmpty, "a lecture still waiting to upload is something to show")
    }

    /// The symmetric operation, which exists so that a screen wanting to drop a waiting row on
    /// the spot has a shape that changes the rows once rather than inventing one that does not.
    func testRemovingAWaitingItemDropsOnlyThatOne() {
        let kept = waitingItem()
        let discarded = waitingItem()
        let contents = LibraryContents(waiting: [kept, discarded])

        let after = contents.removingWaiting(clientId: discarded.payload.clientId)

        XCTAssertEqual(after.waiting.map(\.payload.clientId), [kept.payload.clientId])
    }

    /// Equality has to notice a change that adds and removes nothing, because that is what a
    /// capture finishing its notes looks like. `show(_:)` skips equal values, so an equality that
    /// ignored content would leave a row saying "Notes pending" over notes that exist.
    ///
    /// Safe to let through precisely because it is not structural: the row identities are
    /// unchanged, so `List` reconfigures a cell rather than inserting or deleting one, and there
    /// is no item count for UIKit to disagree about.
    func testAStatusChangeIsNotAnEqualValue() {
        let before = LibraryContents(captures: [summary(id: "a", status: "generating")])
        let after = LibraryContents(captures: [summary(id: "a", status: "ready", hasNotes: true)])

        XCTAssertNotEqual(before, after)
    }

    /// The reload that used to change the rows twice on its own, and the reason the fix is not
    /// only about delete. A recording finishing its upload leaves the outbox *and* joins the
    /// list; those were two `@State` arrays written on either side of an `await`, so an ordinary
    /// sync changed the rows in two separate main-actor turns. One value means one assignment.
    func testAnUploadFinishingIsOneNewValue() {
        let queued = waitingItem()
        let before = LibraryContents(waiting: [queued], captures: [summary(id: "a")])

        let after = LibraryContents(waiting: [], captures: [summary(id: "b"), summary(id: "a")])

        XCTAssertNotEqual(before, after)
        XCTAssertEqual(before.rowCount, 2)
        XCTAssertEqual(after.rowCount, 2)
        XCTAssertEqual(after.captures.map(\.id), ["b", "a"])
    }

    /// A reload that found nothing new is an equal value, and therefore no assignment at all.
    /// This is what makes a redundant reload — a background event arriving moments after a local
    /// edit that already agreed with the server — harmless rather than fatal.
    func testAReloadThatFoundNothingNewIsAnEqualValue() {
        let queued = waitingItem()
        let onScreen = LibraryContents(waiting: [queued], captures: [summary(id: "a")])
        let fetched = LibraryContents(waiting: [queued], captures: [summary(id: "a")])

        XCTAssertEqual(onScreen, fetched)
    }

    // MARK: - Fixtures

    /// A fixed date, so two summaries built in the same test are equal for the reasons the test
    /// is about rather than unequal because a clock moved between them.
    private static let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    private func summary(
        id: String, status: String = "ready", hasNotes: Bool = false
    ) -> CaptureSummary {
        CaptureSummary(
            id: id,
            type: .lecture,
            title: "Lecture \(id)",
            startedAt: Self.epoch,
            durationSeconds: 600,
            status: status,
            hasNotes: hasNotes
        )
    }

    private func waitingItem() -> QueuedCapture {
        QueuedCapture(payload: CapturePayload(
            clientId: UUID(),
            type: .lecture,
            title: "Not yet uploaded",
            startedAt: Self.epoch,
            durationSeconds: 300,
            transcript: TranscriptPayload(fullText: "…", segments: [], engine: "parakeet")
        ))
    }
}
