import XCTest

/// The Search screen's modes and result actions. `SearchFlow.swift` and `DetailSearchLogic.swift`
/// are compiled straight into this bundle (no host app).
final class SearchFlowTests: XCTestCase {

    /// The bug: choosing a folder result cleared the query, and an empty query with a folder
    /// chosen fell back to the generic entry page instead of showing that folder's lectures.
    func testAFolderWithNothingTypedShowsItsLectures() {
        XCTAssertEqual(SearchFlow.mode(settledQuery: "", hasScope: true), .folderContents)
        XCTAssertEqual(SearchFlow.mode(settledQuery: "", hasScope: false), .entry)
        XCTAssertEqual(SearchFlow.mode(settledQuery: "e", hasScope: true), .folderContents)
        XCTAssertEqual(SearchFlow.mode(settledQuery: "ei", hasScope: true), .results)
        XCTAssertEqual(SearchFlow.mode(settledQuery: "ei", hasScope: false), .results)
    }

    /// The bug: recents were saved by a tap gesture on lecture rows only, so a folder hit, or a
    /// lecture opened with VoiceOver, saved nothing.
    func testAFolderHitSavesTheSearchAndScopes() {
        let outcome = SearchFlow.activate(.folder(id: "f1"), settledQuery: "math", recents: ["bio"])
        XCTAssertEqual(outcome.recents, ["math", "bio"])
        XCTAssertEqual(outcome.scopeFolderId, "f1")
        XCTAssertEqual(outcome.query, "")
        XCTAssertNil(outcome.openLectureId)
    }

    func testALectureHitSavesTheSearchAndOpensWithIt() {
        let outcome = SearchFlow.activate(.lecture(id: "c9"), settledQuery: "eigen", recents: [])
        XCTAssertEqual(outcome.recents, ["eigen"])
        XCTAssertEqual(outcome.openLectureId, "c9")
        XCTAssertEqual(outcome.openQuery, "eigen")
        XCTAssertNil(outcome.scopeFolderId)
        XCTAssertNil(outcome.query)
    }

    func testRecentsKeepThreeWithoutRepeats() {
        XCTAssertEqual(SearchFlow.remembering("Eigen", in: ["a1", "eigen", "b2", "c3"]), ["Eigen", "a1", "b2"])
        XCTAssertEqual(SearchFlow.remembering(" x ", in: ["a1"]), ["a1"], "one character is not saved")
    }

    // MARK: - The library snapshot Search looks through

    private struct Row: Identifiable, Equatable { let id: String; var title = "" }

    private func edit(_ row: Row, _ mutation: CaptureMutation) -> Row {
        if case .renamed(_, let title) = mutation { return Row(id: row.id, title: title) }
        return row
    }

    @MainActor
    private func pool(
        _ snapshot: SearchSnapshot<Row>, fallback: [Row], reflecting: CaptureMutations.Cursor? = nil,
        log: CaptureMutations = CaptureMutations()
    ) -> [Row] {
        snapshot.pool(fallback: fallback, reflecting: reflecting, log: log, edit: edit)
    }

    /// Two refetches overlap: the older answer arrives last and must not replace the newer.
    func testAnOlderFetchCannotPublishOverANewerOne() {
        var snapshot = SearchSnapshot<Row>()
        let older = snapshot.beginFetch()
        let newer = snapshot.beginFetch()
        XCTAssertEqual(snapshot.publish([Row(id: "a", title: "Renamed")], for: newer), .taken)
        XCTAssertEqual(snapshot.publish([Row(id: "a", title: "Old")], for: older), .superseded)
        XCTAssertEqual(snapshot.publish(nil, for: older), .superseded)
        XCTAssertEqual(snapshot.rows, [Row(id: "a", title: "Renamed")])
    }

    /// The whole library is loaded; the next refetch fails. The Library's rows (one folder, an
    /// older title) are only the fallback and never replace it.
    @MainActor
    func testAFailedRefetchKeepsTheLastWholeLibrary() {
        var snapshot = SearchSnapshot<Row>()
        let whole = [Row(id: "a", title: "Renamed"), Row(id: "b"), Row(id: "c")]
        XCTAssertEqual(snapshot.publish(whole, for: snapshot.beginFetch()), .taken)

        XCTAssertEqual(snapshot.publish(nil, for: snapshot.beginFetch()), .failed)

        XCTAssertEqual(pool(snapshot, fallback: [Row(id: "a", title: "Old")], reflecting: nil), whole)
    }

    /// Before any fetch has succeeded, a failure leaves the fallback in use, and says it failed.
    @MainActor
    func testAFailedFirstFetchLeavesTheFallback() {
        var snapshot = SearchSnapshot<Row>()
        XCTAssertEqual(snapshot.publish(nil, for: snapshot.beginFetch()), .failed)
        XCTAssertNil(snapshot.rows)
        XCTAssertEqual(pool(snapshot, fallback: [Row(id: "a")]), [Row(id: "a")])
    }

    /// An event arrives while a fetch is running. No second fetch starts; the running one's
    /// answer was asked before the change, so it is not taken and asks again. Several events
    /// during one fetch are one more fetch.
    func testAnAnswerAskedBeforeAChangeIsAskedForAgain() {
        var snapshot = SearchSnapshot<Row>()
        let running = snapshot.invalidate()
        XCTAssertNotNil(running, "nothing in flight: the caller fetches")
        XCTAssertNil(snapshot.invalidate(), "one in flight: it will ask again itself")
        XCTAssertNil(snapshot.invalidate())

        XCTAssertEqual(snapshot.publish([Row(id: "a", title: "Old")], for: running!), .outdated)
        XCTAssertNil(snapshot.rows)

        let again = snapshot.beginFetch()
        XCTAssertNil(snapshot.invalidate(), "the second round is in flight")
        XCTAssertEqual(snapshot.publish([Row(id: "a", title: "Mid")], for: again), .outdated)
        let last = snapshot.beginFetch()
        XCTAssertEqual(snapshot.publish([Row(id: "a", title: "New")], for: last), .taken)
        XCTAssertEqual(snapshot.rows, [Row(id: "a", title: "New")])
        XCTAssertNotNil(snapshot.invalidate(), "nothing in flight again")
    }

    /// Final review, item 1. A change arrives during a fetch and is told the running fetch will
    /// ask again; the running fetch then fails. It must still ask again, once. If that attempt
    /// fails too, nothing changed while it ran, so it stops, with the last good rows.
    func testAFetchThatFailsStillOwesTheRefreshQueuedBehindIt() {
        var snapshot = SearchSnapshot<Row>()
        let good = [Row(id: "a", title: "Good")]
        snapshot.publish(good, for: snapshot.beginFetch())

        let running = snapshot.invalidate()!
        XCTAssertNil(snapshot.invalidate(), "queued behind the running fetch")
        XCTAssertEqual(snapshot.publish(nil, for: running), .outdated)
        XCTAssertEqual(snapshot.rows, good)

        let retry = snapshot.beginFetch()
        XCTAssertEqual(snapshot.publish(nil, for: retry), .failed)
        XCTAssertEqual(snapshot.rows, good)
        XCTAssertNotNil(snapshot.invalidate(), "the failed retry is over; the next change fetches")
    }

    /// The same queue, when the retry succeeds.
    func testTheRetryForAQueuedChangeIsTakenWhenItSucceeds() {
        var snapshot = SearchSnapshot<Row>()
        let running = snapshot.invalidate()!
        XCTAssertNil(snapshot.invalidate())
        XCTAssertEqual(snapshot.publish(nil, for: running), .outdated)
        XCTAssertEqual(snapshot.publish([Row(id: "a")], for: snapshot.beginFetch()), .taken)
    }

    /// A fetch that fails is over: the next change starts a new one instead of waiting on it.
    func testAFailedFetchDoesNotBlockTheNextOne() {
        var snapshot = SearchSnapshot<Row>()
        let first = snapshot.invalidate()!
        XCTAssertEqual(snapshot.publish(nil, for: first), .failed)
        XCTAssertNotNil(snapshot.invalidate())
    }

    /// A lecture deleted from its detail screen while a fetch is running: gone from the rows at
    /// once, and the running fetch's answer, which still lists it, is not taken.
    @MainActor
    func testAConfirmedDeletionIsNotBroughtBackByAnAnswerAskedBeforeIt() {
        let log = CaptureMutations()
        var snapshot = SearchSnapshot<Row>()
        snapshot.catchUp(with: log, edit: edit)
        snapshot.publish([Row(id: "a"), Row(id: "b")], for: snapshot.beginFetch())
        let beforeDelete = snapshot.beginFetch()

        log.post(.removed(captureId: "a"))
        snapshot.catchUp(with: log, edit: edit)

        XCTAssertEqual(snapshot.rows, [Row(id: "b")])
        XCTAssertEqual(snapshot.publish([Row(id: "a"), Row(id: "b")], for: beforeDelete), .outdated)
        XCTAssertEqual(snapshot.rows, [Row(id: "b")])
    }

    /// A rename confirmed on the lecture screen rewrites the snapshot at once, so it holds when
    /// the refetch that follows fails. Applied once: catching up again changes nothing.
    @MainActor
    func testAConfirmedRenameSurvivesAFailedRefetch() {
        let log = CaptureMutations()
        var snapshot = SearchSnapshot<Row>()
        snapshot.catchUp(with: log, edit: edit)
        snapshot.publish([Row(id: "a", title: "Old"), Row(id: "b")], for: snapshot.beginFetch())

        log.post(.renamed(captureId: "a", title: "New"))
        snapshot.catchUp(with: log, edit: edit)
        XCTAssertEqual(snapshot.publish(nil, for: snapshot.invalidate()!), .failed)
        XCTAssertEqual(snapshot.rows, [Row(id: "a", title: "New"), Row(id: "b")])

        let ticket = snapshot.beginFetch()
        snapshot.catchUp(with: log, edit: edit)
        XCTAssertEqual(snapshot.publish([Row(id: "a", title: "Server")], for: ticket), .taken,
                       "nothing new in the log: the fetch is not outdated")
    }

    /// Final review, item 4. No fetch here has succeeded, so the pool is the Library's rows. A
    /// move, rename and delete the Library's rows do not reflect yet are applied on the way
    /// out, in order.
    @MainActor
    func testTheFallbackHasEveryUnreflectedMutationApplied() {
        let log = CaptureMutations()
        var snapshot = SearchSnapshot<Row>()
        snapshot.catchUp(with: log, edit: edit)
        let library = [Row(id: "a", title: "Old"), Row(id: "b"), Row(id: "c")]
        let reflecting = log.end

        log.post(.renamed(captureId: "a", title: "Mid"))
        log.post(.removed(captureId: "b"))
        log.post(.renamed(captureId: "a", title: "New"))
        snapshot.catchUp(with: log, edit: edit)
        XCTAssertEqual(snapshot.publish(nil, for: snapshot.invalidate()!), .failed)

        XCTAssertEqual(
            pool(snapshot, fallback: library, reflecting: reflecting, log: log),
            [Row(id: "a", title: "New"), Row(id: "c")]
        )
    }

    /// The same for a Search opened after the changes, while the Library still shows rows from
    /// before them: what matters is what the Library's rows reflect, not when Search began.
    @MainActor
    func testTheFallbackIsCorrectedForChangesFromBeforeSearchOpened() {
        let log = CaptureMutations()
        let reflecting = log.end
        log.post(.removed(captureId: "a"))
        log.post(.renamed(captureId: "b", title: "New"))

        var snapshot = SearchSnapshot<Row>()
        snapshot.catchUp(with: log, edit: edit)

        XCTAssertEqual(
            pool(snapshot, fallback: [Row(id: "a"), Row(id: "b", title: "Old")], reflecting: reflecting, log: log),
            [Row(id: "b", title: "New")]
        )
    }

    /// Once the Library has shown rows that reflect a mutation, it is not applied over them
    /// again: a newer title in the Library's rows is not replaced by the older logged one.
    @MainActor
    func testAMutationTheFallbackAlreadyReflectsIsNotAppliedAgain() {
        let log = CaptureMutations()
        log.post(.renamed(captureId: "a", title: "Logged"))
        let snapshot = SearchSnapshot<Row>()

        XCTAssertEqual(
            pool(snapshot, fallback: [Row(id: "a", title: "Newer")], reflecting: log.end, log: log),
            [Row(id: "a", title: "Newer")]
        )
    }

    /// The Library's rows are further behind than the log reaches: what they miss is unknown,
    /// so they are not searched.
    @MainActor
    func testAFallbackOlderThanTheLogReachesIsNotUsed() {
        let log = CaptureMutations()
        for n in 0...CaptureMutations.capacity { log.post(.removed(captureId: "x\(n)")) }
        let snapshot = SearchSnapshot<Row>()

        XCTAssertEqual(pool(snapshot, fallback: [Row(id: "a")], reflecting: log.at(0), log: log), [])
        XCTAssertEqual(pool(snapshot, fallback: [Row(id: "a")], reflecting: log.at(1), log: log), [Row(id: "a")])
    }

    /// Search's own rows fall behind the log's bound: forgotten, and fetched again. An answer
    /// already on its way is outdated.
    @MainActor
    func testRowsBehindTheLogsBoundAreForgottenAndFetchedAgain() {
        let log = CaptureMutations()
        var snapshot = SearchSnapshot<Row>()
        snapshot.catchUp(with: log, edit: edit)
        snapshot.publish([Row(id: "a")], for: snapshot.beginFetch())
        let inFlight = snapshot.beginFetch()

        for n in 0...CaptureMutations.capacity { log.post(.removed(captureId: "x\(n)")) }
        snapshot.catchUp(with: log, edit: edit)

        XCTAssertNil(snapshot.rows)
        XCTAssertEqual(snapshot.publish([Row(id: "a")], for: inFlight), .outdated)
        XCTAssertEqual(snapshot.publish([Row(id: "a")], for: snapshot.beginFetch()), .taken)
    }

    /// A Search opened late starts at the log's end: nothing replayed, nothing expired.
    @MainActor
    func testALateSearchStartsAtTheEndOfTheLog() {
        let log = CaptureMutations()
        for n in 0..<1_000 { log.post(.removed(captureId: "old\(n)")) }

        var snapshot = SearchSnapshot<Row>()
        snapshot.catchUp(with: log, edit: edit)
        let ticket = snapshot.beginFetch()
        snapshot.catchUp(with: log, edit: edit)
        XCTAssertEqual(snapshot.publish([Row(id: "a")], for: ticket), .taken)
    }

    /// Follow-up, item 1. Search has the whole library. A delete begun in the Library before
    /// Search opened is confirmed now; the Library deliberately reloads no rows for it and no
    /// `SyncActivity` event follows, so nothing calls `catchUp`. The pool, which is what the
    /// results and a result's activation both read, must not offer the lecture all the same.
    @MainActor
    func testALoadedSnapshotNeverOffersALoggedDeletionItHasNotFoldedIn() {
        let log = CaptureMutations()
        var snapshot = SearchSnapshot<Row>()
        snapshot.catchUp(with: log, edit: edit)
        snapshot.publish([Row(id: "a"), Row(id: "b", title: "Old")], for: snapshot.beginFetch())

        log.post(.removed(captureId: "a"))
        log.post(.renamed(captureId: "b", title: "New"))

        XCTAssertEqual(pool(snapshot, fallback: [], log: log), [Row(id: "b", title: "New")])

        // Folding them in later changes nothing the pool shows, and applies nothing twice.
        snapshot.catchUp(with: log, edit: edit)
        XCTAssertEqual(snapshot.rows, [Row(id: "b", title: "New")])
        XCTAssertEqual(pool(snapshot, fallback: [], log: log), [Row(id: "b", title: "New")])
    }

    /// A loaded snapshot that has fallen behind the log's bound without catching up: its rows
    /// are of unknown age and are not searched; the Library's rows are, if they are in reach.
    @MainActor
    func testRowsBehindTheLogsBoundAreNotServedEvenBeforeCatchUp() {
        let log = CaptureMutations()
        var snapshot = SearchSnapshot<Row>()
        snapshot.catchUp(with: log, edit: edit)
        snapshot.publish([Row(id: "a"), Row(id: "b")], for: snapshot.beginFetch())
        let stale = log.end
        log.post(.removed(captureId: "a"))
        for n in 0..<CaptureMutations.capacity { log.post(.removed(captureId: "x\(n)")) }

        XCTAssertEqual(pool(snapshot, fallback: [Row(id: "b")], reflecting: log.end, log: log), [Row(id: "b")])
        XCTAssertEqual(pool(snapshot, fallback: [Row(id: "a"), Row(id: "b")], reflecting: stale, log: log), [])
    }

    // MARK: - The account boundary

    /// Follow-up, item 2. Search is level with the log when the phone signs out. Its rows and
    /// the Library's rows are the previous account's: neither is served, before or after
    /// `catchUp`, and the rows are forgotten. A fetch from before is not taken.
    @MainActor
    func testNothingFromBeforeAnAccountChangeIsServed() {
        let log = CaptureMutations()
        var snapshot = SearchSnapshot<Row>()
        snapshot.catchUp(with: log, edit: edit)
        snapshot.publish([Row(id: "a")], for: snapshot.beginFetch())
        let libraryReflects = log.end
        let inFlight = snapshot.beginFetch()

        log.accountChanged()

        XCTAssertEqual(pool(snapshot, fallback: [Row(id: "a")], reflecting: libraryReflects, log: log), [])
        snapshot.catchUp(with: log, edit: edit)
        XCTAssertNil(snapshot.rows)
        XCTAssertEqual(snapshot.publish([Row(id: "a")], for: inFlight), .outdated)
        XCTAssertEqual(pool(snapshot, fallback: [Row(id: "a")], reflecting: libraryReflects, log: log), [])
    }
}
