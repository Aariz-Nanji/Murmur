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

    // MARK: - What the screens read

    public var connection: Connection { account.connection }
    public var driveFolders: [DriveFolderRef] { account.driveFolders }
    public var mappings: [FolderMapping] { account.mappings }
    /// Murmur's folders, for the pairing table and map mode.
    public var murmurFolders: [Folder] { account.murmurFolders }
    /// A request or a browser trip is in flight; the buttons that would start another are off.
    public var isWorking: Bool { account.isWorking }
    /// The last failure, as a sentence to show. Cleared by the next action.
    public var notice: String? { account.notice }

    /// The bulk or folder export the progress sheet and the sidebar footer show, or nil.
    public var progress: Progress? { account.progress }
    public var singleExport: SingleExport { account.singleExport }

    /// Moves on each time the account behind this model changes: this Mac was disconnected or
    /// connected, or Google Drive was disconnected. A view that holds a choice made against the
    /// account (an open sheet's destination, a folder, a confirmation) drops it when this moves.
    public private(set) var accountGeneration = 0

    /// Asks the Library window to show the export sheet (the menu command) or the progress sheet.
    /// Separate from anything the Settings tab presents, so one request never opens two sheets.
    /// Dismissed with the account: the sheet holds the destination chosen in it.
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

    // MARK: - One account at a time
    //
    // Everything this model holds was read with one device key, and every request it sends is
    // signed with one. The rule: **nothing of an account is read, written, shown or acted on
    // once that account is gone, and no request leaves with its key.** Three pieces keep it,
    // so no action has to remember a guard of its own:
    //
    // - `AccountState` is everything the screens show. It is replaced whole, never cleared
    //   field by field, so a field added later cannot be forgotten by the reset.
    // - `Session` is everything that works for the account: its client, its export driver, its
    //   followers and their bookkeeping. It is ended and replaced whole, with the state.
    // - `Turn` is the only way a request leaves or an answer lands. It checks the session is
    //   still the live one before every request and after every answer, and throws `Dropped`
    //   otherwise, which unwinds a chain of requests at the first one past the change.

    /// Everything the screens show about one account.
    private struct AccountState {
        var connection: Connection = .unknown
        var driveFolders: [DriveFolderRef] = []
        var mappings: [FolderMapping] = []
        var murmurFolders: [Folder] = []
        var isWorking = false
        var notice: String?
        var progress: Progress?
        var singleExport: SingleExport = .idle
        /// Folders the Picker answered as a destination, which `driveFolders` may not list yet.
        var pickedDestinations: [DriveFolderRef] = []
    }

    /// Everything that works for one account. Not observed; the screens never read it.
    @MainActor
    private final class Session {
        /// What tells one account from the next: the device key, or nil for an unregistered Mac.
        let key: String?
        /// The client signed with `key`. Never used directly: requests go through a `Turn`.
        let api: (any DriveExporting)?
        private(set) var isLive = true

        var driver: ExportProgressDriver?
        var followTask: Task<Void, Never>?
        var singleTask: Task<Void, Never>?
        /// Which run each folder-export item came from, so "Try these again" retries the right run.
        var runForItem: [String: String] = [:]
        /// The bulk run `progress` describes, when it describes one.
        var activeBulkRunId: String?
        /// Counts `refresh()` calls, so a reply from an older one is dropped. See `refresh()`.
        var refreshGeneration = 0

        init(key: String?, api: (any DriveExporting)?) {
            self.key = key
            self.api = api
        }

        func stopFollowing() {
            followTask?.cancel()
            followTask = nil
        }

        /// The account is gone. Followers stop, and the driver stops asking at once:
        /// `invalidate()` is synchronous, so no poll or drain starts after this returns.
        func end() {
            isLive = false
            stopFollowing()
            singleTask?.cancel()
            singleTask = nil
            driver?.invalidate()
            driver = nil
        }
    }

    /// An answer nobody is waiting for any more: its account went, or a newer refresh replaced
    /// the one that asked. Never shown; it only unwinds.
    private struct Dropped: Error {}

    /// One action's, one refresh's or one follower's claim on a session, and the only way a
    /// request is sent or an answer accepted.
    @MainActor
    private struct Turn {
        let session: Session
        /// Beyond the session being live: the refresh is still the newest, the follower has not
        /// been cancelled.
        var alsoWanted: @MainActor () -> Bool = { true }

        var isWanted: Bool { session.isLive && alsoWanted() }

        func check() throws {
            guard isWanted else { throw Dropped() }
        }

        /// Send one request with this account's key. Refuses when the account has gone, and
        /// drops the answer (or the error) when it went while the request was out.
        func send<T>(_ request: @MainActor (any DriveExporting) async throws -> T) async throws -> T {
            guard let api = session.api else { throw Dropped() }
            return try await guarded { try await request(api) }
        }

        /// As `send`, for a read that may fail without failing the action: nil on an error.
        func attempt<T>(_ request: @MainActor (any DriveExporting) async throws -> T) async throws -> T? {
            do { return try await send(request) } catch let dropped as Dropped { throw dropped } catch { return nil }
        }

        /// The same checks around work that is not a Drive request (the library reader, which
        /// is signed with the same key).
        func guarded<T>(_ work: @MainActor () async throws -> T) async throws -> T {
            try check()
            let answer: T
            do {
                answer = try await work()
            } catch {
                try check()
                throw error
            }
            try check()
            return answer
        }
    }

    private var account = AccountState()
    /// Nil until the first look at this Mac's enrolment. See `resolve()`.
    @ObservationIgnored private var session: Session?

    // MARK: - Dependencies

    private let api: @MainActor () -> (any DriveExporting)?
    private let accountKey: (@MainActor () -> String?)?
    private let library: @MainActor () -> (any LibraryReading)?
    private let authenticate: Authenticate
    private let makeDriver: @Sendable (any DriveExporting) -> ExportProgressDriver

    /// What `Session.key` is when no `accountKey` was given: any client is the one account.
    private static let onlyAccount = "enrolled"

    /// `accountKey` tells one account from another (the app gives the device key), so a Mac that
    /// is disconnected and connected again is noticed even if nothing looked in between. Without
    /// it, the model can only tell an enrolled Mac (`api` answers a client) from one that is not.
    public init(
        api: @escaping @MainActor () -> (any DriveExporting)?,
        accountKey: (@MainActor () -> String?)? = nil,
        library: @escaping @MainActor () -> (any LibraryReading)?,
        authenticate: @escaping Authenticate,
        makeDriver: @escaping @Sendable (any DriveExporting) -> ExportProgressDriver = {
            ExportProgressDriver(api: $0)
        }
    ) {
        self.api = api
        self.accountKey = accountKey
        self.library = library
        self.authenticate = authenticate
        self.makeDriver = makeDriver
    }

    // MARK: - Which account

    /// The session for the account this Mac has now. Every entry point starts here, so a change
    /// of account is noticed before anything is read or sent, and whatever belonged to the
    /// account before is gone before the caller goes on.
    private func resolve() -> Session {
        let key: String?
        var client: (any DriveExporting)?
        if let accountKey {
            key = accountKey()
            if let session, session.key == key { return session }
            client = key == nil ? nil : api()
        } else {
            client = api()
            key = client == nil ? nil : Self.onlyAccount
            if let session, session.key == key { return session }
        }
        return startSession(
            key: client == nil ? nil : key, api: client,
            connection: client == nil ? .notEnrolled : .unknown
        )
    }

    /// End the session there was and start one. The state is replaced whole. The first session
    /// of the process replaces nothing: there was no account before it.
    @discardableResult
    private func startSession(
        key: String?, api: (any DriveExporting)?, connection: Connection,
        keeping murmurFolders: [Folder] = []
    ) -> Session {
        let ended = session
        ended?.end()
        let fresh = Session(key: key, api: api)
        session = fresh
        guard let ended else {
            account.connection = connection
            return fresh
        }
        account = AccountState(connection: connection, murmurFolders: murmurFolders)
        accountGeneration += 1
        // A sheet opened for an account holds choices made against it. One opened on a Mac with
        // no account holds none, and stays for the person who went to connect and came back.
        if ended.key != nil { librarySheet = nil }
        return fresh
    }

    /// This Mac was just connected or disconnected. Looks at once, so the old account's exports
    /// stop now rather than when a Drive screen next refreshes.
    public func enrolmentChanged() {
        _ = resolve()
    }

    /// Whether a destination is one this account's Drive is known to have. A folder chosen in a
    /// sheet that outlived its account is not, and nothing is sent for it.
    private func knows(_ folder: DriveFolderRef?) -> Bool {
        guard let id = folder?.id else { return true }
        return account.driveFolders.contains { $0.id == id }
            || defaultFolder?.id == id
            || account.mappings.contains { $0.driveFolder.id == id }
            || account.pickedDestinations.contains { $0.id == id }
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
    /// answered; its `Turn` stops being wanted, and its next step is dropped.
    public func refresh() async {
        let session = resolve()
        guard session.api != nil else { return }
        session.refreshGeneration += 1
        let generation = session.refreshGeneration
        let turn = Turn(session: session) { session.refreshGeneration == generation }
        if account.connection.googleConnection == nil { account.connection = .loading }
        do {
            try await readConnection(turn)
            guard account.connection.googleConnection != nil else { return }
            try await readFoldersAndMappings(turn)
            if account.progress == nil || account.progress?.isActive == false {
                try await resumeActiveRun(turn)
            }
        } catch is Dropped {
        } catch {
            land(error)
        }
    }

    /// At launch: carry on with an export that was going when Murmur quit, without waiting for the
    /// Drive tab or the Library to open. Reads only the active runs; the connection and folders are
    /// read when a Drive screen appears. Quiet on failure (an unregistered Mac, no network, an
    /// unconfigured server): the next `refresh()` tries again.
    public func resumeActiveExports() async {
        let session = resolve()
        guard session.api != nil else { return }
        guard account.progress == nil || account.progress?.isActive == false else { return }
        try? await resumeActiveRun(Turn(session: session))
    }

    private func readConnection(_ turn: Turn) async throws {
        let answer = try await turn.send { try await $0.googleConnection() }
        switch answer {
        case nil:
            account.connection = .notConnected
            account.driveFolders = []
            account.mappings = []
            account.pickedDestinations = []
        case let c? where c.status == .needsReconnect:
            account.connection = .needsReconnect(c)
        case let c?:
            account.connection = .connected(c)
        }
    }

    private func readFoldersAndMappings(_ turn: Turn) async throws {
        // Each read lands on its own, as in `LibraryModel.load()`: a pairing list that fails must
        // not blank the folder list beside it.
        if let folders = try await turn.attempt({ try await $0.driveFolders() }) {
            account.driveFolders = folders
        }
        if let pairs = try await turn.attempt({ try await $0.mappings() }) {
            account.mappings = pairs
        }
        try turn.check()
        if let reader = library(),
           let folders = try await readQuietly(turn, { try await reader.listFolders() }) {
            account.murmurFolders = folders
        }
    }

    /// A library read that may fail without failing the action: nil on an error.
    private func readQuietly<T>(
        _ turn: Turn, _ work: @MainActor () async throws -> T
    ) async throws -> T? {
        do { return try await turn.guarded(work) } catch let dropped as Dropped { throw dropped } catch { return nil }
    }

    private func resumeActiveRun(_ turn: Turn) async throws {
        guard let runs = try await turn.attempt({ try await $0.activeExports() }),
              let run = runs.first(where: { $0.kind == .bulk && $0.isActive })
        else { return }
        account.progress = Self.progress(from: run, scope: .all)
        follow(runId: run.id, in: turn.session)
    }

    // MARK: - Connecting

    /// "Connect Google Drive", and "Connect again" after Google refused the stored key.
    ///
    /// Reconnecting the same account moves a paused run back to running on the server, so a
    /// paused run is followed again afterwards.
    public func connect() async {
        await act { turn in
            guard try await trip(turn, start: { try await $0.startGoogleConnect() }) != nil
            else { return }
            try await readConnection(turn)
            try await readFoldersAndMappings(turn)
            // A paused run being followed carries on by itself: the driver keeps polling it, and
            // starts draining again when the server moves it back to running. Only a paused run
            // nobody is following yet needs picking up.
            if account.progress?.isActive != true {
                try await resumeActiveRun(turn)
            }
        }
    }

    /// "Disconnect", after the person has confirmed it. Docs already in Drive stay there.
    ///
    /// The Google account is gone, and everything read from its Drive with it: the same whole
    /// reset as losing the device key, on the same key. Murmur's own folders are not Google's
    /// and stay.
    public func disconnect() async {
        await act { turn in
            _ = try await turn.send { try await $0.disconnectGoogle() }
            startSession(
                key: turn.session.key, api: turn.session.api, connection: .notConnected,
                keeping: account.murmurFolders
            )
        }
    }

    // MARK: - The default folder

    /// "Choose a Drive folder…" for the default: Google's Picker, then the connection again.
    public func chooseDefaultFolder() async {
        await act { turn in
            guard try await trip(turn, start: { try await $0.startPicker(target: .defaultFolder) }) != nil
            else { return }
            try await reread(turn)
        }
    }

    /// "Make a “Murmur” folder in My Drive".
    ///
    /// One `requestId` for the whole tap, so if the create answered but the default did not, the
    /// next tap is a different request; a retry of the same request (`createDriveFolder` is
    /// idempotent on it) would be the server's to make.
    public func makeMurmurFolder() async {
        await act { turn in
            let requestId = UUID()
            let folder = try await turn.send {
                try await $0.createDriveFolder(
                    name: DriveExportText.murmurFolderName, parent: DriveFolderRef.myDriveParent,
                    requestId: requestId, mapFolderId: nil
                )
            }
            let changed = try await turn.send { try await $0.setDefaultFolder(ref: folder.id) }
            account.connection = .connected(changed)
            if let folders = try await turn.attempt({ try await $0.driveFolders() }) {
                account.driveFolders = folders
            }
        }
    }

    /// Make a folder Murmur already knows the default.
    public func setDefaultFolder(_ folder: DriveFolderRef) async {
        await act { turn in
            guard knows(folder) else { return refuseUnknownFolder() }
            let changed = try await turn.send { try await $0.setDefaultFolder(ref: folder.id) }
            account.connection = .connected(changed)
        }
    }

    // MARK: - Pairing a Murmur folder with a Drive folder

    /// "Choose…": the Picker, and the server saves what was picked as this folder's pairing.
    public func pickMapping(folderId: String) async {
        await act { turn in
            guard try await trip(turn, start: { try await $0.startPicker(target: .mapping(folderId: folderId)) }) != nil
            else { return }
            try await reread(turn)
        }
    }

    /// Pair with a Drive folder Murmur already knows.
    public func setMapping(folderId: String, to folder: DriveFolderRef) async {
        await act { turn in
            guard knows(folder) else { return refuseUnknownFolder() }
            _ = try await turn.send { try await $0.setMapping(folderId: folderId, ref: folder.id) }
            if let pairs = try await turn.attempt({ try await $0.mappings() }) {
                account.mappings = pairs
            }
        }
    }

    /// "Create “Math” in Murmur Notes": a new Drive folder under `parent` (the default when nil),
    /// saved as the pairing in the same request.
    public func createMapping(folderId: String, name: String, parent: DriveFolderRef? = nil) async {
        await act { turn in
            guard let parentId = parent?.id ?? defaultFolder?.id else {
                account.notice = DriveExportText.message(for: .noDefaultFolder)
                return
            }
            guard knows(parent) else { return refuseUnknownFolder() }
            let requestId = UUID()
            _ = try await turn.send {
                try await $0.createDriveFolder(
                    name: name, parent: parentId, requestId: requestId, mapFolderId: folderId
                )
            }
            try await readFoldersAndMappings(turn)
        }
    }

    /// "Put in Murmur Notes": drop the pairing, so the folder's lectures go to the destination.
    public func removeMapping(folderId: String) async {
        await act { turn in
            _ = try await turn.send { try await $0.removeMapping(folderId: folderId) }
            account.mappings.removeAll { $0.folderId == folderId }
        }
    }

    // MARK: - Destinations

    /// "Choose a Drive folder…" for a destination (a mirror root or one lecture's override):
    /// answers the picked folder, which is recorded but changes no setting.
    public func pickDestination() async -> DriveFolderRef? {
        var picked: DriveFolderRef?
        await act { turn in
            guard let result = try await trip(turn, start: { try await $0.startPicker(target: .destination) })
            else { return }
            if let folders = try await turn.attempt({ try await $0.driveFolders() }) {
                account.driveFolders = folders
            }
            guard let folder = result.folders.first else { return }
            account.pickedDestinations.append(folder)
            picked = folder
        }
        return picked
    }

    // MARK: - Exporting everything

    /// The export sheet's primary button. A second bulk run answers `409 export_in_progress`,
    /// and then the run already going is opened instead.
    public func startExportAll(
        mode: ExportRequest.BulkMode, destination: DriveFolderRef?, unmapped: Unmapped,
        includeTranscript: Bool
    ) async {
        await act { turn in
            guard knows(destination) else { return refuseUnknownFolder() }
            let request = ExportRequest.bulk(
                mode: mode, destination: destination?.id,
                unmapped: mode == .map ? unmapped : nil, includeTranscript: includeTranscript
            )
            do {
                let run = try await turn.send { try await $0.startExport(request) }
                turn.session.runForItem = [:]
                account.progress = Self.progress(from: run, scope: .all)
                follow(runId: run.id, in: turn.session)
            } catch DriveAPIError.conflict(.exportInProgress, let runId?) {
                let detail = try await turn.send { try await $0.export(id: runId, items: .failed) }
                turn.session.runForItem = [:]
                account.progress = Self.progress(from: detail.run, scope: .all, items: detail.items)
                follow(runId: runId, in: turn.session)
            }
        }
    }

    /// "Try these again": every failed lecture, in the run (or runs) it came from.
    public func retryFailed() async {
        await act { turn in
            let session = turn.session
            guard let current = account.progress else { return }
            if case .all = current.scope, let runId = session.activeBulkRunId {
                let run = try await turn.send { try await $0.retryExport(id: runId) }
                account.progress = Self.progress(from: run, scope: .all)
                follow(runId: runId, in: session)
            } else if case .folder = current.scope {
                let runIds = Set(current.failed.compactMap { session.runForItem[$0.id] })
                var retried: [String] = []
                for runId in runIds.sorted() {
                    // Each through the turn: the runs after the account went are not retried.
                    _ = try await turn.send { try await $0.retryExport(id: runId) }
                    retried.append(runId)
                }
                var next = current
                next.failed = []
                next.isActive = true
                next.status = .running
                next.counts = Self.counts(current.counts, movingFailedToPending: current.failed.count)
                account.progress = next
                runFolderBatch(runIds: retried, in: session)
            }
        }
    }

    /// Stop the export. Lectures already in Drive stay; the rest are listed as skipped.
    public func cancelExport() async {
        await act { turn in
            guard let runId = turn.session.activeBulkRunId else {
                turn.session.stopFollowing()
                account.progress?.isActive = false
                account.progress?.status = .cancelled
                return
            }
            let run = try await turn.send { try await $0.cancelExport(id: runId) }
            account.progress = Self.progress(from: run, scope: .all, items: account.progress?.failed ?? [])
        }
    }

    /// Forget a finished export's results, as closing its sheet does.
    public func dismissProgress() {
        let session = resolve()
        guard account.progress?.isActive != true else { return }
        account.progress = nil
        session.runForItem = [:]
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
        await act { turn in
            let session = turn.session
            guard let reader = library() else {
                account.notice = LibraryModel.notConnected
                return
            }
            let lectures = try await turn.guarded {
                try await reader.listCaptures(in: .folder(folder.id)).filter { $0.type != .dictation }
            }
            let zero = ExportRunSummary.Counts(
                total: lectures.count, pending: lectures.count, running: 0, done: 0, unchanged: 0,
                skipped: 0, failed: 0
            )
            session.runForItem = [:]
            session.activeBulkRunId = nil
            account.progress = Progress(
                scope: .folder(name: folder.name), status: lectures.isEmpty ? .finished : .running,
                counts: zero, destination: mapping(for: folder.id)?.driveFolder ?? defaultFolder,
                error: nil, failed: [], skipped: [], isActive: !lectures.isEmpty
            )
            guard !lectures.isEmpty else { return }

            session.stopFollowing()
            session.followTask = Task { [weak self] in
                let turn = Self.followerTurn(session)
                do {
                    for lecture in lectures {
                        let request = ExportRequest.single(
                            captureId: lecture.id, includeTranscript: includeTranscript
                        )
                        do {
                            let run = try await turn.send { try await $0.startExport(request) }
                            try await self?.runOne(runId: run.id, turn: turn)
                        } catch let dropped as Dropped {
                            throw dropped
                        } catch {
                            self?.recordFolderFailure(lecture: lecture, error: error)
                        }
                    }
                    try turn.check()
                    self?.finishFolderBatch()
                } catch {}
            }
        }
    }

    /// The retry half of a folder export: the runs named, again, one at a time.
    private func runFolderBatch(runIds: [String], in session: Session) {
        session.stopFollowing()
        session.followTask = Task { [weak self] in
            let turn = Self.followerTurn(session)
            do {
                for runId in runIds {
                    try turn.check()
                    try await self?.runOne(runId: runId, turn: turn)
                }
                try turn.check()
                self?.finishFolderBatch()
            } catch {}
        }
    }

    /// Follow one single-lecture run to its end and fold its one item into the folder's progress.
    private func runOne(runId: String, turn: Turn) async throws {
        let driver = try driver(for: turn)
        for await _ in await driver.follow(runId: runId) {}
        guard let detail = try await turn.attempt({ try await $0.export(id: runId, items: .all) })
        else { return }
        guard var current = account.progress else { return }
        for item in detail.items {
            turn.session.runForItem[item.id] = runId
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
        account.progress = current
    }

    private func recordFolderFailure(lecture: CaptureSummary, error: any Error) {
        guard var current = account.progress else { return }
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
        account.progress = current
    }

    private func finishFolderBatch() {
        guard var current = account.progress else { return }
        current.isActive = false
        if current.status != .pausedReconnect { current.status = .finished }
        account.progress = current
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
        await act { turn in
            let session = turn.session
            session.singleTask?.cancel()
            guard knows(destination) else {
                account.singleExport = .failed(DriveExportText.message(for: .destinationMissing))
                return
            }
            do {
                let run = try await turn.send {
                    try await $0.startExport(.single(
                        captureId: captureId, destination: destination?.id,
                        includeTranscript: includeTranscript
                    ))
                }
                account.singleExport = .running(run)
                let driver = try driver(for: turn)
                session.singleTask = Task { [weak self] in
                    let turn = Self.followerTurn(session)
                    do {
                        for await summary in await driver.follow(runId: run.id) {
                            try turn.check()
                            self?.account.singleExport = .running(summary)
                        }
                        let detail = try await turn.send { try await $0.export(id: run.id, items: .all) }
                        if let error = detail.run.error {
                            self?.account.singleExport = .failed(DriveExportText.display(error))
                        } else if let item = detail.items.first, let error = item.error,
                                  item.status == .failed || item.status == .skipped {
                            self?.account.singleExport = .failed(DriveExportText.display(error))
                        } else {
                            self?.account.singleExport = .finished(detail.items.first)
                        }
                    } catch is Dropped {
                    } catch {
                        self?.account.singleExport = .failed(Self.sentence(for: error))
                    }
                }
            } catch let dropped as Dropped {
                throw dropped
            } catch {
                account.singleExport = .failed(Self.sentence(for: error))
            }
        }
    }

    public func resetSingleExport() {
        let session = resolve()
        session.singleTask?.cancel()
        session.singleTask = nil
        account.singleExport = .idle
    }

    // MARK: - Following a bulk run

    private func follow(runId: String, in session: Session) {
        guard let driver = try? driver(for: Turn(session: session)) else { return }
        session.stopFollowing()
        session.activeBulkRunId = runId
        session.followTask = Task { [weak self] in
            let turn = Self.followerTurn(session)
            do {
                for await summary in await driver.follow(runId: runId) {
                    try turn.check()
                    guard let self else { return }
                    self.account.progress = Self.progress(
                        from: summary, scope: .all,
                        items: (self.account.progress?.failed ?? []) + (self.account.progress?.skipped ?? [])
                    )
                }
                // The end of a run is when its lists are worth reading: every item has an answer.
                if let detail = try await turn.attempt({ try await $0.export(id: runId, items: .all) }) {
                    self?.account.progress = Self.progress(from: detail.run, scope: .all, items: detail.items)
                }
            } catch {}
        }
    }

    /// A follower's turn, made inside its task: wanted while the session lives and the task has
    /// not been cancelled (a newer follower replaced it).
    private static func followerTurn(_ session: Session) -> Turn {
        Turn(session: session) { !Task.isCancelled }
    }

    /// The account's one driver, built on first use on the account's own client.
    private func driver(for turn: Turn) throws -> ExportProgressDriver {
        try turn.check()
        let session = turn.session
        if let driver = session.driver { return driver }
        guard let api = session.api else { throw Dropped() }
        let made = makeDriver(api)
        session.driver = made
        return made
    }

    /// For tests: wait for whatever the model started in the background to settle.
    func settle() async {
        await session?.followTask?.value
        await session?.singleTask?.value
    }

    // MARK: - Shared plumbing

    /// One action, start to finish: nothing happens when this Mac is not enrolled or something
    /// is already in flight; otherwise the last notice is cleared, the buttons go off for the
    /// length of `work`, and an error lands where `land` puts it.
    ///
    /// The busy flag is the account's. An action whose account went neither clears it (the
    /// reset already did, with everything else) nor lands anything: it may by then belong to an
    /// action of the next account.
    private func act(_ work: @MainActor (Turn) async throws -> Void) async {
        let session = resolve()
        guard session.api != nil, !account.isWorking else { return }
        account.notice = nil
        account.isWorking = true
        defer { if session.isLive { account.isWorking = false } }
        do {
            try await work(Turn(session: session))
        } catch is Dropped {
        } catch {
            if session.isLive { land(error) }
        }
    }

    /// A folder this account's Drive is not known to have was asked for: say so, send nothing.
    private func refuseUnknownFolder() {
        account.notice = DriveExportText.message(for: .destinationMissing)
    }

    /// One browser trip: start it, open the browser, then ask the server how it went.
    ///
    /// Answers the session only when it ended `ok`. A trip the person closed is not a failure and
    /// says nothing; one that ended in an error lands its sentence in `notice`.
    private func trip(
        _ turn: Turn, start: @MainActor (any DriveExporting) async throws -> GoogleAuthStart
    ) async throws -> GoogleSessionResult? {
        let begun = try await turn.send(start)
        _ = await authenticate(begun.authorizeUrl, begun.callbackScheme)
        let result = try await turn.send { try await $0.googleSession(id: begun.sessionId) }
        switch result.status {
        case .ok:
            return result
        case .error:
            let email = connection.googleConnection?.email
            account.notice = result.error.map(DriveExportText.display)
                ?? DriveExportText.message(for: .unknown, email: email)
            return nil
        case .cancelled, .pending, .unknownValue:
            return nil
        }
    }

    private func reread(_ turn: Turn) async throws {
        try await readConnection(turn)
        try await readFoldersAndMappings(turn)
    }

    /// Put an error where it belongs: the not-configured and needs-reconnect states are states
    /// of the tab, everything else is a sentence.
    private func land(_ error: any Error) {
        switch error {
        case APIError.notConfigured:
            account.connection = .notConfigured
        case DriveAPIError.conflict(.notConnected, _):
            account.connection = .notConnected
            account.notice = Self.sentence(for: error)
        case DriveAPIError.conflict(.needsReconnect, _):
            if let c = connection.googleConnection { account.connection = .needsReconnect(c) }
            account.notice = Self.sentence(for: error)
        default:
            if case .loading = connection {
                account.connection = .failed(Self.sentence(for: error))
            } else {
                account.notice = Self.sentence(for: error)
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
