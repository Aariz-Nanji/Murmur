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

    /// Two refetches overlap: the older answer arrives last and must not replace the newer.
    func testAnOlderFetchCannotPublishOverANewerOne() {
        var snapshot = SearchSnapshot<Row>()
        let older = snapshot.beginFetch()
        let newer = snapshot.beginFetch()
        XCTAssertEqual(snapshot.publish([Row(id: "a", title: "Renamed")], for: newer), .taken)
        XCTAssertEqual(snapshot.publish([Row(id: "a", title: "Old")], for: older), .superseded)
        XCTAssertEqual(snapshot.rows, [Row(id: "a", title: "Renamed")])
    }

    /// Follow-up review, finding 2. The whole library is loaded; the next refetch fails. The
    /// Library's rows (one folder, an older title) are only the fallback and never replace it.
    func testAFailedRefetchKeepsTheLastWholeLibrary() {
        var snapshot = SearchSnapshot<Row>()
        let whole = [Row(id: "a", title: "Renamed"), Row(id: "b"), Row(id: "c")]
        XCTAssertEqual(snapshot.publish(whole, for: snapshot.beginFetch()), .taken)

        XCTAssertEqual(snapshot.publish(nil, for: snapshot.beginFetch()), .failed)

        XCTAssertEqual(snapshot.pool(fallback: [Row(id: "a", title: "Old")]), whole)
    }

    /// Before any fetch has succeeded, a failure leaves the fallback in use, and says it failed.
    func testAFailedFirstFetchLeavesTheFallback() {
        var snapshot = SearchSnapshot<Row>()
        XCTAssertEqual(snapshot.publish(nil, for: snapshot.beginFetch()), .failed)
        XCTAssertNil(snapshot.rows)
        XCTAssertEqual(snapshot.pool(fallback: [Row(id: "a")]), [Row(id: "a")])
    }

    /// The ordering window: an event arrives while a fetch is running. No second fetch starts;
    /// the running one's answer was asked before the change, so it is not taken and asks again.
    /// Several events during one fetch are one more fetch.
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

    /// A fetch that fails is over: the next change starts a new one instead of waiting on it.
    func testAFailedFetchDoesNotBlockTheNextOne() {
        var snapshot = SearchSnapshot<Row>()
        let first = snapshot.invalidate()!
        XCTAssertNil(snapshot.invalidate())
        XCTAssertEqual(snapshot.publish(nil, for: first), .failed)
        XCTAssertNotNil(snapshot.invalidate())
    }

    /// A lecture deleted from its detail screen is not offered again: not from the fallback, not
    /// from an answer asked before the delete, not from a later one that still lists it.
    func testAConfirmedDeletionIsNeverOfferedAgain() {
        var snapshot = SearchSnapshot<Row>()
        snapshot.publish([Row(id: "a"), Row(id: "b")], for: snapshot.beginFetch())
        let beforeDelete = snapshot.beginFetch()
        snapshot.apply(.removed(captureId: "a"), edit: edit)
        XCTAssertEqual(snapshot.rows, [Row(id: "b")])
        XCTAssertEqual(snapshot.pool(fallback: [Row(id: "a"), Row(id: "b")]), [Row(id: "b")])
        XCTAssertEqual(snapshot.publish([Row(id: "a"), Row(id: "b")], for: beforeDelete), .outdated)
        XCTAssertEqual(snapshot.publish([Row(id: "a"), Row(id: "b")], for: snapshot.beginFetch()), .taken)
        XCTAssertEqual(snapshot.rows, [Row(id: "b")])
    }

    /// A rename confirmed on the lecture screen rewrites the snapshot at once, so it holds when
    /// the refetch that follows fails.
    @MainActor
    func testAConfirmedRenameSurvivesAFailedRefetch() {
        let log = CaptureMutations()
        var snapshot = SearchSnapshot<Row>()
        snapshot.catchUp(with: log, edit: edit)
        snapshot.publish([Row(id: "a", title: "Old"), Row(id: "b")], for: snapshot.beginFetch())

        log.post(.renamed(captureId: "a", title: "New"))
        snapshot.catchUp(with: log, edit: edit)
        XCTAssertEqual(snapshot.publish(nil, for: snapshot.invalidate()!), .failed)

        XCTAssertEqual(snapshot.pool(fallback: []), [Row(id: "a", title: "New"), Row(id: "b")])
    }

    /// Search opens after the Library has already read the log (and after the delete): it reads
    /// from the start with its own cursor, so the Library's stale row is not offered.
    @MainActor
    func testSearchReadsTheLogWhateverAnotherReaderHasRead() {
        let log = CaptureMutations()
        log.post(.removed(captureId: "a"))
        _ = log.read(from: 0)   // the Library

        var snapshot = SearchSnapshot<Row>()
        snapshot.catchUp(with: log, edit: edit)
        XCTAssertEqual(snapshot.pool(fallback: [Row(id: "a"), Row(id: "b")]), [Row(id: "b")])

        // Each mutation is applied once: nothing new, so a fetch begun now is not outdated.
        let ticket = snapshot.beginFetch()
        snapshot.catchUp(with: log, edit: edit)
        XCTAssertEqual(snapshot.publish([Row(id: "b")], for: ticket), .taken)
    }
}
