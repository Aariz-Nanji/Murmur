import XCTest

/// Find-in-lecture. `DetailSearchLogic.swift` is compiled straight into this bundle (no host app).
final class DetailSearchLogicTests: XCTestCase {

    private func field(_ anchor: String, _ part: Int = 0, _ text: String, tab: DetailSearch.Tab = .notes) -> DetailSearch.Field {
        DetailSearch.Field(tab: tab, anchor: anchor, key: "\(anchor)#\(part)", text: text)
    }

    // MARK: - Hits are places, not rows

    /// The bug: two hits in one row had the same anchor and the same styling, so "2 of 2" pointed
    /// at the same place as "1 of 2" and nothing said which one was current.
    func testRepeatedHitsInOneRowAreDistinctPlaces() {
        let hits = DetailSearch.hits(for: "eigen", in: [field("row-1", 0, "Eigenvalues and eigenvectors")])
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits.map(\.occurrence), [0, 1])
        XCTAssertEqual(Set(hits).count, 2, "each hit must be a distinct place")
        XCTAssertEqual(hits[0].location, 0)
        XCTAssertEqual(hits[1].location, 16)
    }

    func testTwoTextsInOneRowKeepSeparateKeys() {
        let hits = DetailSearch.hits(for: "basis", in: [
            field("def-0", 0, "Basis"),
            field("def-0", 1, "A basis spans the space"),
        ])
        XCTAssertEqual(hits.map(\.key), ["def-0#0", "def-0#1"])
        XCTAssertEqual(hits.map(\.occurrence), [0, 0])
        XCTAssertEqual(Set(hits.map(\.anchor)), ["def-0"])
    }

    func testMatchingIgnoresCaseAndAccentsAndNeedsTwoCharacters() {
        XCTAssertEqual(DetailSearch.ranges(of: "cafe", in: "Café culture, CAFE").count, 2)
        XCTAssertTrue(DetailSearch.ranges(of: "e", in: "eeee").isEmpty)
    }

    func testOverlappingTextCountsNonOverlappingOccurrences() {
        XCTAssertEqual(DetailSearch.ranges(of: "aa", in: "aaaa").count, 2)
    }

    // MARK: - Refreshes

    func testReconcileKeepsTheSameHitAfterARefreshAddsEarlierHits() {
        let before = DetailSearch.hits(for: "matrix", in: [field("t-5", 0, "the matrix", tab: .transcript)])
        let current = before[0]
        let after = DetailSearch.hits(for: "matrix", in: [
            field("s-0", 0, "A matrix summary"),
            field("t-5", 0, "the matrix", tab: .transcript),
        ])
        XCTAssertEqual(DetailSearch.reconcile(current: current, previousIndex: 0, in: after), 1)
    }

    func testReconcileFallsBackToTheSameRowThenClamps() {
        let current = DetailSearch.Hit(tab: .notes, anchor: "k-2", key: "k-2#0", occurrence: 3, location: 40, length: 5)
        let sameRow = DetailSearch.hits(for: "eigen", in: [field("k-1", 0, "eigen"), field("k-2", 1, "eigen")])
        XCTAssertEqual(DetailSearch.reconcile(current: current, previousIndex: 0, in: sameRow), 1)

        let elsewhere = DetailSearch.hits(for: "eigen", in: [field("x", 0, "eigen eigen")])
        XCTAssertEqual(DetailSearch.reconcile(current: current, previousIndex: 7, in: elsewhere), 1)
        XCTAssertNil(DetailSearch.reconcile(current: current, previousIndex: 0, in: []))
    }

    // MARK: - The first jump

    /// The bug: the first jump was marked done when the lecture loaded, before any match existed,
    /// so a transcript that arrived on the next refresh was never jumped to.
    func testInitialJumpWaitsForAMatch() {
        var jump = InitialMatchJump()
        XCTAssertFalse(jump.shouldJump(hitCount: 0))
        XCTAssertFalse(jump.isDone)
        XCTAssertTrue(jump.shouldJump(hitCount: 3))
        XCTAssertFalse(jump.shouldJump(hitCount: 4), "only once")
    }

    // MARK: - Words

    func testStepping() {
        XCTAssertEqual(DetailSearch.next(after: 2, count: 3), 0)
        XCTAssertEqual(DetailSearch.previous(before: 0, count: 3), 2)
        XCTAssertEqual(DetailSearch.next(after: 0, count: 0), 0)
    }

    func testStatusAndAnnouncement() {
        XCTAssertEqual(DetailSearch.status(query: "eigen", index: 0, count: 3, titleMatched: false), "1 of 3 matches for “eigen”")
        XCTAssertEqual(DetailSearch.status(query: "eigen", index: 0, count: 1, titleMatched: false), "1 of 1 match for “eigen”")
        XCTAssertEqual(DetailSearch.status(query: "eigen", index: nil, count: 0, titleMatched: true), "Title matches “eigen”")
        XCTAssertEqual(DetailSearch.status(query: "eigen", index: nil, count: 0, titleMatched: false), "No matches for “eigen”")
        XCTAssertEqual(DetailSearch.announcement(index: 1, count: 3, tab: .transcript), "Match 2 of 3, in the transcript")
    }
}
