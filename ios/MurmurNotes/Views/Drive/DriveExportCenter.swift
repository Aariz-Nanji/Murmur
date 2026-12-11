import Foundation
import MurmurKit
import Observation

/// The iPhone's one view of Google Drive export: the connection, and every run it is following.
///
/// One shared object rather than state in each screen, because the same facts appear in four
/// places (Settings, the export sheet, the progress sheet and a lecture's screen) and a run started
/// from one has to show its progress in another. It is also the one owner of the
/// `ExportProgressDriver`, so there is never more than one loop draining the same run.
///
/// **Exports advance only while Murmur is open** (the approved decision). `MurmurNotesApp` calls
/// `resumeOnForeground()` when the scene becomes active and `pause()` when it leaves; the server
/// keeps the run, so nothing is lost while it is paused.
///
/// Everything goes through `DriveExporting`, so the screens can be driven by a fake in previews
/// and in the debug-only demo (`DriveDemo`), with no network.
@MainActor
@Observable
final class DriveExportCenter {

    static let shared = DriveExportCenter()

    enum Availability: Equatable {
        /// Not asked yet, or being asked.
        case unknown
        case ready
        /// The server answered `503 not_configured`.
        case notConfigured
        /// The connection could not be read. The sentence says why.
        case unreachable(String)
    }

    private(set) var availability: Availability = .unknown
    /// Nil both before the first answer and when no account is connected; `availability` says which.
    private(set) var connection: GoogleConnection?
    /// The latest summary of every run this phone has seen, by id.
    private(set) var runs: [String: ExportRunSummary] = [:]
    /// The bulk run that is still active, if there is one. There can be at most one per user.
    private(set) var activeBulkRunId: String?
    /// True while a browser trip or a connection or pairing change is in flight, so buttons can't
    /// double-fire. Held from before a change's first request until its reload has landed.
    var isBusy: Bool { gate.isHeld }
    @ObservationIgnored private let gate = DriveMutationGate()

    /// Runs this phone has asked the server to stop and is still reconciling (re-reading until
    /// nothing is being written), so every screen showing the run says "Stopping…" together.
    private(set) var stopping: Set<String> = []
    /// How each run stopped here settled, once it has. Read by the progress sheet.
    private(set) var stopOutcomes: [String: DriveStopLogic.Settlement] = [:]

    /// This user's pairings, and the Drive folders Murmur may write to. Read by `loadDriveFolders`.
    private(set) var mappings: [FolderMapping] = []
    private(set) var knownFolders: [DriveFolderRef] = []

    var activeBulkRun: ExportRunSummary? { activeBulkRunId.flatMap { runs[$0] } }

    func mapping(for folderId: String?) -> FolderMapping? {
        guard let folderId else { return nil }
        return mappings.first { $0.folderId == folderId }
    }

    // MARK: - Seams

    /// The API, or nil when this phone has no device key.
    @ObservationIgnored var makeAPI: @MainActor () -> (any DriveExporting)? = {
        guard let key = DeviceEnrolment.deviceKey else { return nil }
        return MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
    }

    /// The browser trip. Replaced only by the debug demo, which has no Google to visit.
    @ObservationIgnored var authenticate: @MainActor (URL) async -> URL? = { url in
        await GoogleAuthSession().run(authorizeUrl: url)
    }

    /// The Murmur side of an export: folders, and how many lectures there are to send.
    @ObservationIgnored var loadLibrary: @MainActor () async throws -> DriveLibrarySnapshot = {
        guard let key = DeviceEnrolment.deviceKey else { return DriveLibrarySnapshot(folders: [], lectureCount: nil) }
        let client = MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        async let folders = client.listFolders()
        // Only lectures and meetings are exported (the server's prepare step); dictation is not.
        let captures = try? await client.listCaptures(in: .all)
        let lectures = captures?.filter { $0.type != .dictation }.count
        // Thrown, not answered as no folders: "Folders in Drive" shows a failed load with Retry
        // rather than "No folders yet", and the export sheet keeps what it had.
        return DriveLibrarySnapshot(folders: try await folders, lectureCount: lectures)
    }

    // MARK: - The API and its driver

    @ObservationIgnored private var apiCache: (any DriveExporting)?
    @ObservationIgnored private var driverCache: ExportProgressDriver?
    /// One task per followed run. The token stops a task that was replaced from clearing its
    /// replacement's entry when it finally ends.
    @ObservationIgnored private var watchers: [String: (token: UUID, task: Task<Void, Never>)] = [:]

    var api: (any DriveExporting)? {
        if let apiCache { return apiCache }
        apiCache = makeAPI()
        return apiCache
    }

    private var driver: ExportProgressDriver? {
        if let driverCache { return driverCache }
        guard let api else { return nil }
        let made = ExportProgressDriver(api: api)
        driverCache = made
        return made
    }

    /// Forget the API and everything learned through it: the device key changed.
    func reset() {
        for watcher in watchers.values { watcher.task.cancel() }
        watchers = [:]
        let old = driverCache
        Task { await old?.stopAll() }
        apiCache = nil
        driverCache = nil
        availability = .unknown
        connection = nil
        runs = [:]
        activeBulkRunId = nil
        stopping = []
        stopOutcomes = [:]
        mappings = []
        knownFolders = []
    }

    // MARK: - Connection

    /// Read the connection and any active runs.
    ///
    /// Fenced like `loadDriveFolders`: if a change (connect, disconnect, a new default folder)
    /// started while this read was in flight, its answer and its error are both dropped, because
    /// the change has already published the newer connection.
    func refresh() async {
        guard let api else { return }
        let token = gate.readToken()
        do {
            let read = try await api.googleConnection()
            guard let read = gate.admit(token, read) else { return }
            connection = read
            availability = .ready
        } catch {
            guard gate.admit(token, DriveReadFailure(DriveErrorText.describe(error))) != nil else { return }
            availability = DriveErrorText.isNotConfigured(error)
                ? .notConfigured : .unreachable(DriveErrorText.describe(error))
            return
        }
        await followActiveRuns()
    }

    /// Connect a Google account. Answers an error sentence, or nil when it worked or the person
    /// closed the sheet (which is not an error, and says nothing).
    func connect() async -> String? {
        guard let api else { return nil }
        return await gate.run { () -> String? in
            do {
                let start = try await api.startGoogleConnect()
                return await finishTrip(start, api: api).error
            } catch {
                return note(error)
            }
        } ?? nil
    }

    /// Open Google's picker. Answers the folders picked (empty if none) or an error sentence.
    func pick(_ target: PickTarget) async -> (folders: [DriveFolderRef], error: String?) {
        await gate.run { await pickTrip(target) } ?? ([], nil)
    }

    /// The picker trip itself, for a caller already holding the gate.
    private func pickTrip(_ target: PickTarget) async -> (folders: [DriveFolderRef], error: String?) {
        guard let api else { return ([], nil) }
        do {
            let start = try await api.startPicker(target: target)
            return await finishTrip(start, api: api)
        } catch {
            return ([], note(error))
        }
    }

    /// The browser, then the authenticated answer, which is the only thing acted on.
    private func finishTrip(_ start: GoogleAuthStart, api: any DriveExporting) async -> (folders: [DriveFolderRef], error: String?) {
        _ = await authenticate(start.authorizeUrl)
        do {
            // The session id we were given, not the one in the redirect: the redirect is a hint
            // that the browser is done, and anything on the phone could have opened it.
            let result = try await api.googleSession(id: start.sessionId)
            switch result.status {
            case .ok:
                connection = try await api.googleConnection()
                availability = .ready
                return (result.folders, nil)
            case .error:
                return ([], result.error.map(DriveExportText.display) ?? DriveExportText.message(for: .unknown))
            case .cancelled, .pending, .unknownValue:
                // Closed the sheet, or declined on Google's page. Nothing happened, so nothing is said.
                return ([], nil)
            }
        } catch {
            return ([], note(error))
        }
    }

    func disconnect() async -> String? {
        guard let api else { return nil }
        return await gate.run { () -> String? in
            do {
                _ = try await api.disconnectGoogle()
                connection = nil
                mappings = []
                knownFolders = []
                // Disconnecting cancels the user's runs on the server.
                await stopFollowingAll()
                return nil
            } catch {
                return note(error)
            }
        } ?? nil
    }

    func setDefaultFolder(_ folder: DriveFolderRef) async -> String? {
        guard let api else { return nil }
        return await gate.run { () -> String? in
            do {
                connection = try await api.setDefaultFolder(ref: folder.id)
                return nil
            } catch {
                return note(error)
            }
        } ?? nil
    }

    /// "Make a “Murmur” folder in My Drive", then make it the default.
    ///
    /// `requestId` is the caller's, held for as long as its screen is up: a second tap after a
    /// timeout is the same request, and the server answers it with the same folder.
    func makeMurmurFolder(requestId: UUID) async -> String? {
        guard let api else { return nil }
        return await gate.run { () -> String? in
            do {
                let folder = try await api.createDriveFolder(
                    name: DriveExportText.murmurFolderName, parent: DriveFolderRef.myDriveParent,
                    requestId: requestId, mapFolderId: nil
                )
                connection = try await api.setDefaultFolder(ref: folder.id)
                return nil
            } catch {
                return note(error)
            }
        } ?? nil
    }

    // MARK: - Drive folders and pairings

    /// A screen's own reload. Its answer is dropped if a change started meanwhile (or is still in
    /// flight): that change's reload brings the newer pairings, and this one would put the old
    /// ones back.
    func loadDriveFolders() async -> String? {
        guard api != nil else { return nil }
        let token = gate.readToken()
        return await fetchDriveFolders(apply: { [gate] in gate.mayApply(token) })
    }

    /// The reload at the end of a change, made while the change still holds the gate. Its error
    /// is the change's to report.
    private func reloadDriveFolders() async -> String? {
        await fetchDriveFolders(apply: { true })
    }

    /// `apply` fences both the answer and the error: a stale failure says nothing.
    private func fetchDriveFolders(apply: () -> Bool) async -> String? {
        guard let api else { return nil }
        do {
            async let pairs = api.mappings()
            async let folders = api.driveFolders()
            let (newMappings, newFolders) = try await (pairs, folders)
            guard apply() else { return nil }
            mappings = newMappings
            knownFolders = newFolders
            return nil
        } catch {
            guard apply() else { return nil }
            return note(error)
        }
    }

    /// Pair a Murmur folder with a folder chosen in Google's picker.
    func pairWithPicker(folderId: String) async -> String? {
        await gate.run { () -> String? in
            let picked = await pickTrip(.mapping(folderId: folderId))
            guard picked.error == nil else { return picked.error }
            return DriveMutationGate.outcome(write: nil, reload: await reloadDriveFolders())
        } ?? nil
    }

    /// Pair a Murmur folder with one Murmur already knows about.
    func pair(folderId: String, with driveFolder: DriveFolderRef) async -> String? {
        guard let api else { return nil }
        return await gate.run { () -> String? in
            do {
                _ = try await api.setMapping(folderId: folderId, ref: driveFolder.id)
                return DriveMutationGate.outcome(write: nil, reload: await reloadDriveFolders())
            } catch {
                return note(error)
            }
        } ?? nil
    }

    /// "Create “Math” in Murmur Notes": a new Drive folder named after the Murmur one, under
    /// `parent` (My Drive when nil), saved as its pairing in the same request.
    func createAndPair(folder: Folder, in parent: DriveFolderRef?, requestId: UUID) async -> String? {
        guard let api else { return nil }
        return await gate.run { () -> String? in
            do {
                _ = try await api.createDriveFolder(
                    name: folder.name, parent: parent?.id ?? DriveFolderRef.myDriveParent,
                    requestId: requestId, mapFolderId: folder.id
                )
                return DriveMutationGate.outcome(write: nil, reload: await reloadDriveFolders())
            } catch {
                return note(error)
            }
        } ?? nil
    }

    /// "Put in Murmur Notes": remove the pairing, so the folder's lectures go to the destination.
    func unpair(folderId: String) async -> String? {
        guard let api else { return nil }
        return await gate.run { () -> String? in
            do {
                _ = try await api.removeMapping(folderId: folderId)
                return DriveMutationGate.outcome(write: nil, reload: await reloadDriveFolders())
            } catch {
                return note(error)
            }
        } ?? nil
    }

    /// Record what an error says about the server as a whole, and answer its sentence.
    private func note(_ error: any Error) -> String {
        if DriveErrorText.isNotConfigured(error) { availability = .notConfigured }
        return DriveErrorText.describe(error)
    }

    // MARK: - Runs

    /// Start an export. A second bulk export is refused with the run already going, which is
    /// opened instead: the answer's `runId` is the run to show.
    func start(_ request: ExportRequest) async -> Result<String, StartFailure> {
        guard let api else { return .failure(.message(DriveExportText.message(for: .notConnected))) }
        do {
            let run = try await api.startExport(request)
            publish(run)
            follow(runId: run.id)
            return .success(run.id)
        } catch let DriveAPIError.conflict(code, runId) {
            if code == .exportInProgress, let runId {
                activeBulkRunId = runId
                follow(runId: runId)
                return .success(runId)
            }
            return .failure(code == .noDefaultFolder ? .needsDefaultFolder : .message(DriveExportText.message(for: code)))
        } catch {
            return .failure(.message(note(error)))
        }
    }

    enum StartFailure: Error, Equatable {
        case needsDefaultFolder
        case message(String)
    }

    /// Retry the failed items (or a failed run). Answers an error sentence or nil.
    func retry(runId: String) async -> String? {
        guard let api else { return nil }
        do {
            let run = try await api.retryExport(id: runId)
            // A retry makes a stopped run active again on purpose.
            stopOutcomes[runId] = nil
            publish(run)
            follow(runId: runId)
            return nil
        } catch {
            return note(error)
        }
    }

    /// Stop a run: any status that holds it open, a paused one included. Answers an error sentence
    /// or nil.
    ///
    /// The cancel is published at once, so the bulk slot and every screen showing the run move
    /// together. The server can still be writing one lecture when it answers (it finishes that
    /// Drive call and records it as done afterwards), so the run is re-read until nothing is being
    /// written before the outcome is set; until then `stopping` holds the run.
    func cancel(runId: String) async -> String? {
        guard let api, !stopping.contains(runId) else { return nil }
        // `api` is held across the waits below, and `reset()` empties this object when the
        // device key changes. Once the fence no longer holds, this stop sends nothing more and
        // writes nothing here: what it would publish is the previous enrolment's.
        let fence = AccountFence()
        stopping.insert(runId)
        stopOutcomes[runId] = nil
        defer { if fence.holds { stopping.remove(runId) } }
        do {
            let answered = try await api.cancelExport(id: runId)
            guard fence.holds else { return nil }
            publish(answered)
            let result = try await DriveStopLogic.reconcile(
                first: answered,
                snapshot: Self.stopSnapshot,
                maxReads: 8,
                holds: { fence.holds },
                read: { try await api.export(id: runId, items: .failed).run },
                wait: { try await Task.sleep(for: .milliseconds(1_500)) }
            )
            publish(result.run)
            stopOutcomes[runId] = result.settlement
            return nil
        } catch is DriveStopLogic.Abandoned {
            return nil
        } catch {
            guard fence.holds else { return nil }
            // What the server last said stays on screen; the run is read again on the next poll.
            if let last = runs[runId] {
                stopOutcomes[runId] = DriveStopLogic.settlement(of: Self.stopSnapshot(last))
            }
            return note(error)
        }
    }

    static func stopSnapshot(_ run: ExportRunSummary) -> DriveStopLogic.Snapshot {
        DriveStopLogic.Snapshot(status: run.status.rawValue, isActive: run.isActive, running: run.counts.running)
    }

    /// One read of the run and the items under `filter`. Also publishes the summary.
    func detail(runId: String, items filter: ExportItemFilter) async throws -> ExportRunDetail? {
        guard let api else { return nil }
        let detail = try await api.export(id: runId, items: filter)
        publish(detail.run)
        return detail
    }

    /// Keep `runs[runId]` current until the run stops, through the shared driver.
    func follow(runId: String) {
        guard watchers[runId] == nil, let driver else { return }
        let token = UUID()
        let task = Task { [weak self] in
            let stream = await driver.follow(runId: runId)
            for await summary in stream {
                self?.publish(summary)
            }
            if self?.watchers[runId]?.token == token { self?.watchers[runId] = nil }
        }
        watchers[runId] = (token, task)
    }

    private func publish(_ run: ExportRunSummary) {
        // A poll that left before the cancel can answer after it, still "running".
        // Only a Stop in flight or one the server confirmed: after a failed or ineffective Stop the
        // run is still going, and its polls must keep the progress moving.
        let stoppedHere = DriveStopLogic.suppressesActivePolls(
            isStopping: stopping.contains(run.id), outcome: stopOutcomes[run.id]
        )
        guard DriveStopLogic.accepts(incomingIsActive: run.isActive, stoppedHere: stoppedHere) else { return }
        runs[run.id] = run
        if run.kind == .bulk {
            if run.isActive {
                activeBulkRunId = run.id
            } else if activeBulkRunId == run.id {
                // Kept in `runs`, so an open progress sheet still shows how it ended; only the
                // "running now" pointer is cleared.
                activeBulkRunId = nil
            }
        }
    }

    /// Fenced like the connection read: Disconnect cancels the user's runs and stops following
    /// them, so a list of active runs that was requested before it (or while it was in flight)
    /// must not publish those runs again or start following them.
    private func followActiveRuns() async {
        guard let api else { return }
        guard let active = await gate.read({ try await api.activeExports() }) else { return }
        for run in active where run.isActive {
            publish(run)
            follow(runId: run.id)
        }
    }

    // MARK: - Foreground and background

    /// The scene became active: pick up any run that was going when Murmur was last open.
    func resumeOnForeground() async {
        guard api != nil else { return }
        await driver?.resumeActive()
        // Runs this phone was showing and that were still going when it left.
        for run in runs.values where run.isActive { follow(runId: run.id) }
        if availability == .unknown || connection != nil {
            await refresh()
        } else {
            await followActiveRuns()
        }
    }

    /// The scene went to the background. iOS would suspend the loops anyway; stopping them says
    /// so, rather than leaving a request to time out half-way through a suspension.
    func pause() async {
        await stopFollowingAll()
    }

    private func stopFollowingAll() async {
        for watcher in watchers.values { watcher.task.cancel() }
        watchers = [:]
        await driverCache?.stopAll()
    }
}

/// What the export sheet needs from the Murmur side.
struct DriveLibrarySnapshot: Sendable {
    var folders: [Folder]
    /// Nil until counted, or when the count could not be read.
    var lectureCount: Int?
}
