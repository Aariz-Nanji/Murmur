import Foundation

/// The Drive export routes, one method each, as a seam: the apps' view models and
/// `ExportProgressDriver` depend on this rather than on `MurmurAPIClient`, so their tests need no
/// network. `MurmurAPIClient` is the real conformer.
///
/// Errors: `APIError` as for every other route (`404 not_found` arrives as
/// `.rejected("not_found")`, an unconfigured deployment as `.notConfigured`), plus
/// `DriveAPIError.conflict` for a `409`.
///
/// No default implementations, for the reason `CaptureSyncing` gives: a test double that silently
/// answers for a method it forgot to implement hides the call the test was about.
public protocol DriveExporting: Sendable {
    /// `GET /api/google/connection`. Nil when no Google account is connected.
    func googleConnection() async throws -> GoogleConnection?
    /// `POST /api/google/connection/start`.
    func startGoogleConnect() async throws -> GoogleAuthStart
    /// `GET /api/google/sessions/:id`. The authority on how a browser trip ended.
    func googleSession(id: String) async throws -> GoogleSessionResult
    /// `DELETE /api/google/connection`.
    func disconnectGoogle() async throws -> GoogleDisconnection
    /// `PUT /api/google/connection/default-folder`. `ref` is a `DriveFolderRef.id`.
    func setDefaultFolder(ref: String) async throws -> GoogleConnection
    /// `POST /api/google/picker/start`.
    func startPicker(target: PickTarget, multiple: Bool) async throws -> GoogleAuthStart
    /// `GET /api/drive/folders`.
    func driveFolders() async throws -> [DriveFolderRef]
    /// `POST /api/drive/folders`. `parent` is a `DriveFolderRef.id` or `DriveFolderRef.myDriveParent`.
    /// Reuse `requestId` when retrying the same tap: the server then returns the same folder.
    func createDriveFolder(name: String, parent: String, requestId: UUID, mapFolderId: String?) async throws -> DriveFolderRef
    /// `GET /api/drive/mappings`.
    func mappings() async throws -> [FolderMapping]
    /// `PUT /api/drive/mappings/:folderId`. Answers the Drive folder now paired.
    func setMapping(folderId: String, ref: String) async throws -> DriveFolderRef
    /// `DELETE /api/drive/mappings/:folderId`. Whether a pairing was there to remove.
    func removeMapping(folderId: String) async throws -> Bool
    /// `POST /api/exports`. A second bulk run throws `DriveAPIError.conflict(.exportInProgress, runId:)`.
    func startExport(_ request: ExportRequest) async throws -> ExportRunSummary
    /// `GET /api/exports?active=true`, newest first.
    func activeExports() async throws -> [ExportRunSummary]
    /// `GET /api/exports/:id?items=…`.
    func export(id: String, items: ExportItemFilter) async throws -> ExportRunDetail
    /// `POST /api/exports/run`: one drain of this user's runs, up to the server's budget.
    func runExports() async throws -> ExportDrainReport
    /// `POST /api/exports/:id/retry`. Nil `itemIds` retries every failed item.
    func retryExport(id: String, itemIds: [String]?) async throws -> ExportRunSummary
    /// `POST /api/exports/:id/cancel`.
    func cancelExport(id: String) async throws -> ExportRunSummary
    /// `GET /api/captures/:id/exports`: where this lecture already is in Drive.
    func captureExports(captureId: String) async throws -> [CaptureExportLocation]
}

/// Call-site conveniences. These forward to a required method, so they cannot hide a missing one.
extension DriveExporting {
    public func startPicker(target: PickTarget) async throws -> GoogleAuthStart {
        try await startPicker(target: target, multiple: false)
    }

    public func export(id: String) async throws -> ExportRunDetail {
        try await export(id: id, items: .failed)
    }

    public func retryExport(id: String) async throws -> ExportRunSummary {
        try await retryExport(id: id, itemIds: nil)
    }
}

/// Which items `GET /api/exports/:id` returns with the run.
public enum ExportItemFilter: String, Sendable, Equatable {
    case failed
    case skipped
    case all
}

/// A Drive export route answered `409`.
///
/// A separate type rather than a new `APIError` case: `APIError` is switched over exhaustively
/// elsewhere in MurmurKit (`NoteQueueAlert`), and a new case there would change code the note
/// pipeline owns. Only the Drive routes answer `409`, so only they throw this.
public enum DriveAPIError: LocalizedError, Equatable, Sendable {
    /// `code` is the body's `error`: `export_in_progress` (with the running run's id),
    /// `not_connected`, `needs_reconnect` or `no_default_folder`. An unreadable body is
    /// `.unknownValue`.
    case conflict(code: ExportErrorCode, runId: String?)

    /// A conflict is a state of the account, not a blip; resending the same request is refused
    /// again until the person does something.
    public var isRetryable: Bool { false }

    public var errorDescription: String? {
        switch self {
        case let .conflict(code, _): return DriveExportText.message(for: code)
        }
    }
}
