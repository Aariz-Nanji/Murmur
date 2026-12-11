import Foundation
import MurmurKit
import Observation

/// What the Mac knows about this user's Google Drive export, and every action the Drive tab, the
/// Library window and the menu command can take on it.
///
/// **No SwiftUI and no AppKit here**, for the reason `LibraryModel` gives: a model whose state is
/// expressed in view types is a model nothing checks. The browser trip is injected as a closure
/// (`authenticate`), so `DriveSettingsModelTests` drives connect, pick and reconnect with no
/// window and no network; `GoogleAuthSession` is the production closure.
///
/// ### One model for the process
///
/// The Settings tab, the Library window and the menu command all show the same connection and the
/// same run, so they share `DriveSettingsModel.shared` (built in `DriveExportShared.swift`). Two
/// models would each follow the run and double the polling.
///
/// ### The server is the authority
///
/// After every browser trip the model asks `googleSession(id:)` and acts on that answer, never on
/// the callback URL's query: anything on the Mac can open a `murmur://` URL. After every change it
/// re-reads the connection rather than patching its copy, because the connection is shared with
/// the phone and may have moved under it.
@Observable
@MainActor
public final class DriveSettingsModel {

    /// The Google side of the account, as the Drive tab draws it.
    public enum Connection: Equatable, Sendable {
        /// Not asked yet.
        case unknown
        case loading
        /// This Mac has no device key, so there is no account to ask about.
        case notEnrolled
        /// The deployment answered `503 not_configured`. Nothing the person does here fixes it.
        case notConfigured
        case notConnected
        case connected(GoogleConnection)
        /// Google refused the stored key. Docs already exported stay; "Connect again" carries on.
        case needsReconnect(GoogleConnection)
        case failed(String)

        public var googleConnection: GoogleConnection? {
            switch self {
            case .connected(let c), .needsReconnect(let c): return c
            default: return nil
            }
        }
    }

    /// What one export shows on its progress sheet. A bulk run maps onto this directly; a folder
    /// export, which the API runs as one single-lecture run per lecture, is summed into it.
    public struct Progress: Equatable, Sendable {
        public enum Scope: Equatable, Sendable {
            case all
            case folder(name: String)
        }

        public var scope: Scope
        public var status: ExportRunStatus
        public var counts: ExportRunSummary.Counts
        public var destination: DriveFolderRef?
        /// Run-level only.
        public var error: ExportError?
        public var failed: [ExportItemSummary]
        public var skipped: [ExportItemSummary]
        /// Whether the export is still going, by the server's own answer (`nextPollMs`).
        public var isActive: Bool

        public var progressTitle: String { DriveExportText.progressTitle(for: counts) }
        public var countsLine: String { DriveExportText.countsLine(counts) }
        public var isPausedForReconnect: Bool { status == .pausedReconnect }
    }

    /// The single-lecture export's state, for the toolbar popover.
    public enum SingleExport: Equatable, Sendable {
        case idle
        case running(ExportRunSummary)
        case finished(ExportItemSummary?)
        case failed(String)
    }

    /// Which choice applies to Murmur folders with no pairing, in map mode. The API takes one
    /// answer for all of them (`unmapped`), so the sheet asks once rather than per folder.
    public typealias Unmapped = ExportRequest.Unmapped

    /// The browser trip: open `url`, listen for `scheme`, answer the URL it ended on, or nil if
    /// the person closed it. What it answers is only a hint; see the type's comment.
    public typealias Authenticate = @MainActor (_ url: URL, _ scheme: String) async -> URL?

    public private(set) var connection: Connection = .unknown
    public private(set) var driveFolders: [DriveFolderRef] = []
    public private(set) var mappings: [FolderMapping] = []
    /// Murmur's folders, for the pairing table and map mode.
    public private(set) var murmurFolders: [Folder] = []
    /// A request or a browser trip is in flight; the buttons that would start another are off.
    public private(set) var isWorking = false
    /// The last failure, as a sentence to show. Cleared by the next action.
    public private(set) var notice: String?

    /// The bulk or folder export the progress sheet and the sidebar footer show, or nil.
    public private(set) var progress: Progress?
    public private(set) var singleExport: SingleExport = .idle

    /// Asks the Library window to show the export sheet (the menu command) or the progress sheet.
    /// Separate from anything the Settings tab presents, so one request never opens two sheets.
    public var librarySheet: LibrarySheet?

    public enum LibrarySheet: String, Identifiable, Sendable {
        case exportAll
        case progress
        public var id: String { rawValue }
    }

    // MARK: - Derived

    /// Connected with no default folder: the tab goes straight to "Choose a default folder".
    public var needsDefaultFolder: Bool {
        if case .connected(let c) = connection { return c.defaultFolder == nil }
        return false
    }

    public var defaultFolder: DriveFolderRef? { connection.googleConnection?.defaultFolder }

    public var canExport: Bool {
        if case .connected(let c) = connection { return c.defaultFolder != nil }
        return false
    }

    /// The pairing for a Murmur folder, if it has one.
    public func mapping(for folderId: String) -> FolderMapping? {
        mappings.first { $0.folderId == folderId }
    }

    /// The Library sidebar's footer while an export is moving: "Exporting to Drive · 37 of 214".
    public var sidebarFooter: String? {
        guard let progress, progress.isActive else { return nil }
        return DriveExportText.sidebarFooter(for: progress.counts)
    }

    // MARK: - Dependencies

    private let api: @MainActor () -> (any DriveExporting)?
    private let library: @MainActor () -> (any LibraryReading)?
    private let authenticate: Authenticate
    private let makeDriver: @Sendable (any DriveExporting) -> ExportProgressDriver

    /// Built on first use and dropped when the account goes away, so a re-enrolled Mac does not
    /// keep polling with the key it had before.
    @ObservationIgnored private var driver: ExportProgressDriver?
    @ObservationIgnored private var followTask: Task<Void, Never>?
    @ObservationIgnored private var singleTask: Task<Void, Never>?
    /// Which run each folder-export item came from, so "Try these again" retries the right run.
    @ObservationIgnored private var runForItem: [String: String] = [:]
    /// The bulk run `progress` describes, when it describes one.
    @ObservationIgnored private var activeBulkRunId: String?
    /// Counts `refresh()` calls, so a reply from an older one is dropped. See `refresh()`.
    @ObservationIgnored private var refreshGeneration = 0
    /// Moves on each time this Mac's device key goes away (`forgetAccount()`), so an answer read
    /// with the key from before is dropped. See `sameAccount()`.
    @ObservationIgnored private var accountEpoch = 0

    public init(
        api: @escaping @MainActor () -> (any DriveExporting)?,
        library: @escaping @MainActor () -> (any LibraryReading)?,
        authenticate: @escaping Authenticate,
        makeDriver: @escaping @Sendable (any DriveExporting) -> ExportProgressDriver = {
            ExportProgressDriver(api: $0)
        }
    ) {
        self.api = api
        self.library = library
        self.authenticate = authenticate
        self.makeDriver = makeDriver
    }

    // MARK: - Reading

    /// The connection, then (when connected) folders, pairings and any active run.
    ///
    /// What the Drive tab and the Library window call when they appear. Picking up an active run
    /// here is how an export that was going when Murmur quit carries on: exports advance only
    /// while the app is open.
    ///
    /// Only the newest refresh lands. One started before this Mac was connected or disconnected
    /// read with the device key it had then, and its reply can arrive after a later refresh has
    /// answered; each step after an `await` checks it is still the newest and drops its answer
    /// otherwise.
    public func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let sameAccount = sameAccount()
        let isCurrent = { [weak self] in self?.refreshGeneration == generation && sameAccount() }
        guard let api = api() else {
            forgetAccount()
            return
        }
        if connection.googleConnection == nil { connection = .loading }
        do {
            try await readConnection(api, isCurrent: isCurrent)
        } catch {
            if isCurrent() { land(error) }
            return
        }
        guard isCurrent(), connection.googleConnection != nil else { return }
        await readFoldersAndMappings(api, isCurrent: isCurrent)
        guard isCurrent() else { return }
        if progress == nil || progress?.isActive == false {
            await resumeActiveRun(api, isCurrent: isCurrent)
        }
    }

    /// At launch: carry on with an export that was going when Murmur quit, without waiting for the
    /// Drive tab or the Library to open. Reads only the active runs; the connection and folders are
    /// read when a Drive screen appears. Quiet on failure (an unregistered Mac, no network, an
    /// unconfigured server): the next `refresh()` tries again.
    public func resumeActiveExports() async {
        guard let api = api() else { return }
        guard progress == nil || progress?.isActive == false else { return }
        await resumeActiveRun(api, isCurrent: sameAccount())
    }

    private func readConnection(
        _ api: any DriveExporting, isCurrent: () -> Bool
    ) async throws {
        let answer = try await api.googleConnection()
        guard isCurrent() else { return }
        switch answer {
        case nil:
            connection = .notConnected
            driveFolders = []
            mappings = []
        case let c? where c.status == .needsReconnect:
            connection = .needsReconnect(c)
        case let c?:
            connection = .connected(c)
        }
    }

    private func readFoldersAndMappings(
        _ api: any DriveExporting, isCurrent: () -> Bool
    ) async {
        // Each read lands on its own, as in `LibraryModel.load()`: a pairing list that fails must
        // not blank the folder list beside it.
        if let folders = try? await api.driveFolders(), isCurrent() { driveFolders = folders }
        if let pairs = try? await api.mappings(), isCurrent() { mappings = pairs }
        if let reader = library(), let folders = try? await reader.listFolders(), isCurrent() {
            murmurFolders = folders
        }
    }

    private func resumeActiveRun(
        _ api: any DriveExporting, isCurrent: () -> Bool
    ) async {
        guard let runs = try? await api.activeExports(), isCurrent(),
              let run = runs.first(where: { $0.kind == .bulk && $0.isActive })
        else { return }
        progress = Self.progress(from: run, scope: .all)
        follow(runId: run.id)
    }

    // MARK: - Connecting

    /// "Connect Google Drive", and "Connect again" after Google refused the stored key.
    ///
    /// Reconnecting the same account moves a paused run back to running on the server, so a
    /// paused run is followed again afterwards.
    public func connect() async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        let isCurrent = sameAccount()
        guard await trip(api, isCurrent: isCurrent, start: { try await api.startGoogleConnect() }) != nil
        else { return }
        do { try await readConnection(api, isCurrent: isCurrent) } catch {
            if isCurrent() { land(error) }
            return
        }
        guard isCurrent() else { return }
        await readFoldersAndMappings(api, isCurrent: isCurrent)
        guard isCurrent() else { return }
        // A paused run being followed carries on by itself: the driver keeps polling it, and
        // starts draining again when the server moves it back to running. Only a paused run
        // nobody is following yet needs picking up.
        if progress?.isActive != true {
            await resumeActiveRun(api, isCurrent: isCurrent)
        }
    }

    /// "Disconnect", after the person has confirmed it. Docs already in Drive stay there.
    public func disconnect() async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        let isCurrent = sameAccount()
        do {
            _ = try await api.disconnectGoogle()
        } catch {
            if isCurrent() { land(error) }
            return
        }
        guard isCurrent() else { return }
        stopFollowing()
        progress = nil
        singleExport = .idle
        connection = .notConnected
        driveFolders = []
        mappings = []
    }

    // MARK: - The default folder

    /// "Choose a Drive folder…" for the default: Google's Picker, then the connection again.
    public func chooseDefaultFolder() async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        let isCurrent = sameAccount()
        guard await trip(api, isCurrent: isCurrent, start: { try await api.startPicker(target: .defaultFolder) }) != nil
        else { return }
        await reread(api, isCurrent: isCurrent)
    }

    /// "Make a “Murmur” folder in My Drive".
    ///
    /// One `requestId` for the whole tap, so if the create answered but the default did not, the
    /// next tap is a different request; a retry of the same request (`createDriveFolder` is
    /// idempotent on it) would be the server's to make.
    public func makeMurmurFolder() async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        let isCurrent = sameAccount()
        do {
            let folder = try await api.createDriveFolder(
                name: DriveExportText.murmurFolderName, parent: DriveFolderRef.myDriveParent,
                requestId: UUID(), mapFolderId: nil
            )
            let changed = try await api.setDefaultFolder(ref: folder.id)
            guard isCurrent() else { return }
            connection = .connected(changed)
            if let folders = try? await api.driveFolders(), isCurrent() { driveFolders = folders }
        } catch {
            if isCurrent() { land(error) }
        }
    }

    /// Make a folder Murmur already knows the default.
    public func setDefaultFolder(_ folder: DriveFolderRef) async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        let isCurrent = sameAccount()
        do {
            let changed = try await api.setDefaultFolder(ref: folder.id)
            if isCurrent() { connection = .connected(changed) }
        } catch {
            if isCurrent() { land(error) }
        }
    }

    // MARK: - Pairing a Murmur folder with a Drive folder

    /// "Choose…": the Picker, and the server saves what was picked as this folder's pairing.
    public func pickMapping(folderId: String) async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        let isCurrent = sameAccount()
        guard await trip(api, isCurrent: isCurrent, start: { try await api.startPicker(target: .mapping(folderId: folderId)) }) != nil
        else { return }
        await reread(api, isCurrent: isCurrent)
    }

    /// Pair with a Drive folder Murmur already knows.
    public func setMapping(folderId: String, to folder: DriveFolderRef) async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        let isCurrent = sameAccount()
        do {
            _ = try await api.setMapping(folderId: folderId, ref: folder.id)
            if let pairs = try? await api.mappings(), isCurrent() { mappings = pairs }
        } catch {
            if isCurrent() { land(error) }
        }
    }

    /// "Create “Math” in Murmur Notes": a new Drive folder under `parent` (the default when nil),
    /// saved as the pairing in the same request.
    public func createMapping(folderId: String, name: String, parent: DriveFolderRef? = nil) async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        let isCurrent = sameAccount()
        guard let parentId = parent?.id ?? defaultFolder?.id else {
            notice = DriveExportText.message(for: .noDefaultFolder)
            return
        }
        do {
            _ = try await api.createDriveFolder(
                name: name, parent: parentId, requestId: UUID(), mapFolderId: folderId
            )
            await readFoldersAndMappings(api, isCurrent: isCurrent)
        } catch {
            if isCurrent() { land(error) }
        }
    }

    /// "Put in Murmur Notes": drop the pairing, so the folder's lectures go to the destination.
    public func removeMapping(folderId: String) async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        let isCurrent = sameAccount()
        do {
            _ = try await api.removeMapping(folderId: folderId)
            if isCurrent() { mappings.removeAll { $0.folderId == folderId } }
        } catch {
            if isCurrent() { land(error) }
        }
    }

    // MARK: - Destinations

    /// "Choose a Drive folder…" for a destination (a mirror root or one lecture's override):
    /// answers the picked folder, which is recorded but changes no setting.
    public func pickDestination() async -> DriveFolderRef? {
        guard let api = begin() else { return nil }
        defer { isWorking = false }
        let isCurrent = sameAccount()
        guard let result = await trip(api, isCurrent: isCurrent, start: { try await api.startPicker(target: .destination) })
        else { return nil }
        if let folders = try? await api.driveFolders(), isCurrent() { driveFolders = folders }
        return isCurrent() ? result.folders.first : nil
    }

    // MARK: - Exporting everything

    /// The export sheet's primary button. A second bulk run answers `409 export_in_progress`,
    /// and then the run already going is opened instead.
    public func startExportAll(
        mode: ExportRequest.BulkMode, destination: DriveFolderRef?, unmapped: Unmapped,
        includeTranscript: Bool
    ) async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        let request = ExportRequest.bulk(
            mode: mode, destination: destination?.id,
            unmapped: mode == .map ? unmapped : nil, includeTranscript: includeTranscript
        )
        let isCurrent = sameAccount()
        do {
            let run = try await api.startExport(request)
            guard isCurrent() else { return }
            runForItem = [:]
            progress = Self.progress(from: run, scope: .all)
            follow(runId: run.id)
        } catch DriveAPIError.conflict(.exportInProgress, let runId?) {
            guard isCurrent() else { return }
            await open(runId: runId, api: api)
        } catch {
            if isCurrent() { land(error) }
        }
    }

    private func open(runId: String, api: any DriveExporting) async {
        let isCurrent = sameAccount()
        do {
            let detail = try await api.export(id: runId, items: .failed)
            guard isCurrent() else { return }
            runForItem = [:]
            progress = Self.progress(from: detail.run, scope: .all, items: detail.items)
            follow(runId: runId)
        } catch {
            if isCurrent() { land(error) }
        }
    }

    /// "Try these again": every failed lecture, in the run (or runs) it came from.
    public func retryFailed() async {
        guard let api = begin(), let current = progress else { return }
        defer { isWorking = false }
        let isCurrent = sameAccount()
        do {
            if case .all = current.scope, let runId = activeBulkRunId {
                let run = try await api.retryExport(id: runId)
                guard isCurrent() else { return }
                progress = Self.progress(from: run, scope: .all)
                follow(runId: runId)
            } else if case .folder(let name) = current.scope {
                let runIds = Set(current.failed.compactMap { runForItem[$0.id] })
                var retried: [String] = []
                for runId in runIds.sorted() {
                    _ = try await api.retryExport(id: runId)
                    retried.append(runId)
                }
                guard isCurrent() else { return }
                var next = current
                next.failed = []
                next.isActive = true
                next.status = .running
                next.counts = Self.counts(current.counts, movingFailedToPending: current.failed.count)
                progress = next
                runFolderBatch(name: name, runIds: retried, api: api)
            }
        } catch {
            if isCurrent() { land(error) }
        }
    }

    /// Stop the export. Lectures already in Drive stay; the rest are listed as skipped.
    public func cancelExport() async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        guard let runId = activeBulkRunId else {
            stopFollowing()
            progress?.isActive = false
            progress?.status = .cancelled
            return
        }
        let isCurrent = sameAccount()
        do {
            let run = try await api.cancelExport(id: runId)
            guard isCurrent() else { return }
            progress = Self.progress(from: run, scope: .all, items: progress?.failed ?? [])
        } catch {
            if isCurrent() { land(error) }
        }
    }

    /// Forget a finished export's results, as closing its sheet does.
    public func dismissProgress() {
        guard progress?.isActive != true else { return }
        progress = nil
        runForItem = [:]
    }

    // MARK: - Exporting one folder

    /// "Export Folder to Google Drive…" in the Library sidebar.
    ///
    /// `POST /api/exports` has no folder scope, so this is one single-lecture run per lecture,
    /// one at a time, summed into one `Progress`. One at a time so the server sees what a single
    /// export would send it, and so only one poll loop runs. Each lecture goes where a single
    /// export would put it: the folder's pairing, then the default folder. Dictation is never
    /// exported, as in a bulk run.
    public func startExportFolder(_ folder: Folder, includeTranscript: Bool) async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        guard let reader = library() else {
            notice = LibraryModel.notConnected
            return
        }
        let isCurrent = sameAccount()
        let lectures: [CaptureSummary]
        do {
            lectures = try await reader.listCaptures(in: .folder(folder.id))
                .filter { $0.type != .dictation }
        } catch {
            if isCurrent() { land(error) }
            return
        }
        guard isCurrent() else { return }
        let zero = ExportRunSummary.Counts(
            total: lectures.count, pending: lectures.count, running: 0, done: 0, unchanged: 0,
            skipped: 0, failed: 0
        )
        runForItem = [:]
        activeBulkRunId = nil
        progress = Progress(
            scope: .folder(name: folder.name), status: lectures.isEmpty ? .finished : .running,
            counts: zero, destination: mapping(for: folder.id)?.driveFolder ?? defaultFolder,
            error: nil, failed: [], skipped: [], isActive: !lectures.isEmpty
        )
        guard !lectures.isEmpty else { return }

        stopFollowing()
        followTask = Task { [weak self] in
            for lecture in lectures {
                guard let self, !Task.isCancelled else { return }
                let request = ExportRequest.single(
                    captureId: lecture.id, includeTranscript: includeTranscript
                )
                do {
                    let run = try await api.startExport(request)
                    guard !Task.isCancelled else { return }
                    await self.runOne(runId: run.id, api: api)
                } catch {
                    guard !Task.isCancelled else { return }
                    self.recordFolderFailure(lecture: lecture, error: error)
                }
            }
            guard !Task.isCancelled else { return }
            self?.finishFolderBatch()
        }
    }

    /// The retry half of a folder export: the runs named, again, one at a time.
    private func runFolderBatch(name: String, runIds: [String], api: any DriveExporting) {
        stopFollowing()
        followTask = Task { [weak self] in
            for runId in runIds {
                guard let self, !Task.isCancelled else { return }
                await self.runOne(runId: runId, api: api)
            }
            guard !Task.isCancelled else { return }
            self?.finishFolderBatch()
        }
    }

    /// Follow one single-lecture run to its end and fold its one item into the folder's progress.
    private func runOne(runId: String, api: any DriveExporting) async {
        let driver = driver(for: api)
        for await _ in await driver.follow(runId: runId) {}
        guard !Task.isCancelled else { return }
        guard let detail = try? await api.export(id: runId, items: .all), !Task.isCancelled else { return }
        guard var current = progress else { return }
        for item in detail.items {
            runForItem[item.id] = runId
            current.failed.removeAll { $0.id == item.id }
            current.skipped.removeAll { $0.id == item.id }
            switch item.status {
            case .failed: current.failed.append(item)
            case .skipped: current.skipped.append(item)
            default: break
            }
        }
        let c = current.counts
        let r = detail.run.counts
        current.counts = ExportRunSummary.Counts(
            total: c.total, pending: max(0, c.pending - r.processed), running: 0,
            done: c.done + r.done, unchanged: c.unchanged + r.unchanged,
            skipped: c.skipped + r.skipped, failed: c.failed + r.failed
        )
        if detail.run.status == .pausedReconnect { current.status = .pausedReconnect }
        progress = current
    }

    private func recordFolderFailure(lecture: CaptureSummary, error: any Error) {
        guard var current = progress else { return }
        let code: ExportErrorCode
        if case DriveAPIError.conflict(let c, _) = error { code = c } else { code = .unknown }
        current.failed.append(ExportItemSummary(
            id: "local-\(lecture.id)", captureId: lecture.id, title: lecture.title,
            folderName: nil, status: .failed, outcome: nil,
            error: ExportError(code: code, message: Self.sentence(for: error)), docUrl: nil
        ))
        let c = current.counts
        current.counts = ExportRunSummary.Counts(
            total: c.total, pending: max(0, c.pending - 1), running: 0, done: c.done,
            unchanged: c.unchanged, skipped: c.skipped, failed: c.failed + 1
        )
        progress = current
    }

    private func finishFolderBatch() {
        guard var current = progress else { return }
        current.isActive = false
        if current.status != .pausedReconnect { current.status = .finished }
        progress = current
    }

    // MARK: - Exporting one lecture

    /// Where a single lecture goes by default: its folder's pairing, then the default folder.
    public func defaultDestination(forFolderId folderId: String?) -> DriveFolderRef? {
        folderId.flatMap { mapping(for: $0)?.driveFolder } ?? defaultFolder
    }

    /// The toolbar popover's "Export". Exporting a lecture again updates the same Doc.
    public func startSingleExport(
        captureId: String, destination: DriveFolderRef?, includeTranscript: Bool
    ) async {
        guard let api = begin() else { return }
        defer { isWorking = false }
        singleTask?.cancel()
        let isCurrent = sameAccount()
        do {
            let run = try await api.startExport(.single(
                captureId: captureId, destination: destination?.id,
                includeTranscript: includeTranscript
            ))
            guard isCurrent() else { return }
            singleExport = .running(run)
            let driver = driver(for: api)
            singleTask = Task { [weak self] in
                for await summary in await driver.follow(runId: run.id) {
                    guard let self, !Task.isCancelled else { return }
                    self.singleExport = .running(summary)
                }
                guard let self, !Task.isCancelled else { return }
                do {
                    let detail = try await api.export(id: run.id, items: .all)
                    guard !Task.isCancelled else { return }
                    if let error = detail.run.error {
                        self.singleExport = .failed(DriveExportText.display(error))
                    } else if let item = detail.items.first, let error = item.error,
                              item.status == .failed || item.status == .skipped {
                        self.singleExport = .failed(DriveExportText.display(error))
                    } else {
                        self.singleExport = .finished(detail.items.first)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.singleExport = .failed(Self.sentence(for: error))
                }
            }
        } catch {
            if isCurrent() { singleExport = .failed(Self.sentence(for: error)) }
        }
    }

    public func resetSingleExport() {
        singleTask?.cancel()
        singleTask = nil
        singleExport = .idle
    }

    // MARK: - Following a bulk run

    private func follow(runId: String) {
        guard let api = api() else { return }
        stopFollowing()
        activeBulkRunId = runId
        let driver = driver(for: api)
        followTask = Task { [weak self] in
            for await summary in await driver.follow(runId: runId) {
                guard let self, !Task.isCancelled else { return }
                self.progress = Self.progress(
                    from: summary, scope: .all, items: (self.progress?.failed ?? []) + (self.progress?.skipped ?? [])
                )
            }
            guard let self, !Task.isCancelled else { return }
            // The end of a run is when its lists are worth reading: every item has an answer.
            if let detail = try? await api.export(id: runId, items: .all), !Task.isCancelled {
                self.progress = Self.progress(from: detail.run, scope: .all, items: detail.items)
            }
        }
    }

    private func stopFollowing() {
        followTask?.cancel()
        followTask = nil
    }

    private func driver(for api: any DriveExporting) -> ExportProgressDriver {
        if let driver { return driver }
        let made = makeDriver(api)
        driver = made
        return made
    }

    /// For tests: wait for whatever the model started in the background to settle.
    func settle() async {
        await followTask?.value
        await singleTask?.value
    }

    // MARK: - Shared plumbing

    /// Start an action: clear the last notice, and answer the client, or nil (with the state set)
    /// when this Mac is not enrolled or something is already in flight.
    private func begin() -> (any DriveExporting)? {
        guard !isWorking else { return nil }
        notice = nil
        guard let api = api() else {
            forgetAccount()
            return nil
        }
        isWorking = true
        return api
    }

    /// One browser trip: start it, open the browser, then ask the server how it went.
    ///
    /// Answers the session only when it ended `ok`. A trip the person closed is not a failure and
    /// says nothing; one that ended in an error lands its sentence in `notice`.
    private func trip(
        _ api: any DriveExporting, isCurrent: () -> Bool,
        start: () async throws -> GoogleAuthStart
    ) async -> GoogleSessionResult? {
        let begun: GoogleAuthStart
        do {
            begun = try await start()
        } catch {
            if isCurrent() { land(error) }
            return nil
        }
        guard isCurrent() else { return nil }
        _ = await authenticate(begun.authorizeUrl, begun.callbackScheme)
        guard isCurrent() else { return nil }
        let session: GoogleSessionResult
        do {
            session = try await api.googleSession(id: begun.sessionId)
        } catch {
            if isCurrent() { land(error) }
            return nil
        }
        guard isCurrent() else { return nil }
        switch session.status {
        case .ok:
            return session
        case .error:
            let email = connection.googleConnection?.email
            notice = session.error.map(DriveExportText.display)
                ?? DriveExportText.message(for: .unknown, email: email)
            return nil
        case .cancelled, .pending, .unknownValue:
            return nil
        }
    }

    private func reread(_ api: any DriveExporting, isCurrent: () -> Bool) async {
        do { try await readConnection(api, isCurrent: isCurrent) } catch {
            if isCurrent() { land(error) }
            return
        }
        guard isCurrent() else { return }
        await readFoldersAndMappings(api, isCurrent: isCurrent)
    }

    /// This Mac's device key has gone (the Mac was disconnected): everything read with it goes
    /// too. Followers of its exports stop, the driver built on its client is dropped, and the
    /// account, folders, pairings, progress and single export are cleared, so a later enrolment
    /// starts clean and finds its own active run. Answers still in flight for the old key are
    /// dropped by `sameAccount()`.
    private func forgetAccount() {
        accountEpoch += 1
        stopFollowing()
        singleTask?.cancel()
        singleTask = nil
        // Cancelling a follower ends its stream, not the driver's poll loops: stop those too.
        if let driver { Task { await driver.stopAll() } }
        driver = nil
        connection = .notEnrolled
        driveFolders = []
        mappings = []
        murmurFolders = []
        progress = nil
        singleExport = .idle
        runForItem = [:]
        activeBulkRunId = nil
        if librarySheet == .progress { librarySheet = nil }
    }

    /// A check that answers true while this Mac still has the device key it had when it was
    /// made, for an answer that arrives after an `await`.
    private func sameAccount() -> () -> Bool {
        let epoch = accountEpoch
        return { [weak self] in self?.accountEpoch == epoch }
    }

    /// Put an error where it belongs: the not-configured and needs-reconnect states are states
    /// of the tab, everything else is a sentence.
    private func land(_ error: any Error) {
        switch error {
        case APIError.notConfigured:
            connection = .notConfigured
        case DriveAPIError.conflict(.notConnected, _):
            connection = .notConnected
            notice = Self.sentence(for: error)
        case DriveAPIError.conflict(.needsReconnect, _):
            if let c = connection.googleConnection { connection = .needsReconnect(c) }
            notice = Self.sentence(for: error)
        default:
            if case .loading = connection {
                connection = .failed(Self.sentence(for: error))
            } else {
                notice = Self.sentence(for: error)
            }
        }
    }

    static func sentence(for error: any Error) -> String {
        if case APIError.notConfigured = error { return DriveExportText.message(for: .notConfigured) }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    static func progress(
        from run: ExportRunSummary, scope: Progress.Scope, items: [ExportItemSummary] = []
    ) -> Progress {
        Progress(
            scope: scope, status: run.status, counts: run.counts, destination: run.destination,
            error: run.error,
            failed: items.filter { $0.status == .failed },
            skipped: items.filter { $0.status == .skipped },
            isActive: run.isActive
        )
    }

    private static func counts(
        _ c: ExportRunSummary.Counts, movingFailedToPending n: Int
    ) -> ExportRunSummary.Counts {
        ExportRunSummary.Counts(
            total: c.total, pending: c.pending + n, running: c.running, done: c.done,
            unchanged: c.unchanged, skipped: c.skipped, failed: max(0, c.failed - n)
        )
    }
}
