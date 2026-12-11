import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// A fake Drive API: what each route answers, and what was asked of it.
///
/// An actor for the reason `FakeLibraryReader` is one: the model's background tasks call it while
/// the test body reads it. Every method is implemented, as `DriveExporting` requires, and records
/// its call by name so a test can assert the order the model asked in.
private actor FakeDrive: DriveExporting {

    var connection: GoogleConnection?
    var connectionError: (any Error)?
    var sessions: [String: GoogleSessionResult] = [:]
    var folders: [DriveFolderRef] = []
    var pairs: [FolderMapping] = []
    var active: [ExportRunSummary] = []
    var startError: (any Error)?
    var runs: [String: ExportRunDetail] = [:]
    /// What `startExport` answers, by capture id for single runs, or `bulk`.
    var startAnswers: [String: ExportRunSummary] = [:]
    /// What `setDefaultFolder` and the connection become after a pick or a connect trip.
    var connectionAfterTrip: GoogleConnection?

    private(set) var calls: [String] = []
    /// `driveFolders()` and `mappings()` throw: a read that fails after reconnecting.
    var failsFolderReads = false
    private(set) var startedRequests: [ExportRequest] = []
    private(set) var createdFolders: [(name: String, parent: String, mapFolderId: String?)] = []

    func seed(
        connection: GoogleConnection? = nil, connectionError: (any Error)? = nil,
        connectionAfterTrip: GoogleConnection? = nil
    ) {
        self.connection = connection
        self.connectionError = connectionError
        self.connectionAfterTrip = connectionAfterTrip
    }

    func seedSession(_ id: String, _ result: GoogleSessionResult) { sessions[id] = result }
    func seedRun(_ detail: ExportRunDetail) { runs[detail.run.id] = detail }
    func seedStart(_ key: String, _ run: ExportRunSummary) { startAnswers[key] = run }
    func seedStartError(_ error: (any Error)?) { startError = error }
    func seedPairs(_ pairs: [FolderMapping]) { self.pairs = pairs }

    func googleConnection() async throws -> GoogleConnection? {
        calls.append("connection")
        if let connectionError { throw connectionError }
        let answer = connection
        if holdsNextConnection {
            holdsNextConnection = false
            // Answer as of the call, but only once the test lets it land.
            await withCheckedContinuation { connectionGate = $0 }
        }
        return answer
    }

    /// The next `googleConnection()` waits until `releaseConnection()`: a slow reply.
    private var holdsNextConnection = false
    private var connectionGate: CheckedContinuation<Void, Never>?
    func holdNextConnection() { holdsNextConnection = true }
    var isHoldingConnection: Bool { connectionGate != nil }
    func releaseConnection() {
        connectionGate?.resume()
        connectionGate = nil
    }

    func startGoogleConnect() async throws -> GoogleAuthStart {
        calls.append("connect")
        return Self.start("s_connect")
    }

    func googleSession(id: String) async throws -> GoogleSessionResult {
        calls.append("session:\(id)")
        let result = sessions[id] ?? GoogleSessionResult(status: .pending, error: nil, folders: [])
        if result.status == .ok, let after = connectionAfterTrip { connection = after }
        return result
    }

    func disconnectGoogle() async throws -> GoogleDisconnection {
        calls.append("disconnect")
        connection = nil
        return GoogleDisconnection(disconnected: true, revoked: true, cancelledRuns: 0)
    }

    func setDefaultFolder(ref: String) async throws -> GoogleConnection {
        calls.append("default:\(ref)")
        let folder = folders.first { $0.id == ref }
        let c = GoogleConnection(
            status: .active, email: connection?.email ?? "a@example.com",
            connectedAt: Date(timeIntervalSince1970: 0), defaultFolder: folder
        )
        connection = c
        return c
    }

    func startPicker(target: PickTarget, multiple: Bool) async throws -> GoogleAuthStart {
        switch target {
        case .defaultFolder: calls.append("pick:default"); return Self.start("s_pick_default")
        case .mapping(let id): calls.append("pick:mapping:\(id)"); return Self.start("s_pick_map")
        case .destination: calls.append("pick:destination"); return Self.start("s_pick_dest")
        }
    }

    func driveFolders() async throws -> [DriveFolderRef] {
        calls.append("folders")
        if failsFolderReads { throw APIError.rejected("unavailable") }
        return folders
    }

    func createDriveFolder(
        name: String, parent: String, requestId: UUID, mapFolderId: String?
    ) async throws -> DriveFolderRef {
        calls.append("create:\(name)")
        createdFolders.append((name, parent, mapFolderId))
        let folder = DriveFolderSettingsFixtures.ref("d_\(name)", name)
        folders.append(folder)
        if let mapFolderId {
            pairs.append(FolderMapping(folderId: mapFolderId, folderName: name, driveFolder: folder))
        }
        return folder
    }

    func mappings() async throws -> [FolderMapping] {
        calls.append("mappings")
        if failsFolderReads { throw APIError.rejected("unavailable") }
        return pairs
    }

    func setMapping(folderId: String, ref: String) async throws -> DriveFolderRef {
        calls.append("map:\(folderId):\(ref)")
        let folder = folders.first { $0.id == ref }!
        pairs.removeAll { $0.folderId == folderId }
        pairs.append(FolderMapping(folderId: folderId, folderName: folderId, driveFolder: folder))
        return folder
    }

    func removeMapping(folderId: String) async throws -> Bool {
        calls.append("unmap:\(folderId)")
        pairs.removeAll { $0.folderId == folderId }
        return true
    }

    func startExport(_ request: ExportRequest) async throws -> ExportRunSummary {
        calls.append("start")
        startedRequests.append(request)
        if let startError { throw startError }
        switch request.kind {
        case .bulk: return startAnswers["bulk"]!
        case .single(let id): return startAnswers[id]!
        }
    }

    func activeExports() async throws -> [ExportRunSummary] {
        calls.append("active")
        return active
    }

    func export(id: String, items: ExportItemFilter) async throws -> ExportRunDetail {
        calls.append("export:\(id)")
        guard let detail = runs[id] else { throw APIError.rejected("not_found") }
        return detail
    }

    func runExports() async throws -> ExportDrainReport {
        ExportDrainReport(steps: 0, active: 0, runs: [])
    }

    func retryExport(id: String, itemIds: [String]?) async throws -> ExportRunSummary {
        calls.append("retry:\(id)")
        return runs[id]!.run
    }

    func cancelExport(id: String) async throws -> ExportRunSummary {
        calls.append("cancel:\(id)")
        return runs[id]!.run
    }

    func captureExports(captureId: String) async throws -> [CaptureExportLocation] {
        calls.append("locations:\(captureId)")
        return []
    }

    private static func start(_ id: String) -> GoogleAuthStart {
        GoogleAuthStart(
            sessionId: id, authorizeUrl: URL(string: "https://accounts.example/\(id)")!,
            callbackScheme: "murmur"
        )
    }
}

/// The library half: only the folder list and one folder's lectures are asked for.
private struct FakeLibrary: LibraryReading {
    var folders: [Folder] = []
    var captures: [CaptureSummary] = []

    func listFolders() async throws -> [Folder] { folders }
    func listCaptures(in filter: FolderFilter) async throws -> [CaptureSummary] { captures }
    func fetchCapture(id: String) async throws -> CaptureDetail { throw APIError.rejected("unused") }
    func regenerateNotes(captureId: String) async throws -> RegenerationRequest {
        throw APIError.rejected("unused")
    }
}

enum DriveFolderSettingsFixtures {
    static func ref(_ id: String, _ name: String) -> DriveFolderRef {
        DriveFolderRef(
            id: id, driveFolderId: "g_\(id)", name: name,
            url: URL(string: "https://drive.google.com/drive/folders/g_\(id)")!, origin: .picked
        )
    }
}

@MainActor
final class DriveSettingsModelTests: XCTestCase {

    private typealias F = DriveFolderSettingsFixtures

    private static let notes = F.ref("d_notes", "Murmur Notes")

    private static func connection(
        _ status: GoogleConnectionStatus = .active, folder: DriveFolderRef? = notes
    ) -> GoogleConnection {
        GoogleConnection(
            status: status, email: "student@example.com",
            connectedAt: Date(timeIntervalSince1970: 0), defaultFolder: folder
        )
    }

    private static func counts(
        total: Int, done: Int = 0, unchanged: Int = 0, skipped: Int = 0, failed: Int = 0
    ) -> ExportRunSummary.Counts {
        ExportRunSummary.Counts(
            total: total, pending: total - done - skipped - failed, running: 0, done: done,
            unchanged: unchanged, skipped: skipped, failed: failed
        )
    }

    private static func run(
        _ id: String, kind: ExportKind = .bulk, status: ExportRunStatus = .finished,
        counts: ExportRunSummary.Counts, active: Bool = false
    ) -> ExportRunSummary {
        ExportRunSummary(
            id: id, kind: kind, mode: kind == .bulk ? .mirror : .single, status: status,
            createdAt: Date(timeIntervalSince1970: 0), finishedAt: nil, destination: notes,
            counts: counts, error: nil, nextPollMs: active ? 2_000 : nil
        )
    }

    private static func item(
        _ id: String, status: ExportItemStatus, code: ExportErrorCode? = nil
    ) -> ExportItemSummary {
        ExportItemSummary(
            id: id, captureId: "c_\(id)", title: "Lecture \(id)", folderName: nil, status: status,
            outcome: status == .done ? .created : nil,
            error: code.map { ExportError(code: $0, message: DriveExportText.message(for: $0)) },
            docUrl: nil
        )
    }

    private static func lecture(_ id: String, type: CaptureType = .lecture) -> CaptureSummary {
        CaptureSummary(
            id: id, type: type, title: "Lecture \(id)", startedAt: Date(timeIntervalSince1970: 0),
            durationSeconds: 60, status: "ready", hasNotes: true, noteSummary: nil, folderId: "f_math"
        )
    }

    private static let math = Folder(
        id: "f_math", name: "MATH 2010", tint: .clay, captureCount: 3,
        createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0)
    )

    /// The URLs the browser was asked to open, in order.
    private var opened: [URL] = []

    private func makeModel(
        _ drive: FakeDrive?, library: FakeLibrary = FakeLibrary()
    ) -> DriveSettingsModel {
        DriveSettingsModel(
            api: { drive },
            library: { library },
            authenticate: { [weak self] url, scheme in
                XCTAssertEqual(scheme, "murmur")
                self?.opened.append(url)
                return nil
            },
            // No real waiting: the fake answers every run as finished on the first poll.
            makeDriver: { ExportProgressDriver(api: $0, sleep: { _ in }) }
        )
    }

    // MARK: - What the tab shows before anything is pressed

    func testAnUnregisteredMacSaysSoAndAsksNothing() async {
        let model = makeModel(nil)
        await model.refresh()
        XCTAssertEqual(model.connection, .notEnrolled)
    }

    /// A `503` is the deployment's problem, and the tab says that rather than offering a Connect
    /// button that cannot work.
    func testAnUnconfiguredServerIsItsOwnState() async {
        let drive = FakeDrive()
        await drive.seed(connectionError: APIError.notConfigured("GOOGLE_CLIENT_ID"))
        let model = makeModel(drive)
        await model.refresh()
        XCTAssertEqual(model.connection, .notConfigured)
        XCTAssertEqual(
            DriveSettingsModel.sentence(for: APIError.notConfigured("X")),
            "Google Drive export isn't set up on this server yet."
        )
    }

    /// The model is shared with the Library window. A reply read with the old device key that
    /// lands after this Mac was disconnected (and refreshed) must not bring the old account back.
    func testALateReplyFromBeforeAnEnrolmentChangeIsDropped() async throws {
        let old = FakeDrive()
        await old.seed(connection: Self.connection())
        await old.holdNextConnection()
        var current: FakeDrive? = old
        let model = DriveSettingsModel(
            api: { current },
            library: { FakeLibrary() },
            authenticate: { _, _ in nil },
            makeDriver: { ExportProgressDriver(api: $0, sleep: { _ in }) }
        )

        let slow = Task { await model.refresh() }
        for _ in 0..<200 where await !old.isHoldingConnection { await Task.yield() }
        let holding = await old.isHoldingConnection
        XCTAssertTrue(holding)

        // The Mac is disconnected and the Drive section refreshes for the new enrolment.
        current = nil
        await model.refresh()
        XCTAssertEqual(model.connection, .notEnrolled)

        await old.releaseConnection()
        await slow.value
        XCTAssertEqual(model.connection, .notEnrolled)
        XCTAssertTrue(model.driveFolders.isEmpty)
        XCTAssertTrue(model.mappings.isEmpty)
        let calls = await old.calls
        XCTAssertEqual(calls, ["connection"], "the stale refresh must not go on to read folders")
    }

    /// Everything the model holds was read with this Mac's device key. When the key goes away
    /// (the Mac is disconnected), all of it goes too and the old export stops being followed, so
    /// reconnecting starts clean: the new account's run is found, and pairings from before do
    /// not come back when its reads fail.
    func testDisconnectingTheMacForgetsTheAccountAndReconnectingStartsClean() async throws {
        let old = FakeDrive()
        await old.seed(connection: Self.connection())
        await old.seedFolders([Self.notes])
        await old.seedPairs([FolderMapping(folderId: "f_math", folderName: "MATH 2010", driveFolder: Self.notes)])
        // Still running whenever it is asked, so its follower would poll for ever.
        let oldRun = Self.run("r_old", status: .running, counts: Self.counts(total: 10, done: 2), active: true)
        await old.seedActive([oldRun])
        await old.seedRun(ExportRunDetail(run: oldRun, items: []))

        var current: FakeDrive? = old
        let model = DriveSettingsModel(
            api: { current },
            library: { FakeLibrary(folders: [Self.math]) },
            authenticate: { _, _ in nil },
            makeDriver: { ExportProgressDriver(api: $0, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) }) }
        )
        await model.refresh()
        XCTAssertEqual(model.progress?.counts.total, 10)
        XCTAssertFalse(model.mappings.isEmpty)
        XCTAssertFalse(model.driveFolders.isEmpty)
        XCTAssertFalse(model.murmurFolders.isEmpty)

        // Disconnect this Mac.
        current = nil
        await model.refresh()
        XCTAssertEqual(model.connection, .notEnrolled)
        XCTAssertNil(model.progress)
        XCTAssertNil(model.sidebarFooter)
        XCTAssertEqual(model.singleExport, .idle)
        XCTAssertTrue(model.mappings.isEmpty)
        XCTAssertTrue(model.driveFolders.isEmpty)
        XCTAssertTrue(model.murmurFolders.isEmpty)

        // The old export's follower has stopped asking with the old key.
        try await Task.sleep(for: .milliseconds(30))
        let before = await old.calls.count
        try await Task.sleep(for: .milliseconds(60))
        let after = await old.calls.count
        XCTAssertEqual(before, after, "the old follower is still polling")

        // Reconnect, to an account whose folder reads fail and which has its own run going.
        let new = FakeDrive()
        await new.seed(connection: Self.connection())
        await new.seedFailingFolderReads()
        let newRun = Self.run("r_new", status: .running, counts: Self.counts(total: 7, done: 1), active: true)
        await new.seedActive([newRun])
        await new.seedRun(ExportRunDetail(run: Self.run("r_new", counts: Self.counts(total: 7, done: 7)), items: []))
        current = new
        await model.refresh()

        XCTAssertTrue(model.mappings.isEmpty, "pairings from before the disconnect came back")
        XCTAssertTrue(model.driveFolders.isEmpty)
        XCTAssertNil(model.mapping(for: "f_math"))
        guard model.progress?.counts.total == 7 else {
            // Settling would wait on the old follower for ever.
            return XCTFail("the new account's run was not discovered: \(String(describing: model.progress))")
        }
        await model.settle()
        XCTAssertEqual(model.progress?.counts.done, 7)
        let newCalls = await new.calls
        XCTAssertTrue(newCalls.contains("export:r_new"))
        let oldCalls = await old.calls
        XCTAssertFalse(oldCalls.contains("export:r_new"))
    }

    func testNoConnectionIsNotConnected() async {
        let drive = FakeDrive()
        let model = makeModel(drive)
        await model.refresh()
        XCTAssertEqual(model.connection, .notConnected)
        XCTAssertFalse(model.canExport)
    }

    func testARefusedKeyIsNeedsReconnect() async {
        let drive = FakeDrive()
        let c = Self.connection(.needsReconnect)
        await drive.seed(connection: c)
        let model = makeModel(drive)
        await model.refresh()
        XCTAssertEqual(model.connection, .needsReconnect(c))
        XCTAssertFalse(model.canExport)
    }

    // MARK: - Connecting

    /// Connect, then straight to "Choose a default folder" when the account has none. The
    /// outcome is read from the session route, not the callback URL (which the fake browser
    /// does not even return).
    func testConnectingWithNoDefaultFolderGoesToChooseADefault() async {
        let drive = FakeDrive()
        await drive.seed(connectionAfterTrip: Self.connection(folder: nil))
        await drive.seedSession("s_connect", GoogleSessionResult(status: .ok, error: nil, folders: []))
        let model = makeModel(drive)
        await model.refresh()

        await model.connect()

        XCTAssertEqual(opened.map(\.absoluteString), ["https://accounts.example/s_connect"])
        let calls = await drive.calls
        XCTAssertTrue(calls.contains("session:s_connect"))
        XCTAssertEqual(model.connection, .connected(Self.connection(folder: nil)))
        XCTAssertTrue(model.needsDefaultFolder)
        XCTAssertFalse(model.isWorking)
    }

    /// Closing the browser is not a failure: nothing changes and nothing is said.
    func testClosingTheBrowserChangesNothing() async {
        let drive = FakeDrive()
        await drive.seedSession("s_connect", GoogleSessionResult(status: .cancelled, error: nil, folders: []))
        let model = makeModel(drive)
        await model.refresh()
        await model.connect()
        XCTAssertEqual(model.connection, .notConnected)
        XCTAssertNil(model.notice)
    }

    /// A session that ended in an error shows the server's sentence as sent.
    func testASessionErrorShowsTheServersSentence() async {
        let drive = FakeDrive()
        await drive.seedSession("s_connect", GoogleSessionResult(
            status: .error, error: ExportError(code: .sessionExpired, message: "That took too long. Try again."),
            folders: []
        ))
        let model = makeModel(drive)
        await model.refresh()
        await model.connect()
        XCTAssertEqual(model.notice, "That took too long. Try again.")
        XCTAssertEqual(model.connection, .notConnected)
    }

    /// "Connect again" with the same account: the tab is connected again.
    func testReconnectingClearsNeedsReconnect() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection(.needsReconnect), connectionAfterTrip: Self.connection())
        await drive.seedSession("s_connect", GoogleSessionResult(status: .ok, error: nil, folders: []))
        let model = makeModel(drive)
        await model.refresh()
        await model.connect()
        XCTAssertEqual(model.connection, .connected(Self.connection()))
        XCTAssertTrue(model.canExport)
    }

    // MARK: - The default folder

    func testChoosingADefaultWithThePickerReadsTheConnectionAgain() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection(folder: nil), connectionAfterTrip: Self.connection())
        await drive.seedSession("s_pick_default", GoogleSessionResult(status: .ok, error: nil, folders: [Self.notes]))
        let model = makeModel(drive)
        await model.refresh()
        XCTAssertTrue(model.needsDefaultFolder)

        await model.chooseDefaultFolder()

        XCTAssertFalse(model.needsDefaultFolder)
        XCTAssertEqual(model.defaultFolder, Self.notes)
        let calls = await drive.calls
        XCTAssertTrue(calls.contains("pick:default"))
    }

    /// "Make a “Murmur” folder in My Drive": created under `root`, then made the default.
    func testMakingAMurmurFolderCreatesItInMyDriveAndMakesItTheDefault() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection(folder: nil))
        let model = makeModel(drive)
        await model.refresh()

        await model.makeMurmurFolder()

        let created = await drive.createdFolders
        XCTAssertEqual(created.map(\.name), ["Murmur"])
        XCTAssertEqual(created.map(\.parent), ["root"])
        XCTAssertEqual(created.first?.mapFolderId, nil)
        XCTAssertEqual(model.defaultFolder?.name, "Murmur")
        XCTAssertFalse(model.needsDefaultFolder)
    }

    // MARK: - Disconnecting

    func testDisconnectingForgetsTheConnectionAndItsPairings() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection())
        await drive.seedPairs([FolderMapping(folderId: "f_math", folderName: "MATH", driveFolder: Self.notes)])
        let model = makeModel(drive)
        await model.refresh()
        XCTAssertEqual(model.mappings.count, 1)

        await model.disconnect()

        XCTAssertEqual(model.connection, .notConnected)
        XCTAssertTrue(model.mappings.isEmpty)
        XCTAssertNil(model.progress)
    }

    // MARK: - Pairing

    /// "Create “MATH 2010” in Murmur Notes": one request, under the default, saved as the pairing.
    func testCreatingAPairingMakesTheFolderUnderTheDefaultAndPairsIt() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection())
        let model = makeModel(drive)
        await model.refresh()

        await model.createMapping(folderId: "f_math", name: "MATH 2010")

        let created = await drive.createdFolders
        XCTAssertEqual(created.first?.parent, "d_notes")
        XCTAssertEqual(created.first?.mapFolderId, "f_math")
        XCTAssertEqual(model.mapping(for: "f_math")?.driveFolder.name, "MATH 2010")
        XCTAssertEqual(model.defaultDestination(forFolderId: "f_math")?.name, "MATH 2010")
        XCTAssertEqual(model.defaultDestination(forFolderId: "f_other"), Self.notes)
    }

    func testPutInTheDefaultRemovesThePairing() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection())
        await drive.seedPairs([FolderMapping(folderId: "f_math", folderName: "MATH", driveFolder: Self.notes)])
        let model = makeModel(drive)
        await model.refresh()

        await model.removeMapping(folderId: "f_math")

        XCTAssertNil(model.mapping(for: "f_math"))
        let calls = await drive.calls
        XCTAssertTrue(calls.contains("unmap:f_math"))
    }

    // MARK: - Exporting everything

    /// Map mode sends `unmapped`; the run is followed to the end and its lists are read then.
    func testExportAllFollowsTheRunAndReadsItsFailures() async throws {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection())
        let started = Self.run("r1", status: .pending, counts: Self.counts(total: 3), active: true)
        await drive.seedStart("bulk", started)
        await drive.seedRun(ExportRunDetail(
            run: Self.run("r1", counts: Self.counts(total: 3, done: 1, skipped: 1, failed: 1)),
            items: [
                Self.item("a", status: .done),
                Self.item("b", status: .skipped, code: .notesNotReady),
                Self.item("c", status: .failed, code: .driveUnavailable),
            ]
        ))
        let model = makeModel(drive)
        await model.refresh()

        await model.startExportAll(mode: .map, destination: nil, unmapped: .skip, includeTranscript: true)
        XCTAssertEqual(model.progress?.scope, .all)
        await model.settle()

        let requests = await drive.startedRequests
        XCTAssertEqual(requests, [.bulk(mode: .map, unmapped: .skip, includeTranscript: true)])
        let progress = try XCTUnwrap(model.progress)
        XCTAssertFalse(progress.isActive)
        XCTAssertEqual(progress.failed.map(\.id), ["c"])
        XCTAssertEqual(progress.skipped.map(\.id), ["b"])
        XCTAssertEqual(progress.countsLine, "Done 1 · Unchanged 0 · Skipped 1 · Failed 1")
        XCTAssertNil(model.sidebarFooter)
    }

    /// Mirror mode never sends `unmapped`, whatever the sheet's map-mode choice was.
    func testMirrorModeSendsNoUnmappedChoice() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection())
        await drive.seedStart("bulk", Self.run("r1", counts: Self.counts(total: 0)))
        await drive.seedRun(ExportRunDetail(run: Self.run("r1", counts: Self.counts(total: 0)), items: []))
        let model = makeModel(drive)
        await model.refresh()
        await model.startExportAll(mode: .mirror, destination: Self.notes, unmapped: .skip, includeTranscript: false)
        await model.settle()
        let requests = await drive.startedRequests
        XCTAssertEqual(requests, [.bulk(mode: .mirror, destination: "d_notes")])
    }

    /// A second bulk export opens the one already running instead of failing.
    func testAnExportAlreadyRunningIsOpened() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection())
        await drive.seedStartError(DriveAPIError.conflict(code: .exportInProgress, runId: "r_old"))
        await drive.seedRun(ExportRunDetail(run: Self.run("r_old", counts: Self.counts(total: 5, done: 5)), items: []))
        let model = makeModel(drive)
        await model.refresh()

        await model.startExportAll(mode: .mirror, destination: nil, unmapped: .default, includeTranscript: false)
        await model.settle()

        XCTAssertNil(model.notice)
        XCTAssertEqual(model.progress?.counts.total, 5)
        let calls = await drive.calls
        XCTAssertTrue(calls.contains("export:r_old"))
    }

    /// An active run found on refresh is picked up, which is how an export carries on after
    /// Murmur was quit mid-way.
    func testAnActiveRunIsResumedOnRefresh() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection())
        let running = Self.run("r2", status: .running, counts: Self.counts(total: 10, done: 4), active: true)
        await drive.seedActive([running])
        await drive.seedRun(ExportRunDetail(run: Self.run("r2", counts: Self.counts(total: 10, done: 10)), items: []))
        let model = makeModel(drive)

        await model.refresh()
        XCTAssertEqual(model.sidebarFooter, "Exporting to Drive · 4 of 10")
        await model.settle()

        XCTAssertEqual(model.progress?.counts.done, 10)
        XCTAssertNil(model.sidebarFooter)
    }

    /// At launch, before any Drive screen opens: an export left going when Murmur quit carries on,
    /// and nothing but the active runs is read.
    func testResumingAtLaunchFollowsAnActiveRunAndReadsNothingElse() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection())
        let running = Self.run("r3", status: .running, counts: Self.counts(total: 6, done: 1), active: true)
        await drive.seedActive([running])
        await drive.seedRun(ExportRunDetail(run: Self.run("r3", counts: Self.counts(total: 6, done: 6)), items: []))
        let model = makeModel(drive)

        await model.resumeActiveExports()
        XCTAssertEqual(model.sidebarFooter, "Exporting to Drive · 1 of 6")
        await model.settle()
        XCTAssertEqual(model.progress?.counts.done, 6)
        let calls = await drive.calls
        XCTAssertFalse(calls.contains("connection"), "launch read the connection: \(calls)")
    }

    /// An unregistered Mac has no client, so launch asks nothing.
    func testResumingAtLaunchOnAnUnregisteredMacDoesNothing() async {
        let model = makeModel(nil)
        await model.resumeActiveExports()
        XCTAssertNil(model.progress)
    }

    // MARK: - Exporting one folder

    /// One single-lecture run per lecture, dictation left out, summed into one progress.
    func testExportingAFolderRunsOneLectureAtATimeAndSumsThem() async throws {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection())
        for id in ["l1", "l2"] {
            await drive.seedStart(id, Self.run("r_\(id)", kind: .single, status: .pending, counts: Self.counts(total: 1), active: true))
        }
        await drive.seedRun(ExportRunDetail(
            run: Self.run("r_l1", kind: .single, counts: Self.counts(total: 1, done: 1, unchanged: 1)),
            items: [Self.item("i1", status: .done)]
        ))
        await drive.seedRun(ExportRunDetail(
            run: Self.run("r_l2", kind: .single, counts: Self.counts(total: 1, failed: 1)),
            items: [Self.item("i2", status: .failed, code: .storageFull)]
        ))
        let library = FakeLibrary(
            folders: [Self.math],
            captures: [Self.lecture("l1"), Self.lecture("d1", type: .dictation), Self.lecture("l2")]
        )
        let model = makeModel(drive, library: library)
        await model.refresh()

        await model.startExportFolder(Self.math, includeTranscript: false)
        await model.settle()

        let requests = await drive.startedRequests
        XCTAssertEqual(requests, [.single(captureId: "l1"), .single(captureId: "l2")])
        let progress = try XCTUnwrap(model.progress)
        XCTAssertEqual(progress.scope, .folder(name: "MATH 2010"))
        XCTAssertFalse(progress.isActive)
        XCTAssertEqual(progress.progressTitle, "2 of 2")
        XCTAssertEqual(progress.countsLine, "Done 0 · Unchanged 1 · Skipped 0 · Failed 1")
        XCTAssertEqual(progress.failed.map(\.id), ["i2"])

        // "Try these again" retries the run the failure came from, and nothing else.
        await drive.seedRun(ExportRunDetail(
            run: Self.run("r_l2", kind: .single, counts: Self.counts(total: 1, done: 1)),
            items: [Self.item("i2", status: .done)]
        ))
        await model.retryFailed()
        await model.settle()
        let calls = await drive.calls
        XCTAssertEqual(calls.filter { $0.hasPrefix("retry:") }, ["retry:r_l2"])
        XCTAssertEqual(model.progress?.failed, [])
        XCTAssertEqual(model.progress?.countsLine, "Done 1 · Unchanged 1 · Skipped 0 · Failed 0")
    }

    // MARK: - Exporting one lecture

    func testASingleExportReportsItsItem() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection())
        await drive.seedStart("c1", Self.run("r_s", kind: .single, status: .pending, counts: Self.counts(total: 1), active: true))
        await drive.seedRun(ExportRunDetail(
            run: Self.run("r_s", kind: .single, counts: Self.counts(total: 1, done: 1)),
            items: [Self.item("s", status: .done)]
        ))
        let model = makeModel(drive)
        await model.refresh()
        let other = F.ref("d_other", "Other")

        await model.startSingleExport(captureId: "c1", destination: other, includeTranscript: true)
        await model.settle()

        let requests = await drive.startedRequests
        XCTAssertEqual(requests, [.single(captureId: "c1", destination: "d_other", includeTranscript: true)])
        XCTAssertEqual(model.singleExport, .finished(Self.item("s", status: .done)))
    }

    func testASingleExportThatFailsSaysWhy() async {
        let drive = FakeDrive()
        await drive.seed(connection: Self.connection())
        await drive.seedStart("c1", Self.run("r_s", kind: .single, status: .pending, counts: Self.counts(total: 1), active: true))
        await drive.seedRun(ExportRunDetail(
            run: Self.run("r_s", kind: .single, counts: Self.counts(total: 1, failed: 1)),
            items: [Self.item("s", status: .failed, code: .rateLimited)]
        ))
        let model = makeModel(drive)
        await model.refresh()
        await model.startSingleExport(captureId: "c1", destination: nil, includeTranscript: false)
        await model.settle()
        XCTAssertEqual(model.singleExport, .failed(DriveExportText.message(for: .rateLimited)))
    }

    // MARK: - The Library's "In Drive" line

    /// Asked for the open lecture only when the popover asks, and forgotten on the next selection.
    func testTheLibraryReadsTheOpenLecturesDriveLocationsOnRequest() async {
        let drive = FakeDrive()
        let library = LibraryModel(reader: { FakeLibrary() }, drive: { drive })
        await library.select(captureId: "c1")
        XCTAssertEqual(library.exportLocations, .idle)

        await library.refreshExportLocations()
        XCTAssertEqual(library.exportLocations, .loaded([]))
        let calls = await drive.calls
        XCTAssertEqual(calls, ["locations:c1"])

        await library.select(captureId: "c2")
        XCTAssertEqual(library.exportLocations, .idle)
    }

    /// A reader that is not also a Drive client (every library test's fake) leaves Drive out.
    func testALibraryWithNoDriveClientSaysTheMacIsNotConnected() async {
        let library = LibraryModel(reader: { FakeLibrary() })
        await library.select(captureId: "c1")
        await library.refreshExportLocations()
        XCTAssertEqual(library.exportLocations, .failed(LibraryModel.notConnected))
    }
}

private extension FakeDrive {
    func seedActive(_ runs: [ExportRunSummary]) { active = runs }
    func seedFolders(_ folders: [DriveFolderRef]) { self.folders = folders }
    func seedFailingFolderReads() { failsFolderReads = true }
}
