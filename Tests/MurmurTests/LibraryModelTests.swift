import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// A fake library reader: the four reads, what they answer, and what was asked of them.
///
/// An `actor` for the reason `SyncQueueTests.FakeClient` is one — it is mutated from inside tasks
/// the model owns and read from the test body — and it records calls because *which call was made,
/// with which filter* is most of what there is to assert about a model whose job is fetching.
///
/// Each of the three reads that can be raced has a gate: `park` holds the call, `waitFor…Arrival`
/// returns once it has really begun, and `release` lets it answer. Without a gate every one of
/// those tests is a sleep, and a sleep is a test that passes on a fast machine. They are per-call
/// rather than one shared gate because two of them have to be open at the same time — a capture
/// list parked while a second one answers is the whole point of the stale-write tests.
private actor FakeLibraryReader: LibraryReading {

    var folders: [Folder] = []
    var folderError: (any Error)?
    var captures: [CaptureSummary] = []
    var captureError: (any Error)?
    var details: [String: CaptureDetail] = [:]
    var regeneration = RegenerationRequest(model: "premium", alreadyRunning: false)
    var regenerationError: (any Error)?

    /// Per-filter answers, for the one test that needs `.all` and a folder to return *different*
    /// lectures — a stale write that landed the right number of the wrong rows would otherwise
    /// pass.
    private var capturesByFilter: [FolderFilter: [CaptureSummary]] = [:]

    private(set) var requestedFilters: [FolderFilter] = []
    private(set) var fetchedIds: [String] = []
    private(set) var regenerateCalls: [String] = []

    /// The ids whose fetch was still in flight when the model cancelled its task. What pins
    /// `detailTask?.cancel()`, which the arrival guard would otherwise make invisible.
    private(set) var cancelledFetchIds: [String] = []

    /// The same, for the capture list: which held list calls saw cancellation. What pins that
    /// `load()`'s two fetches are *children* of the caller's task rather than detached from it.
    private(set) var cancelledFilters: [FolderFilter] = []

    private var parkedId: String?
    private var parked: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?
    private var hasArrived = false

    private var parkedFilter: FolderFilter?
    private var parkedList: CheckedContinuation<Void, Never>?
    private var listArrival: CheckedContinuation<Void, Never>?
    private var listHasArrived = false

    private var parkedRegenerateId: String?
    private var parkedRegenerate: CheckedContinuation<Void, Never>?
    private var regenerateArrival: CheckedContinuation<Void, Never>?
    private var regenerateHasArrived = false

    func seed(
        folders: [Folder] = [], captures: [CaptureSummary] = [], details: [CaptureDetail] = []
    ) {
        self.folders = folders
        self.captures = captures
        self.details = Dictionary(uniqueKeysWithValues: details.map { ($0.id, $0) })
    }

    func fail(folders error: any Error) { folderError = error }
    func fail(captures error: any Error) { captureError = error }
    func answer(_ request: RegenerationRequest) { regeneration = request }
    func fail(regeneration error: any Error) { regenerationError = error }

    /// Replace what one lecture's fetch answers, as the server does once a regeneration finishes.
    func update(_ detail: CaptureDetail) { details[detail.id] = detail }

    /// What one filter answers, overriding `captures` for that filter alone.
    func answer(captures: [CaptureSummary], for filter: FolderFilter) {
        capturesByFilter[filter] = captures
    }

    /// Hold the fetch for `id` until `release()`.
    func park(_ id: String) { parkedId = id }

    /// Return once the parked fetch has actually begun, so the test never races the task it just
    /// started.
    func waitForArrival() async {
        if hasArrived { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func release() {
        parkedId = nil
        parked?.resume()
        parked = nil
    }

    /// Hold the capture list for `filter` until `releaseList()`.
    func park(list filter: FolderFilter) { parkedFilter = filter }

    func waitForListArrival() async {
        if listHasArrived { return }
        await withCheckedContinuation { listArrival = $0 }
    }

    func releaseList() {
        parkedFilter = nil
        parkedList?.resume()
        parkedList = nil
    }

    /// Hold the *first* regenerate for `captureId` until `releaseRegenerate()`.
    ///
    /// One-shot on purpose: a second press that the model wrongly let through must reach the
    /// recorder and fail an assertion, not park behind the first and hang the suite.
    func parkRegenerate(_ captureId: String) { parkedRegenerateId = captureId }

    func waitForRegenerateArrival() async {
        if regenerateHasArrived { return }
        await withCheckedContinuation { regenerateArrival = $0 }
    }

    func releaseRegenerate() {
        parkedRegenerate?.resume()
        parkedRegenerate = nil
    }

    // MARK: - LibraryReading

    func listFolders() async throws -> [Folder] {
        if let folderError { throw folderError }
        return folders
    }

    func listCaptures(in filter: FolderFilter) async throws -> [CaptureSummary] {
        requestedFilters.append(filter)
        if parkedFilter == filter {
            listHasArrived = true
            listArrival?.resume()
            listArrival = nil
            await withCheckedContinuation { parkedList = $0 }
            // See `fetchCapture`: read after the park, because cancellation is what happens while
            // the call is held.
            if Task.isCancelled { cancelledFilters.append(filter) }
        }
        if let captureError { throw captureError }
        return capturesByFilter[filter] ?? captures
    }

    func fetchCapture(id: String) async throws -> CaptureDetail {
        fetchedIds.append(id)
        if parkedId == id {
            hasArrived = true
            arrival?.resume()
            arrival = nil
            await withCheckedContinuation { parked = $0 }
            // Read *after* the park, because cancellation is what happens while the call is held.
            // Task-local, so this is the model's own `detailTask` being cancelled even though the
            // body is running on this actor's executor.
            if Task.isCancelled { cancelledFetchIds.append(id) }
        }
        guard let detail = details[id] else { throw APIError.rejected("no such capture") }
        return detail
    }

    func regenerateNotes(captureId: String) async throws -> RegenerationRequest {
        regenerateCalls.append(captureId)
        if parkedRegenerateId == captureId {
            parkedRegenerateId = nil
            regenerateHasArrived = true
            regenerateArrival?.resume()
            regenerateArrival = nil
            await withCheckedContinuation { parkedRegenerate = $0 }
        }
        if let regenerationError { throw regenerationError }
        return regeneration
    }
}

/// The Mac library's model: what it fetches, what it keeps when a fetch fails, and which lecture
/// it ends up showing when the user clicks faster than the network answers.
///
/// `@MainActor` because the model is, and the bundled harness constructs a `@MainActor` suite's
/// instance on the actor — see `runTestCase(onMainActor:)` in `Tests/Harness/XCTest.swift`.
@MainActor
final class LibraryModelTests: XCTestCase {

    // MARK: - Fixtures

    private static let mathFolder = Folder(
        id: "f_math", name: "MATH 2010", tint: .clay, captureCount: 9,
        createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0)
    )

    private static let physicsFolder = Folder(
        id: "f_phys", name: "PHYS 1401", captureCount: 7,
        createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0)
    )

    private static func summary(_ id: String, folderId: String? = "f_math") -> CaptureSummary {
        CaptureSummary(
            id: id, type: .lecture, title: "Lecture \(id)",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 5520,
            status: "ready", hasNotes: true, noteSummary: "An opening line.", folderId: folderId
        )
    }

    private static func sections(_ json: String) throws -> NoteSections {
        try JSONDecoder().decode(NoteSections.self, from: Data(json.utf8))
    }

    private static func detail(
        _ id: String,
        status: String = "ready",
        noteFailure: String? = nil,
        transcript: CaptureDetail.TranscriptBody? = CaptureDetail.TranscriptBody(
            fullText: "A radian is defined by arc length.", segments: [], engine: "parakeet-tdt-v3"
        ),
        notes: [NoteVersion] = []
    ) -> CaptureDetail {
        CaptureDetail(
            id: id, type: .lecture, title: "Radians and the unit circle",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 5520,
            status: status, hasNotes: !notes.isEmpty, noteFailure: noteFailure,
            folderId: "f_math", transcript: transcript, bookmarks: [], notes: notes
        )
    }

    // MARK: - Which slice of the library is asked for

    /// `.all` is passed through as `.all`, which is the only value that omits the query parameter:
    /// `FolderFilter.queryValue` answers nil for it, and `?folderId=` is `400 invalid_folder_id`
    /// rather than "everything". The *wire* half of this is already pinned on the URL by
    /// `CaptureEditingTests` and by `FolderFilter` itself; what this adds is that the model does
    /// not helpfully substitute something else on the way through — which is where the
    /// absent-versus-null trap has been sprung three times in this codebase.
    func testAllLecturesAsksForAllAndAFolderAsksForItsId() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder], captures: [Self.summary("cap_1")])
        let model = LibraryModel(reader: { fake })

        await model.load()
        // Hoisted out of the assertion: `XCTAssertEqual`'s arguments are non-async autoclosures,
        // so an `await` written inside one does not compile. Every actor read in this file is
        // bound to a `let` first, which is also how `SyncQueueTests` reads its fake.
        let afterLoad = await fake.requestedFilters
        XCTAssertEqual(afterLoad, [.all])

        await model.select(.folder("f_math"))
        let afterSelect = await fake.requestedFilters
        XCTAssertEqual(afterSelect, [.all, .folder("f_math")])
    }

    // MARK: - One pane's outage cannot blank the window

    /// The lecture list fails; the sidebar stays usable. One spinner for the whole window turns a
    /// partial outage into a blank screen, which is why there are three load states and not one.
    func testTheCaptureListFailingLeavesTheFolderListLoaded() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder, Self.physicsFolder])
        await fake.fail(captures: APIError.transport("The Internet connection appears to be offline."))
        let model = LibraryModel(reader: { fake })

        await model.load()

        XCTAssertEqual(model.folders.value?.count, 2)
        XCTAssertNotNil(model.captures.failure)
        // The reason is named, not generalised — "Could not reach the server" is the sentence the
        // user needs in a lecture hall, and Retry is the button beside it.
        XCTAssertEqual(
            model.captures.failure,
            "Could not reach the server: The Internet connection appears to be offline."
        )
    }

    /// The folder list fails; `All lectures` still works, because it does not depend on it.
    func testTheFolderListFailingStillLetsAllLecturesLoad() async {
        let fake = FakeLibraryReader()
        await fake.seed(captures: [Self.summary("cap_1"), Self.summary("cap_2")])
        await fake.fail(folders: APIError.server(503))
        let model = LibraryModel(reader: { fake })

        await model.load()

        XCTAssertNotNil(model.folders.failure)
        XCTAssertEqual(model.captures.value?.count, 2)
        // And the sidebar is not empty: `All lectures` is a row the model synthesises, not a row
        // the server sends, so the one view that always works keeps working.
        XCTAssertEqual(model.sidebarRows.map(\.id), ["all"])
    }

    /// "Empty" and "broken" are different screens, and this is the test that keeps them apart. A
    /// folder with nothing in it reaches `.loaded([])` and the pane says the folder is empty —
    /// not a spinner, not an error.
    func testAFolderWithNoCapturesIsLoadedAndEmpty() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder], captures: [])
        let model = LibraryModel(reader: { fake })

        await model.load()
        await model.select(.folder("f_math"))

        XCTAssertEqual(model.captures, .loaded([]))
        XCTAssertNil(model.captures.failure)
    }

    // MARK: - The sidebar

    /// `All lectures` carries **no count**, and that is a decision rather than an omission: no call
    /// returns one. Summing `captureCount` across folders omits unfiled captures, and counting the
    /// loaded page is exactly the mistake `Folder`'s doc comment warns about — it would report a
    /// 500-lecture library as however many made this page.
    ///
    /// A folder's tint comes from `displayTint` and never from the optional `tint`: a view that
    /// reaches for the optional has to remember the fallback, and the one that forgets paints a
    /// coloured folder as unfiled. `physicsFolder` has a nil `tint` on purpose, so a derived
    /// colour is what this asserts.
    func testTheSidebarPinsAllLecturesWithNoCountAndDerivesEveryTint() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder, Self.physicsFolder])
        let model = LibraryModel(reader: { fake })

        await model.load()

        XCTAssertEqual(model.sidebarRows.map(\.id), ["all", "f_math", "f_phys"])
        XCTAssertEqual(model.sidebarRows.first?.title, "All lectures")
        XCTAssertNil(model.sidebarRows.first?.count)
        XCTAssertNil(model.sidebarRows.first?.tint)
        XCTAssertEqual(model.sidebarRows[1].count, 9)
        XCTAssertEqual(model.sidebarRows[1].tint, .clay)
        XCTAssertEqual(model.sidebarRows[2].tint, FolderTint.derived(from: "f_phys"))
        XCTAssertNotEqual(model.sidebarRows[2].tint, FolderTint.none)
    }

    /// The list pane's heading, which *can* carry a count because a folder's is server-computed.
    func testTheListHeadingNamesTheFolderAndCountsOnlyWhenItCan() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder])
        let model = LibraryModel(reader: { fake })

        await model.load()
        XCTAssertEqual(model.listHeading, ListHeading(title: "All lectures", count: nil))

        await model.select(.folder("f_math"))
        XCTAssertEqual(model.listHeading, ListHeading(title: "MATH 2010", count: 9))
    }

    // MARK: - Clicking faster than the network answers

    /// Selecting B while A's fetch is in flight ends with **B** displayed.
    ///
    /// Without the guard the slowest response wins, and the symptom is a window that appears to
    /// pick a lecture at random under a slow connection — the single most confusing failure this
    /// screen can have, because nothing is broken and nothing says so.
    func testSelectingASecondLectureWhileTheFirstIsInFlightEndsOnTheSecond() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a"), Self.detail("cap_b")])
        await fake.park("cap_a")
        let model = LibraryModel(reader: { fake })

        let first = Task { await model.select(captureId: "cap_a") }
        await fake.waitForArrival()

        await model.select(captureId: "cap_b")
        XCTAssertEqual(model.detail.value?.id, "cap_b")

        // Let A's response arrive late. It must be dropped rather than overwrite B.
        await fake.release()
        await first.value

        XCTAssertEqual(model.detail.value?.id, "cap_b")
        let fetched = await fake.fetchedIds
        XCTAssertEqual(fetched, ["cap_a", "cap_b"])
    }

    /// The superseded fetch is actually cancelled, and this is the only test that says so.
    ///
    /// Deleting `detailTask?.cancel()` leaves every other assertion in this file green — the test
    /// above asserts the parked fetch *did* start, so the arrival guard alone decides which lecture
    /// ends up displayed. What the cancel buys is abandoning work nobody is waiting for, which in
    /// production is `URLSession` dropping the transfer; here it is observed as `Task.isCancelled`
    /// inside the held call, which is task-local and so is the model's own detail task.
    func testTheSupersededFetchIsCancelledRatherThanLeftRunning() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a"), Self.detail("cap_b")])
        await fake.park("cap_a")
        let model = LibraryModel(reader: { fake })

        let first = Task { await model.select(captureId: "cap_a") }
        await fake.waitForArrival()

        // Nothing is cancelled while A is the lecture the user asked for.
        let beforeSecondClick = await fake.cancelledFetchIds
        XCTAssertEqual(beforeSecondClick, [])

        await model.select(captureId: "cap_b")
        await fake.release()
        await first.value

        let cancelled = await fake.cancelledFetchIds
        XCTAssertEqual(cancelled, ["cap_a"])
    }

    /// Clicking a folder while `All lectures` is still loading keeps **the folder's** lectures.
    ///
    /// The mirror of the detail race, on the pane where it is likelier: opening the window fires
    /// the `.all` list, and a user who clicks MATH a moment later can easily be answered in the
    /// wrong order. Without `reloadCaptures`'s stale guard the late `.all` response lands under the
    /// MATH heading — the window showing one folder's name over another folder's rows, with
    /// nothing on screen admitting it.
    ///
    /// The two filters answer *different* lectures on purpose; a stale write that happened to
    /// return the same number of rows would otherwise pass.
    func testAFolderClickedDuringTheOpeningFetchKeepsItsOwnLectures() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder, Self.physicsFolder])
        await fake.answer(captures: [Self.summary("cap_all", folderId: nil)], for: .all)
        await fake.answer(captures: [Self.summary("cap_math")], for: .folder("f_math"))
        await fake.park(list: .all)
        let model = LibraryModel(reader: { fake })

        let opening = Task { await model.load() }
        await fake.waitForListArrival()

        // The click lands before `All lectures` has answered. MATH answers at once.
        await model.select(.folder("f_math"))
        XCTAssertEqual(model.captures.value?.map(\.id), ["cap_math"])

        // Now the opening fetch answers, late. Its rows must be dropped, not drawn.
        await fake.releaseList()
        await opening.value

        XCTAssertEqual(model.captures.value?.map(\.id), ["cap_math"])
        XCTAssertEqual(model.listHeading, ListHeading(title: "MATH 2010", count: 9))
        let requested = await fake.requestedFilters
        XCTAssertEqual(requested, [.all, .folder("f_math")])
    }

    /// Cancelling the task that called `load()` cancels the capture-list fetch it started.
    ///
    /// `load()` runs the two reads as `async let` children, so they inherit the caller's
    /// cancellation; two unstructured `Task`s, which is what this started as, would not. Production
    /// does not rely on it today — `WindowPresenter`'s `onShow` calls `load()` from an unstructured
    /// `Task` that nothing cancels, which is fine because the model lives for the process — so this
    /// pins the property for any caller that does cancel. Only the capture list is held here, so
    /// that is the one fetch this observes.
    func testCancellingTheCallerOfLoadCancelsTheCaptureListFetch() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder])
        await fake.park(list: .all)
        let model = LibraryModel(reader: { fake })

        let opening = Task { await model.load() }
        await fake.waitForListArrival()

        opening.cancel()
        await fake.releaseList()
        await opening.value

        let cancelled = await fake.cancelledFilters
        XCTAssertEqual(cancelled, [.all])
    }

    /// Changing folder closes the open lecture. Leaving it open would show a MATH note under a
    /// PHYS heading, which is a window lying about what the user is looking at.
    func testChangingFolderClearsTheOpenLecture() async {
        let fake = FakeLibraryReader()
        await fake.seed(
            folders: [Self.mathFolder, Self.physicsFolder],
            captures: [Self.summary("cap_a")], details: [Self.detail("cap_a")]
        )
        let model = LibraryModel(reader: { fake })

        await model.load()
        await model.select(captureId: "cap_a")
        XCTAssertEqual(model.detail.value?.id, "cap_a")

        await model.select(.folder("f_phys"))

        XCTAssertNil(model.selectedCaptureId)
        XCTAssertEqual(model.detail, .idle)
    }

    // MARK: - A lecture whose notes failed

    /// `noteFailure` non-nil **and** a non-empty `notes` array exposes both, and the detail is
    /// `.loaded` rather than `.failed`.
    ///
    /// `noteFailure` being the only difference between the screen before a failed regeneration and
    /// after one is documented on the field itself. A view that replaced the note with an error
    /// would destroy the thing the user came for, and a model that reported the fetch as failed
    /// would make that view the only possible one.
    func testANoteFailureIsNotALoadFailureAndKeepsThePreviousNote() async throws {
        let notes = [NoteVersion(
            id: "note_1",
            sections: try Self.sections(#"{"summary":"A radian is defined by arc length."}"#),
            model: "premium", generatedAt: Date(timeIntervalSince1970: 0)
        )]
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail(
            "cap_a",
            noteFailure: "Note generation did not succeed after several attempts.",
            notes: notes
        )])
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_a")

        XCTAssertTrue(model.detail.isLoaded)
        XCTAssertNotNil(model.detail.value?.noteFailure)
        XCTAssertEqual(model.detail.value?.notes.count, 1)
        XCTAssertEqual(model.detail.value?.latestNotes?.sections.summary,
                       "A radian is defined by arc length.")
    }

    // MARK: - The Transcript control

    /// `transcript == nil` leaves the control **disabled with a reason**, not absent. A control
    /// that disappears says nothing about why, and the two nil cases are different sentences.
    func testNoTranscriptDisablesTheControlWithAReasonRatherThanHidingIt() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [
            Self.detail("cap_ready", transcript: nil),
            Self.detail("cap_syncing", status: "syncing", transcript: nil),
            Self.detail("cap_whole"),
        ])
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_whole")
        XCTAssertEqual(model.transcript, .available)

        await model.select(captureId: "cap_syncing")
        XCTAssertEqual(
            model.transcript,
            .unavailable("The transcript has not arrived from this lecture yet.")
        )

        await model.select(captureId: "cap_ready")
        XCTAssertEqual(model.transcript, .unavailable("This lecture has no transcript."))
    }

    /// The control does not invite the user to open a lecture they have just opened.
    ///
    /// "Open a lecture to read its transcript." is right for an empty pane and wrong for every
    /// other state, and the wrong one is reachable on every slow click — which is exactly when the
    /// user is looking at it. `.failed` hands back the load failure, because the reason the
    /// transcript is out of reach is that the lecture did not open and that sentence already names
    /// why.
    func testTheTranscriptControlSaysTheLectureIsStillOpeningAndWhyItFailed() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a")])
        await fake.park("cap_a")
        let model = LibraryModel(reader: { fake })

        // The invitation is correct here, and only here.
        XCTAssertEqual(model.transcript, .unavailable("Open a lecture to read its transcript."))

        let opening = Task { await model.select(captureId: "cap_a") }
        await fake.waitForArrival()
        XCTAssertEqual(model.transcript, .unavailable("Still opening this lecture."))

        await fake.release()
        await opening.value
        XCTAssertEqual(model.transcript, .available)

        // A lecture that would not open names the reason instead.
        await model.select(captureId: "cap_missing")
        XCTAssertEqual(
            model.transcript,
            .unavailable("The server rejected this recording: no such capture")
        )
    }

    // MARK: - Regenerate

    /// `alreadyRunning: true` does **not** issue a second request.
    ///
    /// The server leaves an unfinished job alone, so a second press would cost a round trip and
    /// change nothing while the button claimed credit for a job it did not queue.
    func testRegenerateDoesNotFireTwiceWhenOneIsAlreadyRunning() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a")])
        await fake.answer(RegenerationRequest(model: nil, alreadyRunning: true))
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_a")
        await model.regenerate()
        await model.regenerate()

        let calls = await fake.regenerateCalls
        XCTAssertEqual(calls, ["cap_a"])
        XCTAssertEqual(model.regeneration, .alreadyRunning("A new version is already on the way."))
        XCTAssertFalse(model.canRegenerate)
    }

    /// The ordinary case: one request, the model the server named, and one refetch — no polling.
    func testRegenerateSaysWhichModelAndRefetchesOnce() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a")])
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_a")
        await model.regenerate()

        let calls = await fake.regenerateCalls
        XCTAssertEqual(calls, ["cap_a"])
        XCTAssertEqual(model.regeneration, .queued("A new version is coming, on premium."))
        // Two fetches: the selection, then the single refetch. A third would be polling, which
        // this window deliberately does not do.
        let fetched = await fake.fetchedIds
        XCTAssertEqual(fetched, ["cap_a", "cap_a"])
    }

    /// A second press while the first request is still on the wire does nothing.
    ///
    /// Distinct from the `.alreadyRunning` latch above, which closes the button *after* the server
    /// has answered. This is the window before any answer exists — a double-click, or an impatient
    /// second press — and `.requesting` is what closes the button through it. Nothing else in this
    /// file ever observes that state, so without this test the case could be deleted from
    /// `canRegenerate` and the suite would stay green.
    func testASecondPressWhileTheFirstRequestIsOnTheWireIsIgnored() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a")])
        await fake.parkRegenerate("cap_a")
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_a")
        XCTAssertTrue(model.canRegenerate)

        let pressed = Task { await model.regenerate() }
        await fake.waitForRegenerateArrival()

        XCTAssertEqual(model.regeneration, .requesting)
        XCTAssertEqual(model.regeneration.note, "Asking for a new version…")
        XCTAssertFalse(model.canRegenerate)

        await model.regenerate()

        await fake.releaseRegenerate()
        await pressed.value

        let calls = await fake.regenerateCalls
        XCTAssertEqual(calls, ["cap_a"])
        XCTAssertEqual(model.regeneration, .queued("A new version is coming, on premium."))
    }

    /// A Regenerate answer that arrives after the user opened another lecture is dropped.
    ///
    /// `select(captureId:)` resets `regeneration`, and without the arrival check the answer for A
    /// was written over that reset: B said "A new version is coming" about a job it never asked
    /// for, and its button stayed disabled because `.queued` latches. Same stale-write rule as
    /// every other fetch in the model, and no refetch of B is issued on A's behalf.
    func testARegenerateAnswerForAnotherLectureDoesNotLandOnTheOneNowOpen() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a"), Self.detail("cap_b")])
        await fake.parkRegenerate("cap_a")
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_a")
        let pressed = Task { await model.regenerate() }
        await fake.waitForRegenerateArrival()

        await model.select(captureId: "cap_b")
        await fake.releaseRegenerate()
        await pressed.value

        XCTAssertEqual(model.selectedCaptureId, "cap_b")
        XCTAssertEqual(model.detail.value?.id, "cap_b")
        XCTAssertEqual(model.regeneration, .idle)
        XCTAssertTrue(model.canRegenerate)
        let fetched = await fake.fetchedIds
        XCTAssertEqual(fetched, ["cap_a", "cap_b"])
    }

    /// The same for a Regenerate that fails: A's failure is not B's.
    func testARegenerateFailureForAnotherLectureDoesNotLandOnTheOneNowOpen() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a"), Self.detail("cap_b")])
        await fake.fail(regeneration: APIError.rejected("busy"))
        await fake.parkRegenerate("cap_a")
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_a")
        let pressed = Task { await model.regenerate() }
        await fake.waitForRegenerateArrival()

        await model.select(captureId: "cap_b")
        await fake.releaseRegenerate()
        await pressed.value

        XCTAssertEqual(model.selectedCaptureId, "cap_b")
        XCTAssertEqual(model.regeneration, .idle)
        XCTAssertTrue(model.canRegenerate)
    }

    // MARK: - Reopening the window

    /// Reopening re-reads the open note, so a regeneration that finished while the window was
    /// closed is on screen — without resetting the transcript toggle or the regeneration note.
    ///
    /// The model lives for the process, so the window reopens over the note it was closed on, and
    /// `load()` refreshes only the two lists. Without this the spec's "visible on the next open"
    /// after Regenerate was false: only clicking the lecture again showed the new version.
    func testRefreshingTheOpenLectureShowsTheNewNoteAndKeepsWhatTheUserHadOn() async throws {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a")])
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_a")
        await model.regenerate()
        model.isShowingTranscript = true
        XCTAssertEqual(model.detail.value?.notes.count, 0)

        // The job finishes while the window is closed.
        await fake.update(Self.detail("cap_a", notes: [NoteVersion(
            id: "note_2",
            sections: try Self.sections(#"{"summary":"The regenerated version."}"#),
            model: "premium", generatedAt: Date(timeIntervalSince1970: 60)
        )]))

        await model.refreshOpenLecture()

        XCTAssertEqual(model.detail.value?.latestNotes?.sections.summary, "The regenerated version.")
        XCTAssertTrue(model.isShowingTranscript)
        XCTAssertEqual(model.regeneration, .queued("A new version is coming, on premium."))
        XCTAssertEqual(model.selectedCaptureId, "cap_a")
    }

    /// A note that failed to open is fetched again on reopen, rather than greeting the user with
    /// the old failure.
    func testRefreshingTheOpenLectureRetriesOneThatFailed() async {
        let fake = FakeLibraryReader()
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_a")
        XCTAssertNotNil(model.detail.failure)

        await fake.update(Self.detail("cap_a"))
        await model.refreshOpenLecture()

        XCTAssertEqual(model.detail.value?.id, "cap_a")
    }

    /// With no lecture open there is nothing to re-read, and nothing is fetched.
    func testRefreshingWithNoLectureOpenFetchesNothing() async {
        let fake = FakeLibraryReader()
        let model = LibraryModel(reader: { fake })

        await model.refreshOpenLecture()

        let fetched = await fake.fetchedIds
        XCTAssertEqual(fetched, [])
        XCTAssertEqual(model.detail, .idle)
    }

    // MARK: - A Mac that was never registered

    /// No device key means no reader, and that is a named state rather than an empty window. The
    /// closure is asked per call precisely so this answer can change without relaunching.
    func testAnUnregisteredMacSaysSoInBothPanes() async {
        let model = LibraryModel(reader: { nil })

        await model.load()

        XCTAssertEqual(model.folders.failure, LibraryModel.notConnected)
        XCTAssertEqual(model.captures.failure, LibraryModel.notConnected)
    }

    // MARK: - Design D: Unfiled, and a card's colour

    /// D's sidebar lists Unfiled between `All lectures` and the folders. It is a slice of the
    /// library like any folder, so it asks the server for exactly that slice.
    func testSelectingUnfiledAsksForTheUnfiledSlice() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder], captures: [Self.summary("cap_1", folderId: nil)])
        let model = LibraryModel(reader: { fake })
        await model.load()

        await model.select(.unfiled)

        let filters = await fake.requestedFilters
        XCTAssertEqual(filters.last, .unfiled)
        XCTAssertEqual(model.selection, .unfiled)
        XCTAssertEqual(model.listHeading, ListHeading(title: "Unfiled", count: nil))
    }

    /// The Unfiled row is lilac's tint (`.none`) and has no count: no call returns one. It is its
    /// own property so `sidebarRows` stays `All lectures` plus what the server sent.
    func testTheUnfiledRowHasTheUnfiledTintAndNoCount() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder])
        let model = LibraryModel(reader: { fake })
        await model.load()

        XCTAssertEqual(model.unfiledRow.title, "Unfiled")
        XCTAssertEqual(model.unfiledRow.tint, FolderTint.none)
        XCTAssertNil(model.unfiledRow.count)
        XCTAssertEqual(model.unfiledRow.selection, .unfiled)
        XCTAssertEqual(model.sidebarRows.map(\.id), ["all", "f_math"])
    }

    /// The Folder Owns the Colour Rule: a card is drawn in its folder's stored tint, the derived
    /// one when nothing was chosen, and the unfiled tint when it has no folder.
    func testACardTakesItsFoldersTint() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder, Self.physicsFolder])
        let model = LibraryModel(reader: { fake })
        await model.load()

        XCTAssertEqual(model.folderTint(for: "f_math"), .clay)
        XCTAssertEqual(model.folderTint(for: "f_phys"), FolderTint.derived(from: "f_phys"))
        XCTAssertEqual(model.folderTint(for: nil), FolderTint.none)
    }

    /// Before the folder list arrives (or after it failed) a filed lecture still gets a folder
    /// colour, never the unfiled one: the derived tint is what an unchosen folder shows anyway.
    func testACardWhoseFolderIsUnknownIsNotDrawnAsUnfiled() async {
        let fake = FakeLibraryReader()
        await fake.fail(folders: APIError.server(503))
        let model = LibraryModel(reader: { fake })
        await model.load()

        XCTAssertEqual(model.folderTint(for: "f_math"), FolderTint.derived(from: "f_math"))
        XCTAssertNotEqual(model.folderTint(for: "f_math"), FolderTint.none)
    }

    /// The model's own sentence for an unregistered Mac is what the views recognise it by.
    func testNotConnectedIsRecognisedFromTheModelsOwnSentence() {
        XCTAssertTrue(LibraryModel.isNotConnected(LibraryModel.notConnected))
        XCTAssertFalse(LibraryModel.isNotConnected("Could not reach the server: timed out"))
        XCTAssertFalse(LibraryModel.isNotConnected(nil))
    }

    /// Regenerate says what is already happening: a version on its way from this window, or one
    /// the server is already writing.
    func testAVersionOnItsWayIsRunning() async {
        let fake = FakeLibraryReader()
        await fake.seed(captures: [Self.summary("cap_1")], details: [Self.detail("cap_1")])
        let model = LibraryModel(reader: { fake })
        await model.load()
        await model.select(captureId: "cap_1")
        XCTAssertFalse(model.isWritingNotes)

        await model.regenerate()

        XCTAssertTrue(model.isWritingNotes)
    }

    func testALectureTheServerIsStillWritingUpIsRunning() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_1", status: "generating")])
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_1")

        XCTAssertTrue(model.isWritingNotes)
    }
}
