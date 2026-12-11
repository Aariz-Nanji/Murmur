import XCTest

/// The Library's reload bookkeeping and its "New" dot. `LibraryLoadLogic.swift` is compiled
/// straight into this bundle, as `RecordingToggle.swift` is: no host app, no MurmurKit, no SwiftUI.
final class LibraryLoadLogicTests: XCTestCase {

    private enum Filter: Hashable { case all, unfiled, folder(String) }
    private struct Row: Equatable { let id: String; let folder: String? }

    private func belongs(_ row: Row, _ filter: Filter) -> Bool {
        switch filter {
        case .all: return true
        case .unfiled: return row.folder == nil
        case .folder(let id): return row.folder == id
        }
    }

    // MARK: - Reload generations (finding 1)

    /// Physics is tapped, then Chemistry before Physics answers. Physics' answer must not be
    /// published under the Chemistry chip.
    func testAnOlderReloadIsNotCurrentOnceANewerOneHasBegun() {
        var gate = ReloadGeneration()
        let physics = gate.begin()
        let chemistry = gate.begin()
        XCTAssertFalse(gate.isCurrent(physics))
        XCTAssertTrue(gate.isCurrent(chemistry))
    }

    // MARK: - Rows per filter (finding 1)

    /// Offline after switching folders: the screen used to keep the previous folder's server rows.
    func testOfflineFallbackNeverShowsAnotherFoldersRows() {
        var cache = FilteredRowCache<Filter, Row>()
        cache.store([Row(id: "p1", folder: "physics")], for: .folder("physics"))
        let rows = cache.rows(for: .folder("chemistry"), wider: .all, belongs: belongs)
        XCTAssertEqual(rows, [])
    }

    func testOfflineFallbackUsesTheFiltersOwnRowsFirst() {
        var cache = FilteredRowCache<Filter, Row>()
        cache.store([Row(id: "c1", folder: "chemistry")], for: .folder("chemistry"))
        cache.store([Row(id: "p1", folder: "physics")], for: .all)
        XCTAssertEqual(
            cache.rows(for: .folder("chemistry"), wider: .all, belongs: belongs),
            [Row(id: "c1", folder: "chemistry")]
        )
    }

    func testOfflineFallbackNarrowsAllWhenTheFilterWasNeverLoaded() {
        var cache = FilteredRowCache<Filter, Row>()
        cache.store(
            [Row(id: "p1", folder: "physics"), Row(id: "u1", folder: nil)],
            for: .all
        )
        XCTAssertEqual(
            cache.rows(for: .unfiled, wider: .all, belongs: belongs),
            [Row(id: "u1", folder: nil)]
        )
    }

    // MARK: - Offline errors (finding 2)

    func testAPlainURLErrorOfflineIsOffline() {
        XCTAssertTrue(OfflineErrors.isOffline(URLError(.notConnectedToInternet)))
        XCTAssertTrue(OfflineErrors.isOffline(URLError(.networkConnectionLost)))
        XCTAssertFalse(OfflineErrors.isOffline(URLError(.badServerResponse)))
    }

    /// An offline failure wrapped in another error, as URLSession and others nest them.
    func testAnUnderlyingOfflineErrorIsOffline() {
        let wrapped = NSError(
            domain: "Wrapper", code: 1,
            userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet) as NSError]
        )
        XCTAssertTrue(OfflineErrors.isOffline(wrapped))
    }

    /// MurmurKit's `APIError.transport` keeps only `localizedDescription`. That is the text this
    /// check has to recognise, or the alert pops over the Offline bar.
    func testATransportDetailFromAnOfflineURLErrorIsOffline() {
        let detail = URLError(.notConnectedToInternet).localizedDescription
        XCTAssertTrue(OfflineErrors.isOffline(transportDetail: detail))
        XCTAssertTrue(OfflineErrors.isOffline(
            transportDetail: URLError(.dataNotAllowed).localizedDescription
        ))
        XCTAssertFalse(OfflineErrors.isOffline(transportDetail: "The server is on fire"))
        XCTAssertFalse(OfflineErrors.isOffline(
            transportDetail: URLError(.badServerResponse).localizedDescription
        ))
    }

    // MARK: - The "New" dot (finding 4)

    private let seedDay = Date(timeIntervalSince1970: 1_800_000_000)

    private func note(
        _ id: String, state: String?, summary: String? = "Summary",
        startedHoursAfterSeed: Double = -24
    ) -> NoteSnapshot {
        NoteSnapshot(
            id: id,
            startedAt: seedDay.addingTimeInterval(startedHoursAfterSeed * 3600),
            settledState: state,
            summary: summary
        )
    }

    private func seeded(_ notes: [NoteSnapshot]) -> NewNotesTracker {
        var tracker = NewNotesTracker()
        tracker.observe(notes, now: seedDay)
        return tracker
    }

    func testLecturesAlreadyThereOnFirstLoadAreNotNew() {
        let tracker = seeded([note("a", state: "ready")])
        XCTAssertFalse(tracker.isChanged(note("a", state: "ready")))
    }

    /// The first load only sees one folder's page; a lecture from before then, seen later in All,
    /// is not new.
    func testAnOlderLectureFirstSeenLaterIsNotNew() {
        var tracker = seeded([note("a", state: "ready")])
        let older = note("b", state: "ready", startedHoursAfterSeed: -48)
        tracker.observe([older], now: seedDay.addingTimeInterval(3600))
        XCTAssertFalse(tracker.isChanged(older))
    }

    /// Recorded on the Mac and finished while the phone app was closed.
    func testALectureStartedAfterSeedingAndAlreadyFinishedIsNew() {
        var tracker = seeded([])
        let fresh = note("c", state: "ready", startedHoursAfterSeed: 2)
        tracker.observe([fresh], now: seedDay.addingTimeInterval(5 * 3600))
        XCTAssertTrue(tracker.isChanged(fresh))
    }

    func testNotesArrivingAfterBeingSeenInProgressAreNew() {
        var tracker = seeded([note("a", state: nil)])
        tracker.observe([note("a", state: "ready")], now: seedDay)
        XCTAssertTrue(tracker.isChanged(note("a", state: "ready")))
    }

    func testOpeningTheLectureClearsNew() {
        var tracker = seeded([note("a", state: nil)])
        tracker.observe([note("a", state: "ready")], now: seedDay)
        tracker.markSeen(note("a", state: "ready"))
        XCTAssertFalse(tracker.isChanged(note("a", state: "ready")))
    }

    /// ready → generating → ready again: the state word is the same both times, so a tag of the
    /// state alone missed every regeneration.
    func testAWatchedRegenerationIsNewAgain() {
        var tracker = seeded([note("a", state: "ready")])
        tracker.observe([note("a", state: nil)], now: seedDay)
        tracker.observe([note("a", state: "ready")], now: seedDay)
        XCTAssertTrue(tracker.isChanged(note("a", state: "ready")))
    }

    /// The whole regeneration happened between two loads; only the summary changed.
    func testARegenerationMissedBetweenLoadsIsNewByItsSummary() {
        var tracker = seeded([note("a", state: "ready", summary: "First")])
        let second = note("a", state: "ready", summary: "Second")
        tracker.observe([second], now: seedDay)
        XCTAssertTrue(tracker.isChanged(second))
    }

    func testInProgressLecturesNeverShowNew() {
        var tracker = seeded([])
        let working = note("a", state: nil, startedHoursAfterSeed: 1)
        tracker.observe([working], now: seedDay)
        XCTAssertFalse(tracker.isChanged(working))
    }

    func testTheTrackerSurvivesARoundTrip() throws {
        var tracker = seeded([note("a", state: nil)])
        tracker.observe([note("a", state: "ready")], now: seedDay)
        let data = try JSONEncoder().encode(tracker)
        let restored = try JSONDecoder().decode(NewNotesTracker.self, from: data)
        XCTAssertTrue(restored.isChanged(note("a", state: "ready")))
        XCTAssertEqual(restored, tracker)
    }
}
