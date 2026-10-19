import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// A fake library reader: the four reads, what they answer, and what was asked of them.
///
/// An `actor` for the reason `SyncQueueTests.FakeClient` is one — it is mutated from inside tasks
/// the model owns and read from the test body — and it records calls because *which call was made,
/// with which filter* is most of what there is to assert about a model whose job is fetching.
///
/// `park(_:)` / `waitForArrival()` / `release()` exist for one test: selecting a second lecture
/// while the first is still in flight. Without a gate that test is a sleep, and a sleep is a test
/// that passes on a fast machine.
private actor FakeLibraryReader: LibraryReading {

    var folders: [Folder] = []
    var folderError: (any Error)?
    var captures: [CaptureSummary] = []
    var captureError: (any Error)?
    var details: [String: CaptureDetail] = [:]
    var regeneration = RegenerationRequest(model: "premium", alreadyRunning: false)
    var regenerationError: (any Error)?

    private(set) var requestedFilters: [FolderFilter] = []
    private(set) var fetchedIds: [String] = []
    private(set) var regenerateCalls: [String] = []

    private var parkedId: String?
    private var parked: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?
    private var hasArrived = false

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

    // MARK: - LibraryReading

    func listFolders() async throws -> [Folder] {
        if let folderError { throw folderError }
        return folders
    }

    func listCaptures(in filter: FolderFilter) async throws -> [CaptureSummary] {
        requestedFilters.append(filter)
        if let captureError { throw captureError }
        return captures
    }

    func fetchCapture(id: String) async throws -> CaptureDetail {
        fetchedIds.append(id)
        if parkedId == id {
            hasArrived = true
            arrival?.resume()
            arrival = nil
            await withCheckedContinuation { parked = $0 }
        }
        guard let detail = details[id] else { throw APIError.rejected("no such capture") }
        return detail
    }

    func regenerateNotes(captureId: String) async throws -> RegenerationRequest {
        regenerateCalls.append(captureId)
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

    // MARK: - A Mac that was never registered

    /// No device key means no reader, and that is a named state rather than an empty window. The
    /// closure is asked per call precisely so this answer can change without relaunching.
    func testAnUnregisteredMacSaysSoInBothPanes() async {
        let model = LibraryModel(reader: { nil })

        await model.load()

        XCTAssertEqual(model.folders.failure, LibraryModel.notConnected)
        XCTAssertEqual(model.captures.failure, LibraryModel.notConnected)
    }
}
