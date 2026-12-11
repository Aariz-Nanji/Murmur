#if DEBUG
import MurmurKit
import SwiftUI

// Debug builds only, and never compiled into a release: the Drive screens against an in-memory
// `DriveExporting`, for previews, screenshots and trying the flows without a server or Google.
//
//     xcrun simctl launch booted <bundle id> -MurmurDriveDemo progress
//
// Screens: settings, connect, reconnect, notconfigured, export, map, progress, finished, single,
// pairing. Nothing here makes a network call; the "browser trip" returns at once.

enum DriveDemo {

    enum Screen: String, CaseIterable {
        case settings, connect, reconnect, notconfigured, export, map, progress, finished, single, pairing
    }

    static var requestedScreen: Screen? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-MurmurDriveDemo"), index + 1 < arguments.count else {
            return nil
        }
        return Screen(rawValue: arguments[index + 1])
    }

    static let math = Folder(id: "3f1c0b7e-5c2a-4f9d-9a3b-1d2e3f4a5b6c", name: "Math", tint: .sage,
                             captureCount: 42, createdAt: .now, updatedAt: .now)
    static let physics = Folder(id: "8a4a1c2b-3d5e-4f7a-9b0c-1d2e3f4a5b6c", name: "Physics", tint: .slate,
                                captureCount: 31, createdAt: .now, updatedAt: .now)
    static let chemistry = Folder(id: "9b5b2d3c-4e6f-4a8b-ac1d-2e3f4a5b6c7d", name: "Chemistry", tint: .clay,
                                  captureCount: 18, createdAt: .now, updatedAt: .now)
    static let folders = [math, physics, chemistry]

    static func ref(_ id: String, _ name: String, origin: DriveFolderOrigin = .picked) -> DriveFolderRef {
        DriveFolderRef(id: id, driveFolderId: "drv-\(id)", name: name,
                       url: URL(string: "https://drive.google.com/drive/folders/drv-\(id)")!, origin: origin)
    }

    static let murmurNotes = ref("df-1", "Murmur Notes")
    static let maths = ref("df-2", "Maths")
    static let term = ref("df-3", "Michaelmas term")

    /// Point the shared center at a fake configured for `screen`.
    @MainActor
    static func install(for screen: Screen) {
        let fake = FakeDriveExporter(screen: screen)
        let center = DriveExportCenter.shared
        center.reset()
        center.makeAPI = { fake }
        center.authenticate = { _ in nil }
        center.loadLibrary = { DriveLibrarySnapshot(folders: folders, lectureCount: 214) }
    }
}

/// The screen a demo launch shows: the requested sheet over the app's backdrop.
struct DriveDemoRoot: View {

    let screen: DriveDemo.Screen

    @State private var isReady = false

    var body: some View {
        FrostedBackdrop()
            .ignoresSafeArea()
            .sheet(isPresented: .constant(isReady)) { sheet }
            .task {
                DriveDemo.install(for: screen)
                await DriveExportCenter.shared.refresh()
                isReady = true
            }
    }

    @ViewBuilder
    private var sheet: some View {
        switch screen {
        case .settings, .connect, .reconnect, .notconfigured:
            DriveSheetBody(title: "Settings") { DriveSettingsGroup(pairingsRoute: .sheet) }
        case .export:
            DriveExportSheet()
        case .map:
            DriveExportSheet(initialMode: .map)
        case .progress, .finished:
            DriveExportSheet(runId: "run-1")
        case .single:
            SingleExportSheet(
                captureId: "cap-1", folderId: DriveDemo.math.id,
                existing: [CaptureExportLocation(
                    folder: DriveDemo.maths, driveFolderId: DriveDemo.maths.driveFolderId,
                    docUrl: URL(string: "https://docs.google.com/document/d/demo/edit")!, exportedAt: .now
                )],
                onFinished: {}
            )
        case .pairing:
            DriveFolderMappingView(folder: DriveDemo.physics)
        }
    }
}

/// An in-memory server. A bulk run advances three lectures per drain, with a couple of failures
/// and skips along the way, so the progress screen has something to show.
actor FakeDriveExporter: DriveExporting {

    private var connection: GoogleConnection?
    private var notConfigured = false
    private var folders: [DriveFolderRef] = [DriveDemo.murmurNotes, DriveDemo.maths, DriveDemo.term]
    private var pairings: [String: DriveFolderRef] = [DriveDemo.math.id: DriveDemo.maths]
    private var run: ExportRunSummary?
    private let screen: DriveDemo.Screen

    init(screen: DriveDemo.Screen) {
        self.screen = screen
        let active = GoogleConnection(status: .active, email: "ada@example.com", connectedAt: .now,
                                      defaultFolder: DriveDemo.murmurNotes)
        switch screen {
        case .connect:
            connection = nil
        case .reconnect:
            connection = GoogleConnection(status: .needsReconnect, email: "ada@example.com",
                                          connectedAt: .now, defaultFolder: DriveDemo.murmurNotes)
        case .notconfigured:
            notConfigured = true
        default:
            connection = active
        }
        switch screen {
        case .progress:
            run = Self.summary(status: .running, done: 33, unchanged: 5, skipped: 2, failed: 2)
        case .finished:
            run = Self.summary(status: .finished, done: 207, unchanged: 12, skipped: 2, failed: 5)
        default:
            run = nil
        }
    }

    private static func summary(
        id: String = "run-1", kind: ExportKind = .bulk, status: ExportRunStatus,
        total: Int = 214, done: Int, unchanged: Int, skipped: Int, failed: Int
    ) -> ExportRunSummary {
        let active = status.isAdvancing
        return ExportRunSummary(
            id: id, kind: kind, mode: kind == .bulk ? .mirror : .single, status: status,
            createdAt: .now, finishedAt: active ? nil : .now, destination: DriveDemo.murmurNotes,
            counts: .init(total: total, pending: total - done - skipped - failed, running: active ? 1 : 0,
                          done: done, unchanged: unchanged, skipped: skipped, failed: failed),
            error: nil, nextPollMs: active ? 1_000 : nil
        )
    }

    private func check() throws {
        if notConfigured { throw APIError.notConfigured("GOOGLE_CLIENT_ID") }
    }

    func googleConnection() async throws -> GoogleConnection? {
        try check()
        return connection
    }

    func startGoogleConnect() async throws -> GoogleAuthStart {
        try check()
        return GoogleAuthStart(sessionId: "00000000-0000-4000-8000-000000000001",
                               authorizeUrl: URL(string: "https://accounts.google.com/demo")!,
                               callbackScheme: GoogleCallback.scheme)
    }

    func googleSession(id: String) async throws -> GoogleSessionResult {
        connection = GoogleConnection(status: .active, email: "ada@example.com", connectedAt: .now,
                                      defaultFolder: connection?.defaultFolder)
        return GoogleSessionResult(status: .ok, error: nil, folders: [])
    }

    func disconnectGoogle() async throws -> GoogleDisconnection {
        connection = nil
        return GoogleDisconnection(disconnected: true, revoked: true, cancelledRuns: 0)
    }

    func setDefaultFolder(ref: String) async throws -> GoogleConnection {
        let folder = folders.first { $0.id == ref }
        connection = GoogleConnection(status: .active, email: "ada@example.com", connectedAt: .now,
                                      defaultFolder: folder)
        return connection!
    }

    func startPicker(target: PickTarget, multiple: Bool) async throws -> GoogleAuthStart {
        try await startGoogleConnect()
    }

    func driveFolders() async throws -> [DriveFolderRef] { folders }

    func createDriveFolder(name: String, parent: String, requestId: UUID, mapFolderId: String?) async throws -> DriveFolderRef {
        let made = DriveDemo.ref("df-\(requestId.uuidString.prefix(6))", name, origin: .created)
        folders.append(made)
        if let mapFolderId { pairings[mapFolderId] = made }
        return made
    }

    func mappings() async throws -> [FolderMapping] {
        pairings.compactMap { id, ref in
            DriveDemo.folders.first { $0.id == id }.map { FolderMapping(folderId: id, folderName: $0.name, driveFolder: ref) }
        }
    }

    func setMapping(folderId: String, ref: String) async throws -> DriveFolderRef {
        let folder = folders.first { $0.id == ref } ?? DriveDemo.murmurNotes
        pairings[folderId] = folder
        return folder
    }

    func removeMapping(folderId: String) async throws -> Bool {
        pairings.removeValue(forKey: folderId) != nil
    }

    func startExport(_ request: ExportRequest) async throws -> ExportRunSummary {
        let made: ExportRunSummary
        if case .single = request.kind {
            made = Self.summary(id: "run-single", kind: .single, status: .running, total: 1,
                                done: 0, unchanged: 0, skipped: 0, failed: 0)
        } else {
            made = Self.summary(status: .running, done: 0, unchanged: 0, skipped: 0, failed: 0)
        }
        run = made
        return made
    }

    func activeExports() async throws -> [ExportRunSummary] {
        try check()
        return [run].compactMap { $0 }.filter(\.isActive)
    }

    func export(id: String, items: ExportItemFilter) async throws -> ExportRunDetail {
        guard let run else { throw APIError.rejected("not_found") }
        return ExportRunDetail(run: run, items: Self.items(items, run: run))
    }

    private static func items(_ filter: ExportItemFilter, run: ExportRunSummary) -> [ExportItemSummary] {
        let failed = [
            ("Rates of reaction", ExportErrorCode.driveUnavailable, "Google Drive didn't respond. Try again."),
            ("Fourier series", .rateLimited, "Google Drive asked Murmur to slow down. Try again in a few minutes."),
            ("Group theory", .storageFull, "Your Google Drive is full, so this lecture couldn't be added."),
            ("Entropy", .driveUnavailable, "Google Drive didn't respond. Try again."),
            ("Optics", .unknown, "This lecture couldn't be exported. Try again."),
        ].prefix(run.counts.failed)
        let skipped = [
            ("Seminar, week 9", ExportErrorCode.notesNotReady, "Notes for this lecture aren't ready yet."),
            ("Voice memo", .noNotes, "This lecture has no notes to export."),
        ].prefix(run.counts.skipped)
        func make(_ rows: ArraySlice<(String, ExportErrorCode, String)>, _ status: ExportItemStatus) -> [ExportItemSummary] {
            rows.enumerated().map { index, row in
                ExportItemSummary(id: "\(status.rawValue)-\(index)", captureId: "c\(index)", title: row.0,
                                  folderName: "Physics", status: status, outcome: nil,
                                  error: ExportError(code: row.1, message: row.2), docUrl: nil)
            }
        }
        switch filter {
        case .failed: return make(failed, .failed)
        case .skipped: return make(skipped, .skipped)
        case .all: return make(failed, .failed) + make(skipped, .skipped)
        }
    }

    func runExports() async throws -> ExportDrainReport {
        try await Task.sleep(for: .milliseconds(1_200))
        guard let current = run, current.status.isAdvancing else {
            return ExportDrainReport(steps: 0, active: 0, runs: [])
        }
        let c = current.counts
        let step = min(3, c.pending)
        let done = c.done + step
        let finished = done + c.skipped + c.failed >= c.total
        let next = Self.summary(
            id: current.id, kind: current.kind, status: finished ? .finished : .running,
            total: c.total, done: done, unchanged: c.unchanged, skipped: c.skipped, failed: c.failed
        )
        run = next
        return ExportDrainReport(steps: step, active: finished ? 0 : 1, runs: [next])
    }

    func retryExport(id: String, itemIds: [String]?) async throws -> ExportRunSummary {
        guard let current = run else { throw APIError.rejected("not_found") }
        let c = current.counts
        let next = Self.summary(id: current.id, kind: current.kind, status: .running, total: c.total,
                                done: c.done, unchanged: c.unchanged, skipped: c.skipped, failed: 0)
        run = next
        return next
    }

    func cancelExport(id: String) async throws -> ExportRunSummary {
        guard let current = run else { throw APIError.rejected("not_found") }
        return current
    }

    func captureExports(captureId: String) async throws -> [CaptureExportLocation] { [] }
}
#endif
