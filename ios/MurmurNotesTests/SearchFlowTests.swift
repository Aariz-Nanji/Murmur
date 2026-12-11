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

    /// Two refetches overlap (an edit, then the detail screen closing): the older answer arrives
    /// last and must not replace the newer.
    func testAnOlderFetchCannotPublishOverANewerOne() {
        var snapshot = SearchSnapshot<Row>()
        let older = snapshot.beginFetch()
        let newer = snapshot.beginFetch()
        XCTAssertTrue(snapshot.publish([Row(id: "a", title: "Renamed")], for: newer))
        XCTAssertFalse(snapshot.publish([Row(id: "a", title: "Old")], for: older))
        XCTAssertEqual(snapshot.rows, [Row(id: "a", title: "Renamed")])
    }

    /// A lecture deleted from its detail screen is not offered again, whether the refetch failed
    /// (the Library's rows are the fallback) or was asked before the delete.
    func testAConfirmedDeletionIsNeverOfferedAgain() {
        var snapshot = SearchSnapshot<Row>()
        let beforeDelete = snapshot.beginFetch()
        snapshot.noteRemoved(["a"])
        XCTAssertEqual(snapshot.pool(fallback: [Row(id: "a"), Row(id: "b")]), [Row(id: "b")])
        XCTAssertTrue(snapshot.publish([Row(id: "a"), Row(id: "b")], for: beforeDelete))
        XCTAssertEqual(snapshot.pool(fallback: []), [Row(id: "b")])
    }

    /// The lecture screen's confirmed deletions stay readable for Search after the Library has
    /// taken the mutations.
    @MainActor
    func testConfirmedDeletionsOutliveTheLibrarysTake() {
        let box = CaptureMutations()
        box.post(.removed(captureId: "a"))
        box.post(.moved(captureId: "b", toFolderId: nil))
        _ = box.take()
        XCTAssertEqual(box.removedIds, ["a"])
    }
}
