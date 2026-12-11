import XCTest

/// The Library's reload bookkeeping and its "New" dot. `LibraryLoadLogic.swift` is compiled
/// straight into this bundle, as `RecordingToggle.swift` is: no host app, no MurmurKit, no SwiftUI.
final class LibraryLoadLogicTests: XCTestCase {

    private enum Filter: Hashable { case all, unfiled, folder(String) }
    private struct Row: Equatable { let id: String; let folder: String?; var title = "" }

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

    /// The chip changes and its `onChange` reload has not started yet: the older reload is still
    /// the newest, but it asked about another folder and must not publish under this one.
    func testAReloadForAnotherFilterMayNotPublishEvenIfNewest() {
        var gate = ReloadGeneration()
        let physics = gate.begin(for: Filter.folder("physics"))
        XCTAssertTrue(gate.mayPublish(physics, filter: .folder("physics")))
        XCTAssertFalse(gate.mayPublish(physics, filter: .folder("chemistry")))
    }

    func testAnOlderReloadForTheSameFilterMayNotPublish() {
        var gate = ReloadGeneration()
        let first = gate.begin(for: Filter.all)
        let second = gate.begin(for: Filter.all)
        XCTAssertFalse(gate.mayPublish(first, filter: .all))
        XCTAssertTrue(gate.mayPublish(second, filter: .all))
    }

    // MARK: - Which waiting row is being transcribed (review 1)

    /// Two recordings wait for transcription; the pass is on the second. Only that card says
    /// "transcribing", and the floating notice is hidden only because that card is on screen.
    func testOnlyTheActiveRecordingIsTranscribing() {
        let a = UUID(), b = UUID()
        XCTAssertFalse(TranscribingMatch.isActive(a, active: b))
        XCTAssertTrue(TranscribingMatch.isActive(b, active: b))
        XCTAssertFalse(TranscribingMatch.isActive(a, active: nil))
    }

    /// A folder view shows a recording that also needs transcription, but the pass is on one filed
    /// elsewhere: the progress notice must stay.
    func testTheNoticeStaysWhenTheActiveRecordingIsNotOnScreen() {
        let shown = UUID(), elsewhere = UUID()
        XCTAssertTrue(TranscribingMatch.showsNotice(waiting: [shown], active: elsewhere))
        XCTAssertFalse(TranscribingMatch.showsNotice(waiting: [shown, elsewhere], active: elsewhere))
        // Progress before the first status arrives names no recording: keep the notice.
        XCTAssertTrue(TranscribingMatch.showsNotice(waiting: [shown], active: nil))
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

    /// Moving p1 from Physics to Chemistry: no cached filter may still show it where it was.
    func testAMoveLeavesNoPreMoveRowInAnyCachedFilter() {
        var cache = FilteredRowCache<Filter, Row>()
        let p1 = Row(id: "p1", folder: "physics"), p2 = Row(id: "p2", folder: "physics")
        let c1 = Row(id: "c1", folder: "chemistry")
        cache.store([p1, p2], for: .folder("physics"))
        cache.store([c1], for: .folder("chemistry"))
        cache.store([p1, p2, c1], for: .all)

        cache.move(
            where: { $0.id == "p1" }, to: .folder("chemistry"), wider: .all,
            as: { Row(id: $0.id, folder: "chemistry") }
        )

        XCTAssertEqual(cache.rows(for: .folder("physics"), wider: .all, belongs: belongs), [p2])
        // Chemistry and All no longer hold the pre-move p1.
        XCTAssertFalse(cache.rows(for: .folder("chemistry"), wider: .all, belongs: belongs).contains(p1))
        XCTAssertFalse(cache.rows(for: .all, wider: .all, belongs: belongs).contains(p1))
    }

    // MARK: - Changes outdate reloads in flight (review 3)

    private typealias Loads = LibraryLoads<Filter, Row>
    private let p1 = Row(id: "p1", folder: "physics")
    private let p2 = Row(id: "p2", folder: "physics")
    private let c1 = Row(id: "c1", folder: "chemistry")

    private func cached(_ loads: Loads, _ filter: Filter) -> [Row] {
        loads.rows(for: filter, wider: .all, belongs: belongs)
    }

    /// The reviewer's race. Physics is reloading when p1's move to Chemistry is confirmed. The
    /// reload's answer was read before the move; it must not come back on screen or into the
    /// cache, where a failed refresh would find it.
    func testAReloadBegunBeforeAMoveCannotPublishOrCacheAfterIt() {
        var loads = Loads()
        let first = loads.begin(for: .folder("physics"))
        XCTAssertTrue(loads.publish([p1, p2], for: first, filter: .folder("physics")))

        let preMove = loads.begin(for: .folder("physics"))
        loads.commit(.moved(where: { $0.id == "p1" }, to: .folder("chemistry"), wider: .all))

        XCTAssertFalse(loads.mayPublish(preMove, filter: .folder("physics")))
        XCTAssertFalse(loads.publish([p1, p2], for: preMove, filter: .folder("physics")))
        XCTAssertEqual(cached(loads, .folder("physics")), [p2])
    }

    /// The outdated reload is still the one the screen is waiting for, so it asks again. Dropping
    /// it would leave the spinner up with nothing in flight.
    func testAReloadOutdatedByAChangeRestartsUnlessSuperseded() {
        var loads = Loads()
        let preMove = loads.begin(for: .folder("physics"))
        XCTAssertFalse(loads.mustRestart(preMove, filter: .folder("physics")))
        loads.commit(.moved(where: { $0.id == "p1" }, to: .folder("chemistry"), wider: .all))
        XCTAssertTrue(loads.mustRestart(preMove, filter: .folder("physics")))
        // The chip moved on: that filter's own reload reads instead.
        XCTAssertFalse(loads.mustRestart(preMove, filter: .all))

        let again = loads.begin(for: .folder("physics"))
        XCTAssertFalse(loads.mustRestart(preMove, filter: .folder("physics")))
        XCTAssertTrue(loads.isNewest(again))
        XCTAssertTrue(loads.publish([p2], for: again, filter: .folder("physics")))
        XCTAssertFalse(loads.mustRestart(again, filter: .folder("physics")))
    }

    /// A delete is confirmed while a reload that still lists the lecture is on its way back.
    func testAReloadBegunBeforeADeleteCannotBringTheRowBack() {
        var loads = Loads()
        let first = loads.begin(for: .all)
        loads.publish([p1, p2, c1], for: first, filter: .all)

        let preDelete = loads.begin(for: .all)
        loads.commit(.removed(where: { $0.id == "p1" }))

        XCTAssertFalse(loads.publish([p1, p2, c1], for: preDelete, filter: .all))
        XCTAssertEqual(cached(loads, .all), [p2, c1])
    }

    // MARK: - Moves and deletes made on the lecture screen

    /// A row as a mutation leaves it, as `CaptureSummary.applying(_:)` does in the app.
    private static func edited(_ row: Row, _ mutation: CaptureMutation) -> Row {
        switch mutation {
        case .renamed(_, let title): return Row(id: row.id, folder: row.folder, title: title)
        case .moved(_, let folder): return Row(id: row.id, folder: folder, title: row.title)
        case .folderRemoved(let gone): return row.folder == gone ? Row(id: row.id, folder: nil, title: row.title) : row
        case .removed: return row
        }
    }

    /// The test rows' ids sort as the server's newest-first order would.
    private static func before(_ a: Row, _ b: Row) -> Bool { a.id < b.id }

    private func commit(_ mutation: CaptureMutation, to loads: inout Loads) {
        loads.commit(
            mutation, id: \.id, folder: \.folder,
            filter: { $0.map(Filter.folder) ?? .unfiled }, wider: .all,
            edit: Self.edited, before: Self.before
        )
    }

    /// p1 moved to Chemistry from its lecture screen: offline, no cached filter shows it in
    /// Physics, and a reload begun before the move cannot publish.
    func testAMoveFromTheLectureScreenLeavesNoPreMoveRowCached() {
        var loads = Loads()
        loads.publish([p1, p2], for: loads.begin(for: .folder("physics")), filter: .folder("physics"))
        loads.publish([p1, p2, c1], for: loads.begin(for: .all), filter: .all)
        let preMove = loads.begin(for: .all)

        commit(.moved(captureId: "p1", toFolderId: "chemistry"), to: &loads)

        XCTAssertEqual(cached(loads, .folder("physics")), [p2])
        XCTAssertFalse(cached(loads, .all).contains(p1))
        XCTAssertFalse(loads.mayPublish(preMove, filter: .all))
    }

    /// Unfiled from the lecture screen: the destination is the Unfiled filter.
    func testAnUnfileFromTheLectureScreenIsAMoveToUnfiled() {
        var loads = Loads()
        loads.publish([p1, p2], for: loads.begin(for: .folder("physics")), filter: .folder("physics"))
        loads.publish([], for: loads.begin(for: .unfiled), filter: .unfiled)

        commit(.moved(captureId: "p1", toFolderId: nil), to: &loads)

        XCTAssertEqual(cached(loads, .folder("physics")), [p2])
        XCTAssertEqual(cached(loads, .unfiled), [Row(id: "p1", folder: nil)])
    }

    /// Deleted from the lecture screen: gone from every cached filter.
    func testADeleteFromTheLectureScreenDropsTheRowEverywhere() {
        var loads = Loads()
        loads.publish([p1, p2], for: loads.begin(for: .folder("physics")), filter: .folder("physics"))
        loads.publish([p1, p2, c1], for: loads.begin(for: .all), filter: .all)

        commit(.removed(captureId: "p1"), to: &loads)

        XCTAssertEqual(cached(loads, .folder("physics")), [p2])
        XCTAssertEqual(cached(loads, .all), [p2, c1])
    }

    // MARK: - The log: ordered, read by cursor, bounded

    @MainActor
    @discardableResult
    private func catchUp(_ loads: inout Loads, with log: CaptureMutations) -> Bool {
        loads.catchUp(
            with: log, id: \.id, folder: \.folder,
            filter: { $0.map(Filter.folder) ?? .unfiled }, wider: .all,
            edit: Self.edited, before: Self.before
        )
    }

    /// A cache that has started reading and holds `rows` for All.
    @MainActor
    private func started(_ rows: [Row], with log: CaptureMutations) -> Loads {
        var loads = Loads()
        catchUp(&loads, with: log)
        loads.publish(rows, for: loads.begin(for: .all), filter: .all)
        return loads
    }

    private func mutations(_ unread: CaptureMutations.Unread) -> [CaptureMutation]? {
        if case .mutations(let list, _) = unread { return list }
        return nil
    }

    /// The Library's event task is not running when a delete is confirmed on the lecture screen,
    /// so no `SyncActivity` event reaches it. The reload on its return is offline: it catches up
    /// before it reads the cache, finds its ticket outdated, asks again, and the rows it then
    /// serves do not hold the lecture.
    @MainActor
    func testAChangeConfirmedWithNoListenerIsAppliedBeforeTheNextOfflineRead() {
        let log = CaptureMutations()
        var loads = started([p1, p2, c1], with: log)
        XCTAssertFalse(catchUp(&loads, with: log))

        log.post(.removed(captureId: "p1"))
        log.post(.moved(captureId: "p2", toFolderId: "chemistry"))

        let onReturn = loads.begin(for: .all)
        XCTAssertTrue(catchUp(&loads, with: log))
        XCTAssertFalse(loads.mayPublish(onReturn, filter: .all))
        XCTAssertTrue(loads.mustRestart(onReturn, filter: .all))
        XCTAssertFalse(cached(loads, .all).contains(p1))
        XCTAssertFalse(cached(loads, .all).contains(p2))

        // The restarted attempt finds nothing new and may publish.
        let again = loads.begin(for: .all)
        XCTAssertFalse(catchUp(&loads, with: log))
        XCTAssertTrue(loads.mayPublish(again, filter: .all))
    }

    /// A fetch is in flight when the change is confirmed, and no event arrives. Its answer still
    /// lists the lecture; catching up before publishing refuses it.
    @MainActor
    func testAFetchedAnswerIsNotPublishedOverAChangeItHasNotRead() {
        let log = CaptureMutations()
        var loads = Loads()
        catchUp(&loads, with: log)
        let inFlight = loads.begin(for: .all)
        log.post(.removed(captureId: "p1"))

        catchUp(&loads, with: log)
        XCTAssertFalse(loads.publish([p1, p2], for: inFlight, filter: .all))
        XCTAssertEqual(cached(loads, .all), [])
    }

    /// Two readers of the same log. Each gets every mutation, in order; neither takes from the
    /// other; a reader that keeps its cursor gets each once.
    @MainActor
    func testEveryReaderOfTheLogGetsEveryMutationOnceInOrder() {
        let log = CaptureMutations()
        log.post(.moved(captureId: "p1", toFolderId: "chemistry"))
        log.post(.removed(captureId: "p2"))
        let all: [CaptureMutation] = [.moved(captureId: "p1", toFolderId: "chemistry"), .removed(captureId: "p2")]

        XCTAssertEqual(log.read(from: log.at(0)), .mutations(all, next: log.at(2)))
        XCTAssertEqual(log.read(from: log.at(0)), .mutations(all, next: log.at(2)))
        XCTAssertEqual(log.read(from: log.at(1)), .mutations([.removed(captureId: "p2")], next: log.at(2)))
        XCTAssertEqual(log.read(from: log.at(2)), .mutations([], next: log.at(2)))

        log.post(.renamed(captureId: "c1", title: "Acids"))
        XCTAssertEqual(log.read(from: log.at(2)), .mutations([.renamed(captureId: "c1", title: "Acids")], next: log.at(3)))
        XCTAssertEqual(log.end, log.at(3))
    }

    /// Two caches, both corrected from the one log.
    @MainActor
    func testTwoCachesAreEachCorrected() {
        let log = CaptureMutations()
        var one = started([p1, p2, c1], with: log)
        var two = Loads()
        catchUp(&two, with: log)
        two.publish([p2], for: two.begin(for: .folder("physics")), filter: .folder("physics"))

        log.post(.removed(captureId: "p2"))

        XCTAssertTrue(catchUp(&one, with: log))
        XCTAssertTrue(catchUp(&two, with: log))
        XCTAssertEqual(cached(one, .all), [p1, c1])
        XCTAssertEqual(cached(two, .folder("physics")), [])
        XCTAssertFalse(catchUp(&one, with: log), "each mutation reaches a cache once")
    }

    /// A rename keeps the row in every cached filter, with its new title, and outdates reloads.
    @MainActor
    func testARenameFromTheLectureScreenRewritesTheCachedRow() {
        let log = CaptureMutations()
        var loads = Loads()
        catchUp(&loads, with: log)
        loads.publish([p1, p2], for: loads.begin(for: .folder("physics")), filter: .folder("physics"))
        loads.publish([p1, p2, c1], for: loads.begin(for: .all), filter: .all)
        let preRename = loads.begin(for: .all)

        log.post(.renamed(captureId: "p1", title: "Optics"))
        catchUp(&loads, with: log)

        let renamed = Row(id: "p1", folder: "physics", title: "Optics")
        XCTAssertEqual(cached(loads, .folder("physics")), [renamed, p2])
        XCTAssertEqual(cached(loads, .all), [renamed, p2, c1])
        XCTAssertFalse(loads.mayPublish(preRename, filter: .all))
    }

    /// Final review, item 3. A rename confirmed on the lecture screen is still unread when the
    /// Library confirms a later rename of the same lecture. The Library's goes into the same log
    /// behind it (`LibraryView.settle`), so the cache ends on the later title, not the earlier.
    @MainActor
    func testALaterLibraryRenameIsNotUndoneByAnEarlierUnreadOne() {
        let log = CaptureMutations()
        var loads = started([p1], with: log)

        log.post(.renamed(captureId: "p1", title: "Detail"))
        // settle(after: .renameCapture, mutation:): drain, post, drain.
        catchUp(&loads, with: log)
        log.post(.renamed(captureId: "p1", title: "Library"))
        catchUp(&loads, with: log)

        XCTAssertEqual(cached(loads, .all), [Row(id: "p1", folder: "physics", title: "Library")])
        XCTAssertFalse(catchUp(&loads, with: log))
        XCTAssertEqual(cached(loads, .all), [Row(id: "p1", folder: "physics", title: "Library")])
    }

    /// The same, with the drain left to the end: order in the log is order of application.
    @MainActor
    func testUnreadMutationsAreAppliedInTheOrderTheyWereConfirmed() {
        let log = CaptureMutations()
        var loads = started([p1], with: log)
        log.post(.renamed(captureId: "p1", title: "First"))
        log.post(.renamed(captureId: "p1", title: "Second"))
        log.post(.renamed(captureId: "p1", title: "Third"))
        catchUp(&loads, with: log)
        XCTAssertEqual(cached(loads, .all), [Row(id: "p1", folder: "physics", title: "Third")])
    }

    /// Final review, item 2. Ten thousand changes to one lecture: the log keeps `capacity` of
    /// them, the newest, numbered as they were posted.
    @MainActor
    func testTheLogKeepsOnlyItsNewestMutations() {
        let log = CaptureMutations()
        for n in 0..<10_000 { log.post(.renamed(captureId: "p1", title: "T\(n)")) }
        let capacity = CaptureMutations.capacity
        XCTAssertEqual(log.end, log.at(10_000))

        // The boundary: the oldest kept can be read from, one before it cannot.
        let oldest = 10_000 - capacity
        let kept = mutations(log.read(from: log.at(oldest)))
        XCTAssertEqual(kept?.count, capacity)
        XCTAssertEqual(kept?.first, .renamed(captureId: "p1", title: "T\(oldest)"))
        XCTAssertEqual(kept?.last, .renamed(captureId: "p1", title: "T9999"))
        XCTAssertEqual(log.read(from: log.at(oldest - 1)), .expired(next: log.at(10_000)))
        XCTAssertEqual(log.read(from: log.at(0)), .expired(next: log.at(10_000)))
        XCTAssertEqual(log.read(from: log.at(10_000)), .mutations([], next: log.at(10_000)))
    }

    /// A reader that arrives late holds nothing, so it starts at the end: no replay of what was
    /// confirmed before it existed, and no expiry.
    @MainActor
    func testALateReaderStartsAtTheEnd() {
        let log = CaptureMutations()
        for n in 0..<1_000 { log.post(.removed(captureId: "old\(n)")) }

        var loads = Loads()
        let ticket = loads.begin(for: .all)
        XCTAssertFalse(catchUp(&loads, with: log))
        XCTAssertEqual(loads.readTo, log.at(1_000))
        XCTAssertTrue(loads.publish([p1, p2], for: ticket, filter: .all))

        log.post(.removed(captureId: "p1"))
        XCTAssertTrue(catchUp(&loads, with: log))
        XCTAssertEqual(cached(loads, .all), [p2])
    }

    /// A cache exactly `capacity` behind reads them all. One more and it cannot know what it
    /// missed: every cached row is dropped and every reload in flight outdated, before any row
    /// is served. It then reads on from the end.
    @MainActor
    func testACacheBehindTheLogsBoundIsEmptiedNotServed() {
        let log = CaptureMutations()
        var loads = started([p1, p2, c1], with: log)
        for n in 0..<CaptureMutations.capacity { log.post(.renamed(captureId: "x\(n)", title: "")) }
        var atBound = loads
        XCTAssertTrue(catchUp(&atBound, with: log))
        XCTAssertEqual(cached(atBound, .all), [p1, p2, c1], "nothing missed: the rows stand")

        log.post(.removed(captureId: "p1"))
        log.post(.renamed(captureId: "x", title: ""))
        let inFlight = loads.begin(for: .all)
        XCTAssertTrue(catchUp(&loads, with: log))
        XCTAssertEqual(cached(loads, .all), [])
        XCTAssertFalse(loads.publish([p1, p2, c1], for: inFlight, filter: .all))
        XCTAssertTrue(loads.mustRestart(inFlight, filter: .all))
        XCTAssertEqual(loads.readTo, log.end)
        XCTAssertFalse(catchUp(&loads, with: log))
    }

    // MARK: - The account boundary

    /// Signing out (or enrolling) forgets the log and expires every cursor from before it,
    /// including one that had read everything: a cache that was level with the log still holds
    /// the previous account's rows, and is emptied before it serves or takes anything.
    @MainActor
    func testAnAccountChangeEmptiesEveryCacheEvenOneThatHadReadEverything() {
        let log = CaptureMutations()
        var behind = started([p1], with: log)
        log.post(.renamed(captureId: "p1", title: "Optics"))
        var level = behind
        catchUp(&level, with: log)
        let levelCursor = level.readTo!
        XCTAssertEqual(log.read(from: levelCursor), .mutations([], next: log.end))
        let inFlight = level.begin(for: .all)

        log.accountChanged()

        XCTAssertEqual(log.read(from: levelCursor), .expired(next: log.end))
        XCTAssertEqual(log.read(from: log.end), .mutations([], next: log.end), "nothing is kept")
        XCTAssertTrue(catchUp(&behind, with: log))
        XCTAssertEqual(cached(behind, .all), [])
        XCTAssertTrue(catchUp(&level, with: log))
        XCTAssertEqual(cached(level, .all), [])
        XCTAssertFalse(level.publish([p1], for: inFlight, filter: .all), "a fetch from before is not taken")
        XCTAssertFalse(catchUp(&level, with: log), "emptied once")
    }

    /// A request begun under one account finishes after sign-out, or after the next enrolment.
    /// Its post is refused, so the new account's caches never see it.
    @MainActor
    func testAChangeConfirmedForAnEarlierAccountIsNotLogged() {
        let log = CaptureMutations()
        let before = log.account
        XCTAssertTrue(log.isCurrent(before))

        log.accountChanged()                          // signed out
        XCTAssertFalse(log.isCurrent(before))
        XCTAssertFalse(log.post(.removed(captureId: "p1"), for: before))

        log.accountChanged()                          // enrolled again
        var loads = started([p1, p2], with: log)      // the new account's cache
        XCTAssertFalse(log.post(.removed(captureId: "p1"), for: before))
        XCTAssertFalse(catchUp(&loads, with: log))
        XCTAssertEqual(cached(loads, .all), [p1, p2])

        XCTAssertTrue(log.post(.removed(captureId: "p1"), for: log.account))
        XCTAssertTrue(catchUp(&loads, with: log))
        XCTAssertEqual(cached(loads, .all), [p2])
    }

    /// Sequence numbers do not start again, so a cursor from an earlier account can never be
    /// mistaken for a place in the new one even if the generation were ignored.
    @MainActor
    func testSequenceNumbersCarryOnAcrossAccounts() {
        let log = CaptureMutations()
        log.post(.removed(captureId: "p1"))
        log.post(.removed(captureId: "p2"))
        log.accountChanged()
        XCTAssertEqual(log.end.next, 2)
        log.post(.removed(captureId: "c1"))
        XCTAssertEqual(log.read(from: log.at(2)), .mutations([.removed(captureId: "c1")], next: log.at(3)))
        XCTAssertEqual(log.read(from: log.at(1)), .expired(next: log.at(3)))
    }

    // MARK: - What the cache holds after each change, when the refresh that follows fails

    /// The three listings a Library has usually seen, cached as the server gave them.
    private func fullyCached() -> Loads {
        var loads = Loads()
        for (filter, rows) in [
            (Filter.folder("physics"), [p1, p2]), (.folder("chemistry"), [c1]),
            (.unfiled, [u1]), (.all, [c1, p1, p2, u1]),
        ] {
            loads.publish(rows, for: loads.begin(for: filter), filter: filter)
        }
        return loads
    }

    private let u1 = Row(id: "u1", folder: nil)

    /// Merge review, item 1. p1 moves from Physics to Chemistry and the refresh fails. Every
    /// listing says what the server now would, and no unrelated lecture is lost: All and
    /// Chemistry used to be dropped whole, so the failed refresh showed an empty library.
    func testAMoveRewritesTheMovedRowAndKeepsEveryOtherCachedRow() {
        var loads = fullyCached()
        let moved = Row(id: "p1", folder: "chemistry")

        commit(.moved(captureId: "p1", toFolderId: "chemistry"), to: &loads)

        XCTAssertEqual(cached(loads, .folder("physics")), [p2])
        XCTAssertEqual(cached(loads, .folder("chemistry")), [c1, moved], "added, in the server's order")
        XCTAssertEqual(cached(loads, .all), [c1, moved, p2, u1])
        XCTAssertEqual(cached(loads, .unfiled), [u1])
    }

    /// The destination was never listed. It is not made up as a cached listing; a read of it
    /// falls back to All's rows that belong to it, which now include the moved lecture.
    func testAMoveToAFilterNeverCachedInventsNoListing() {
        var loads = Loads()
        loads.publish([p1, p2], for: loads.begin(for: .folder("physics")), filter: .folder("physics"))

        commit(.moved(captureId: "p1", toFolderId: "chemistry"), to: &loads)
        XCTAssertEqual(cached(loads, .folder("physics")), [p2])
        XCTAssertEqual(cached(loads, .folder("chemistry")), [], "nothing cached, and no All to narrow")

        var withAll = Loads()
        withAll.publish([c1, p1, p2], for: withAll.begin(for: .all), filter: .all)
        commit(.moved(captureId: "p1", toFolderId: "chemistry"), to: &withAll)
        XCTAssertEqual(cached(withAll, .folder("chemistry")), [c1, Row(id: "p1", folder: "chemistry")])
        XCTAssertEqual(cached(withAll, .folder("physics")), [p2])
    }

    /// The destination is cached but no cached listing holds the lecture (it was beyond the
    /// loaded page): there is no row to add, and the destination keeps what it had.
    func testAMoveOfARowNoListingHoldsKeepsTheDestinationAsItWas() {
        var loads = Loads()
        loads.publish([c1], for: loads.begin(for: .folder("chemistry")), filter: .folder("chemistry"))
        commit(.moved(captureId: "p9", toFolderId: "chemistry"), to: &loads)
        XCTAssertEqual(cached(loads, .folder("chemistry")), [c1])
    }

    /// A delete drops the one row from every listing and keeps the rest.
    func testADeleteKeepsEveryOtherCachedRow() {
        var loads = fullyCached()
        commit(.removed(captureId: "p1"), to: &loads)
        XCTAssertEqual(cached(loads, .folder("physics")), [p2])
        XCTAssertEqual(cached(loads, .folder("chemistry")), [c1])
        XCTAssertEqual(cached(loads, .all), [c1, p2, u1])
        XCTAssertEqual(cached(loads, .unfiled), [u1])
    }

    /// Merge review, item 1. Physics is deleted and the refresh fails. Its lectures are unfiled
    /// in All and appear under No folder; Chemistry and every other row are untouched. Every
    /// cached listing used to be dropped.
    func testADeletedFolderUnfilesItsLecturesAndKeepsEveryOtherCachedRow() {
        var loads = fullyCached()
        let preDelete = loads.begin(for: .all)
        let f1 = Row(id: "p1", folder: nil), f2 = Row(id: "p2", folder: nil)

        commit(.folderRemoved(folderId: "physics"), to: &loads)

        XCTAssertEqual(cached(loads, .folder("chemistry")), [c1])
        XCTAssertEqual(cached(loads, .all), [c1, f1, f2, u1])
        XCTAssertEqual(cached(loads, .unfiled), [f1, f2, u1])
        XCTAssertEqual(cached(loads, .folder("physics")), [], "the folder is gone")
        XCTAssertFalse(loads.mayPublish(preDelete, filter: .all), "a reload from before is outdated")
    }

    /// The deleted folder's own listing was never cached: its lectures are known from All.
    func testADeletedFolderKnownOnlyFromAllStillUnfilesItsLectures() {
        var loads = Loads()
        loads.publish([c1, p1, u1], for: loads.begin(for: .all), filter: .all)
        loads.publish([u1], for: loads.begin(for: .unfiled), filter: .unfiled)

        commit(.folderRemoved(folderId: "physics"), to: &loads)

        XCTAssertEqual(cached(loads, .all), [c1, Row(id: "p1", folder: nil), u1])
        XCTAssertEqual(cached(loads, .unfiled), [Row(id: "p1", folder: nil), u1])
    }

    /// A folder deleted on the Folders screen is logged and reaches the cache through the log,
    /// in order with everything else.
    @MainActor
    func testADeletedFolderReachesTheCacheThroughTheLog() {
        let log = CaptureMutations()
        var loads = started([c1, p1, p2], with: log)
        log.post(.moved(captureId: "c1", toFolderId: "physics"))
        log.post(.folderRemoved(folderId: "physics"))

        XCTAssertTrue(catchUp(&loads, with: log))

        XCTAssertEqual(cached(loads, .all).map(\.folder), [nil, nil, nil])
        XCTAssertEqual(cached(loads, .all).map(\.id), ["c1", "p1", "p2"])
    }

    /// What Search does with the same log entries (`SearchSnapshot.pool` and `catchUp` both go
    /// through `CaptureMutation.apply`): a deleted folder unfiles its rows and leaves the rest.
    func testApplyingADeletedFolderToRowsUnfilesOnlyItsLectures() {
        let rows = CaptureMutation.apply(
            [.moved(captureId: "c1", toFolderId: "physics"), .folderRemoved(folderId: "physics"), .removed(captureId: "p2")],
            to: [c1, p1, p2, Row(id: "x1", folder: "maths")], id: \.id, edit: Self.edited
        )
        XCTAssertEqual(rows, [Row(id: "c1", folder: nil), Row(id: "p1", folder: nil), Row(id: "x1", folder: "maths")])
    }

    // MARK: - The enrolment lifecycle (the real `Enrolment`, with a fake Keychain)

    /// What a screen's continuation did after its request came back.
    @MainActor
    private final class Screen {
        let fence: AccountFence
        var release: CheckedContinuation<Void, Never>?
        var followUps: [String] = []
        init(log: CaptureMutations) { fence = AccountFence(log: log) }

        /// A request and its continuation, written as every screen writes them: ask the fence
        /// after the `await`, then post, publish and ask for more.
        func deleteLecture(_ id: String) async {
            await withCheckedContinuation { release = $0 }   // the server call, held by the test
            guard fence.holds else { return }
            followUps.append(fence.post(.removed(captureId: id)) ? "posted" : "refused")
            followUps.append("event published")
            followUps.append("rows changed")
            followUps.append("reload requested")
        }

        /// Start the request and return once it is waiting on the server.
        func begin(_ id: String) async -> Task<Void, Never> {
            let task = Task { await self.deleteLecture(id) }
            while release == nil { await Task.yield() }
            return task
        }

        func answer(_ task: Task<Void, Never>) async {
            release?.resume()
            release = nil
            await task.value
        }
    }

    @MainActor
    private final class FakeKeychain {
        var hasKey = true
        var otherResets = 0
    }

    @MainActor
    private func makeEnrolment(_ log: CaptureMutations, _ keychain: FakeKeychain) -> Enrolment {
        Enrolment(
            isEnrolled: keychain.hasKey, mutations: log,
            forgetKey: { keychain.hasKey = false },
            onAccountChange: { keychain.otherResets += 1 }
        )
    }

    /// With no account change the held request does everything: the harness is not vacuous.
    @MainActor
    func testARequestAnsweredInItsOwnEnrolmentCarriesOn() async {
        let log = CaptureMutations()
        let screen = Screen(log: log)
        var loads = started([p1, p2], with: log)

        let request = await screen.begin("p1")
        await screen.answer(request)

        XCTAssertEqual(screen.followUps, ["posted", "event published", "rows changed", "reload requested"])
        XCTAssertTrue(catchUp(&loads, with: log))
        XCTAssertEqual(cached(loads, .all), [p2])
    }

    /// `Enrolment.signOut()` with a request in flight. When the answer arrives the screen does
    /// nothing: no post, no event, no state, no further request. Every cursor from before reads
    /// expired, so the Library's cache is emptied and a fetch from before is not published, and
    /// Search serves neither its rows nor the Library's.
    @MainActor
    func testSignOutFencesARequestHeldAcrossIt() async {
        let log = CaptureMutations()
        let keychain = FakeKeychain()
        let enrolment = makeEnrolment(log, keychain)
        let screen = Screen(log: log)
        var loads = started([p1, p2], with: log)
        let libraryReflects = loads.readTo!
        let inFlight = loads.begin(for: .all)
        var search = SearchSnapshot<SearchRow>()
        search.catchUp(with: log, edit: { row, _ in row })
        search.publish([SearchRow(id: "p1")], for: search.beginFetch())
        let request = await screen.begin("p1")

        enrolment.signOut()

        XCTAssertFalse(enrolment.isEnrolled)
        XCTAssertFalse(keychain.hasKey)
        XCTAssertEqual(keychain.otherResets, 1)
        XCTAssertFalse(screen.fence.holds)

        await screen.answer(request)
        XCTAssertEqual(screen.followUps, [])
        XCTAssertFalse(screen.fence.post(.removed(captureId: "p1")), "even unguarded, the post is refused")

        XCTAssertEqual(log.read(from: libraryReflects), .expired(next: log.end))
        XCTAssertTrue(catchUp(&loads, with: log))
        XCTAssertEqual(cached(loads, .all), [])
        XCTAssertFalse(loads.publish([p1, p2], for: inFlight, filter: .all))
        XCTAssertEqual(
            search.pool(fallback: [SearchRow(id: "p2")], reflecting: libraryReflects, log: log, edit: { row, _ in row }),
            []
        )
    }

    /// The same request held across sign-out *and* the next enrolment, which is when a
    /// continuation could otherwise act under the new device key. `Enrolment.enrolled()` begins
    /// a new account of its own: a screen or cursor made between the two does not carry over.
    @MainActor
    func testEnrollingAgainFencesARequestHeldAcrossBoth() async {
        let log = CaptureMutations()
        let keychain = FakeKeychain()
        let enrolment = makeEnrolment(log, keychain)
        let screen = Screen(log: log)
        let request = await screen.begin("p1")

        enrolment.signOut()
        let between = AccountFence(log: log)
        let betweenCursor = log.end
        enrolment.enrolled()

        XCTAssertTrue(enrolment.isEnrolled)
        XCTAssertEqual(keychain.otherResets, 2)
        XCTAssertFalse(between.holds)
        XCTAssertEqual(log.read(from: betweenCursor), .expired(next: log.end))

        // The next enrolment's Library, with a lecture of its own.
        var loads = started([p1, p2], with: log)
        let next = Screen(log: log)

        await screen.answer(request)
        XCTAssertEqual(screen.followUps, [])
        XCTAssertFalse(catchUp(&loads, with: log), "nothing reached the new account's log")
        XCTAssertEqual(cached(loads, .all), [p1, p2])

        // And the new enrolment's own screen works.
        let own = await next.begin("p1")
        await next.answer(own)
        XCTAssertEqual(next.followUps.first, "posted")
        XCTAssertTrue(catchUp(&loads, with: log))
        XCTAssertEqual(cached(loads, .all), [p2])
    }

    /// A rename, new notes, an upload, a folder edit: the cache keeps its rows, but an answer
    /// read before the change is not published over it.
    func testAReloadBegunBeforeAnEditCannotPublishAfterIt() {
        var loads = Loads()
        let first = loads.begin(for: .all)
        loads.publish([p1], for: first, filter: .all)

        let preEdit = loads.begin(for: .all)
        loads.commit(.edited)

        XCTAssertFalse(loads.publish([p2], for: preEdit, filter: .all))
        XCTAssertTrue(loads.mustRestart(preEdit, filter: .all))
        XCTAssertEqual(cached(loads, .all), [p1])
    }

    /// Rows changed and nothing says which (the log's bound was passed, or the account
    /// changed): no cached filter can be trusted.
    func testAnUnknownChangeLeavesNoCachedRowsAndOutdatesReloads() {
        var loads = Loads()
        for (filter, rows) in [(Filter.folder("physics"), [p1, p2]), (.unfiled, []), (.all, [p1, p2, c1])] {
            let ticket = loads.begin(for: filter)
            loads.publish(rows, for: ticket, filter: filter)
        }

        let preDelete = loads.begin(for: .all)
        loads.commit(.refiledUnknownRows)

        XCTAssertFalse(loads.publish([p1, p2, c1], for: preDelete, filter: .all))
        XCTAssertEqual(cached(loads, .folder("physics")), [])
        XCTAssertEqual(cached(loads, .unfiled), [])
        XCTAssertEqual(cached(loads, .all), [])
    }

    /// The folder list read on its own after a delete: if another change is confirmed before it
    /// answers, the answer predates that change and must not replace a newer list.
    func testAFolderReadIsOutdatedByALaterChange() {
        var loads = Loads()
        let mark = loads.changeMark
        XCTAssertTrue(loads.isUnchanged(since: mark))
        loads.commit(.edited)
        XCTAssertFalse(loads.isUnchanged(since: mark))
        XCTAssertTrue(loads.isUnchanged(since: loads.changeMark))
    }

    /// Rows reach the cache only with a ticket that may publish: not an older reload's, and not
    /// one for a filter the screen has left.
    func testOnlyAPublishableTicketWritesTheCache() {
        var loads = Loads()
        let older = loads.begin(for: .all)
        let newer = loads.begin(for: .all)
        XCTAssertFalse(loads.publish([p1], for: older, filter: .all))
        XCTAssertFalse(loads.publish([p1], for: newer, filter: .folder("chemistry")))
        XCTAssertEqual(cached(loads, .all), [])
        XCTAssertTrue(loads.publish([p2], for: newer, filter: .all))
        XCTAssertEqual(cached(loads, .all), [p2])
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

    /// Opened from Search before the Library's filter ever listed it: a lecture started after
    /// seeding is not lit up as New when the Library first sees it, since it was already read.
    func testALectureOpenedBeforeTheLibrarySawItIsNotNewLater() {
        var tracker = seeded([])
        let fresh = note("s", state: "ready", startedHoursAfterSeed: 2)
        tracker.markSeen(fresh)
        tracker.observe([fresh], now: seedDay.addingTimeInterval(5 * 3600))
        XCTAssertFalse(tracker.isChanged(fresh))
    }

    /// Opened before it was observed, then regenerated: the new notes are New again.
    func testARegenerationAfterAnOpenBeforeObserveIsNew() {
        var tracker = seeded([])
        let fresh = note("s", state: "ready", startedHoursAfterSeed: 2)
        tracker.markSeen(fresh)
        tracker.observe([fresh], now: seedDay.addingTimeInterval(5 * 3600))
        tracker.observe([note("s", state: nil, startedHoursAfterSeed: 2)], now: seedDay.addingTimeInterval(6 * 3600))
        tracker.observe([fresh], now: seedDay.addingTimeInterval(7 * 3600))
        XCTAssertTrue(tracker.isChanged(fresh))
    }

    /// Opening a lecture still in progress records nothing: its notes are New when they arrive.
    func testOpeningAnInProgressLectureBeforeObserveRecordsNothing() {
        var tracker = seeded([])
        tracker.markSeen(note("s", state: nil, startedHoursAfterSeed: 2))
        tracker.observe([note("s", state: nil, startedHoursAfterSeed: 2)], now: seedDay.addingTimeInterval(3 * 3600))
        let done = note("s", state: "ready", startedHoursAfterSeed: 2)
        tracker.observe([done], now: seedDay.addingTimeInterval(5 * 3600))
        XCTAssertTrue(tracker.isChanged(done))
    }

    func testTheTrackerSurvivesARoundTrip() throws {
        var tracker = seeded([note("a", state: nil)])
        tracker.observe([note("a", state: "ready")], now: seedDay)
        let data = try JSONEncoder().encode(tracker)
        let restored = try JSONDecoder().decode(NewNotesTracker.self, from: data)
        XCTAssertTrue(restored.isChanged(note("a", state: "ready")))
        XCTAssertEqual(restored, tracker)
    }

    // MARK: - Microphone turned off

    /// A denied microphone gets its own words, not the generic "Try again in a moment", and
    /// says the same thing the Action Button's refusal says.
    func testTheMicrophoneDeniedAlertNamesTheMicrophoneAndSettings() {
        XCTAssertEqual(MicrophoneDeniedAlert.title, "Microphone turned off")
        XCTAssertTrue(MicrophoneDeniedAlert.message.contains("microphone"))
        XCTAssertTrue(MicrophoneDeniedAlert.message.contains("Settings"))
        XCTAssertFalse(MicrophoneDeniedAlert.message.contains("Try again"))
        XCTAssertEqual(
            MicrophoneDeniedAlert.message.replacingOccurrences(of: "\u{2019}", with: "'"),
            "Murmur can't record without the microphone. You can turn it on in Settings."
        )
    }
}

struct SearchRow: Identifiable, Equatable { let id: String }

extension CaptureMutations {
    /// A post for the account as it stands, as a screen made in it would.
    func post(_ mutation: CaptureMutation) {
        post(mutation, for: account)
    }

    /// The cursor at sequence number `next`, in the account as it stands.
    func at(_ next: Int) -> Cursor {
        Cursor(account: account, next: next)
    }
}
