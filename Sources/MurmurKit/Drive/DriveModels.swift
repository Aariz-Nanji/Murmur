import Foundation

// The Google Drive export's wire types, mirrored from the JSON shapes in
// `docs/superpowers/specs/2026-11-20-drive-export-design.md` ("API"). That spec is the contract:
// a field renamed here without it changing there is a bug in this file.
//
// Every type decodes with `CapturePayload.decoder`, the same decoder `Folder` uses, so dates with
// and without fractional seconds both decode. Every public initialiser is spelled out because a
// synthesised memberwise one is internal, and the apps' test doubles for `DriveExporting` have to
// be able to build these.

// MARK: - Enums that tolerate the future

/// Decodes a wire enum, mapping a value this build does not know to `fallback`.
///
/// Why not just throw: these enums sit inside lists. One run with a status added to the backend
/// after this app shipped would otherwise fail the decode of the whole `GET /api/exports`
/// response, and the progress screen would lose every run, not just the new one. Losing the word
/// for one state is better than losing the list.
private func decodeWireEnum<E: RawRepresentable>(
    _ decoder: any Decoder, fallback: E
) throws -> E where E.RawValue == String {
    let raw = try decoder.singleValueContainer().decode(String.self)
    return E(rawValue: raw) ?? fallback
}

/// A user-facing error code, from the spec's closed "Error taxonomy" table.
///
/// `unknown` is a real code in that table ("This lecture couldn't be exported"). `unknownValue` is
/// different: it is what a code this build has never heard of decodes to. Keeping them apart means
/// a new server code is never mistaken for one the server actually sent.
public enum ExportErrorCode: String, Codable, Equatable, Sendable, CaseIterable {
    case notConfigured = "not_configured"
    case notConnected = "not_connected"
    case noDefaultFolder = "no_default_folder"
    case needsReconnect = "needs_reconnect"
    case accountMismatch = "account_mismatch"
    case sessionExpired = "session_expired"
    case exportInProgress = "export_in_progress"
    case destinationMissing = "destination_missing"
    case destinationNoAccess = "destination_no_access"
    case storageFull = "storage_full"
    case rateLimited = "rate_limited"
    case driveUnavailable = "drive_unavailable"
    case notesNotReady = "notes_not_ready"
    case noNotes = "no_notes"
    case captureDeleted = "capture_deleted"
    case folderNotExported = "folder_not_exported"
    case cancelled
    case unknown
    /// Not a server code: the decoding fallback. See the type's comment.
    case unknownValue

    /// The codes the spec documents, in the table's order. Everything except the fallback.
    public static var documented: [ExportErrorCode] { allCases.filter { $0 != .unknownValue } }

    public init(from decoder: any Decoder) throws {
        self = try decodeWireEnum(decoder, fallback: .unknownValue)
    }
}

public enum GoogleConnectionStatus: String, Codable, Equatable, Sendable {
    case active
    case needsReconnect = "needs_reconnect"
    case unknownValue

    public init(from decoder: any Decoder) throws {
        self = try decodeWireEnum(decoder, fallback: .unknownValue)
    }
}

public enum DriveFolderOrigin: String, Codable, Equatable, Sendable {
    /// Chosen by the person in Google's Picker.
    case picked
    /// Made by Murmur: a mirrored folder, or "Create folder" on the export screen.
    case created
    case unknownValue

    public init(from decoder: any Decoder) throws {
        self = try decodeWireEnum(decoder, fallback: .unknownValue)
    }
}

public enum ExportKind: String, Codable, Equatable, Sendable {
    case bulk
    case single
    case unknownValue

    public init(from decoder: any Decoder) throws {
        self = try decodeWireEnum(decoder, fallback: .unknownValue)
    }
}

public enum ExportMode: String, Codable, Equatable, Sendable {
    /// "Match my folders": one Drive folder per Murmur folder, under the destination.
    case mirror
    /// "Choose a folder for each": each Murmur folder goes into the Drive folder it is paired with.
    case map
    case single
    case unknownValue

    public init(from decoder: any Decoder) throws {
        self = try decodeWireEnum(decoder, fallback: .unknownValue)
    }
}

public enum ExportRunStatus: String, Codable, Equatable, Sendable {
    case pending
    case preparing
    case running
    case finished
    /// Google refused the stored key. Nothing advances until the same account connects again.
    case pausedReconnect = "paused_reconnect"
    case failed
    case cancelled
    case unknownValue

    public init(from decoder: any Decoder) throws {
        self = try decodeWireEnum(decoder, fallback: .unknownValue)
    }

    /// Whether the server's runner can move this run forward right now, so calling
    /// `POST /api/exports/run` is worth it. A paused run is still active (it holds the one bulk
    /// slot) but no amount of draining moves it until the person reconnects.
    public var isAdvancing: Bool {
        switch self {
        case .pending, .preparing, .running: return true
        case .finished, .pausedReconnect, .failed, .cancelled, .unknownValue: return false
        }
    }
}

public enum ExportItemStatus: String, Codable, Equatable, Sendable {
    case pending
    case running
    case done
    case skipped
    case failed
    case unknownValue

    public init(from decoder: any Decoder) throws {
        self = try decodeWireEnum(decoder, fallback: .unknownValue)
    }
}

/// What happened to a lecture's Doc when its item finished.
public enum ExportOutcome: String, Codable, Equatable, Sendable {
    case created
    case updated
    /// The content hash matched, so nothing was uploaded.
    case unchanged
    /// The earlier Doc was deleted or trashed in Drive, so a new one was made.
    case recreated
    /// An earlier attempt made the Doc and stopped before recording it; that Doc was used.
    case adopted
    case unknownValue

    public init(from decoder: any Decoder) throws {
        self = try decodeWireEnum(decoder, fallback: .unknownValue)
    }
}

public enum GoogleSessionStatus: String, Codable, Equatable, Sendable {
    /// The browser trip has not come back yet.
    case pending
    case ok
    case cancelled
    case error
    case unknownValue

    public init(from decoder: any Decoder) throws {
        self = try decodeWireEnum(decoder, fallback: .unknownValue)
    }
}

// MARK: - Shared shapes

/// An error from the closed table. `message` is the server's sentence, and is shown as sent.
public struct ExportError: Codable, Equatable, Sendable {
    public let code: ExportErrorCode
    public let message: String

    public init(code: ExportErrorCode, message: String) {
        self.code = code
        self.message = message
    }
}

/// A Drive folder this user's connection may write to.
///
/// `id` is Murmur's row id (`drive_folders.id`), and is what every request that names a folder
/// sends. `driveFolderId` is Google's id, for display and links only.
public struct DriveFolderRef: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let driveFolderId: String
    /// The name as Murmur last saw it in Drive.
    public let name: String
    public let url: URL
    public let origin: DriveFolderOrigin

    /// The `parent` value that means "My Drive" when creating a folder.
    public static let myDriveParent = "root"

    public init(id: String, driveFolderId: String, name: String, url: URL, origin: DriveFolderOrigin) {
        self.id = id
        self.driveFolderId = driveFolderId
        self.name = name
        self.url = url
        self.origin = origin
    }
}

/// The user's Google connection. One per user, shared by all their devices.
public struct GoogleConnection: Codable, Equatable, Sendable {
    public let status: GoogleConnectionStatus
    public let email: String
    public let connectedAt: Date
    public let defaultFolder: DriveFolderRef?

    public init(status: GoogleConnectionStatus, email: String, connectedAt: Date, defaultFolder: DriveFolderRef?) {
        self.status = status
        self.email = email
        self.connectedAt = connectedAt
        self.defaultFolder = defaultFolder
    }

    private enum CodingKeys: String, CodingKey { case status, email, connectedAt, defaultFolder }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(GoogleConnectionStatus.self, forKey: .status)
        email = try c.decode(String.self, forKey: .email)
        connectedAt = try c.decode(Date.self, forKey: .connectedAt)
        defaultFolder = try c.decodeIfPresent(DriveFolderRef.self, forKey: .defaultFolder)
    }
}

/// A Murmur folder paired with an existing Drive folder (map mode).
public struct FolderMapping: Codable, Equatable, Sendable, Identifiable {
    public let folderId: String
    public let folderName: String
    public let driveFolder: DriveFolderRef

    public var id: String { folderId }

    public init(folderId: String, folderName: String, driveFolder: DriveFolderRef) {
        self.folderId = folderId
        self.folderName = folderName
        self.driveFolder = driveFolder
    }
}

// MARK: - Runs and items

public struct ExportRunSummary: Codable, Equatable, Sendable, Identifiable {
    public struct Counts: Codable, Equatable, Sendable {
        public let total: Int
        public let pending: Int
        public let running: Int
        /// Includes `unchanged`.
        public let done: Int
        /// A subset of `done`: finished with nothing uploaded.
        public let unchanged: Int
        public let skipped: Int
        public let failed: Int

        public init(total: Int, pending: Int, running: Int, done: Int, unchanged: Int, skipped: Int, failed: Int) {
            self.total = total
            self.pending = pending
            self.running = running
            self.done = done
            self.unchanged = unchanged
            self.skipped = skipped
            self.failed = failed
        }

        /// Lectures with a final answer: the "37" in "37 of 214". `unchanged` is already in `done`.
        public var processed: Int { done + skipped + failed }
    }

    public let id: String
    public let kind: ExportKind
    public let mode: ExportMode
    public let status: ExportRunStatus
    public let createdAt: Date
    public let finishedAt: Date?
    public let destination: DriveFolderRef?
    public let counts: Counts
    /// Run-level only. Item errors are on `ExportItemSummary`.
    public let error: ExportError?
    /// How long to wait before asking again; nil once the run is no longer active.
    public let nextPollMs: Int?

    /// Whether the server still considers this run active. Driven by `nextPollMs`, which is the
    /// server's own answer, rather than by a client-side reading of `status`.
    public var isActive: Bool { nextPollMs != nil }

    public init(
        id: String, kind: ExportKind, mode: ExportMode, status: ExportRunStatus,
        createdAt: Date, finishedAt: Date?, destination: DriveFolderRef?, counts: Counts,
        error: ExportError?, nextPollMs: Int?
    ) {
        self.id = id
        self.kind = kind
        self.mode = mode
        self.status = status
        self.createdAt = createdAt
        self.finishedAt = finishedAt
        self.destination = destination
        self.counts = counts
        self.error = error
        self.nextPollMs = nextPollMs
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, mode, status, createdAt, finishedAt, destination, counts, error, nextPollMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(ExportKind.self, forKey: .kind)
        mode = try c.decode(ExportMode.self, forKey: .mode)
        status = try c.decode(ExportRunStatus.self, forKey: .status)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        destination = try c.decodeIfPresent(DriveFolderRef.self, forKey: .destination)
        counts = try c.decode(Counts.self, forKey: .counts)
        error = try c.decodeIfPresent(ExportError.self, forKey: .error)
        nextPollMs = try c.decodeIfPresent(Int.self, forKey: .nextPollMs)
    }
}

public struct ExportItemSummary: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let captureId: String
    public let title: String
    public let folderName: String?
    public let status: ExportItemStatus
    public let outcome: ExportOutcome?
    /// For failed and skipped items.
    public let error: ExportError?
    public let docUrl: URL?

    public init(
        id: String, captureId: String, title: String, folderName: String?,
        status: ExportItemStatus, outcome: ExportOutcome?, error: ExportError?, docUrl: URL?
    ) {
        self.id = id
        self.captureId = captureId
        self.title = title
        self.folderName = folderName
        self.status = status
        self.outcome = outcome
        self.error = error
        self.docUrl = docUrl
    }

    private enum CodingKeys: String, CodingKey {
        case id, captureId, title, folderName, status, outcome, error, docUrl
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        captureId = try c.decode(String.self, forKey: .captureId)
        title = try c.decode(String.self, forKey: .title)
        folderName = try c.decodeIfPresent(String.self, forKey: .folderName)
        status = try c.decode(ExportItemStatus.self, forKey: .status)
        outcome = try c.decodeIfPresent(ExportOutcome.self, forKey: .outcome)
        error = try c.decodeIfPresent(ExportError.self, forKey: .error)
        docUrl = try c.decodeIfPresent(URL.self, forKey: .docUrl)
    }
}

/// `GET /api/exports/:id`: the run, and the items the filter asked for.
public struct ExportRunDetail: Codable, Equatable, Sendable {
    public let run: ExportRunSummary
    public let items: [ExportItemSummary]

    public init(run: ExportRunSummary, items: [ExportItemSummary]) {
        self.run = run
        self.items = items
    }
}

/// `POST /api/exports/run`: what one drain did. `active == 0` means stop calling.
public struct ExportDrainReport: Codable, Equatable, Sendable {
    public let steps: Int
    public let active: Int
    public let runs: [ExportRunSummary]

    public init(steps: Int, active: Int, runs: [ExportRunSummary]) {
        self.steps = steps
        self.active = active
        self.runs = runs
    }
}

/// Where one lecture already is in Drive: the "In Drive: Maths · Open" line.
///
/// The server sends either a full `DriveFolderRef` or, for a folder Murmur no longer has a row
/// for, `{ driveFolderId, name: null }`. Both are flattened here so a view never has to switch on
/// the shape.
public struct CaptureExportLocation: Codable, Equatable, Sendable {
    /// The folder's row, when Murmur still has one.
    public let folder: DriveFolderRef?
    /// Google's id for the folder the Doc was exported into. Always present.
    public let driveFolderId: String
    public let docUrl: URL
    public let exportedAt: Date

    /// The folder's name as last seen, or nil when Murmur does not know it.
    public var folderName: String? { folder?.name }

    public init(folder: DriveFolderRef?, driveFolderId: String, docUrl: URL, exportedAt: Date) {
        self.folder = folder
        self.driveFolderId = driveFolderId
        self.docUrl = docUrl
        self.exportedAt = exportedAt
    }

    private enum CodingKeys: String, CodingKey { case destination, docUrl, exportedAt }
    private struct BareDestination: Codable { let driveFolderId: String; let name: String? }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let ref = try? c.decode(DriveFolderRef.self, forKey: .destination) {
            folder = ref
            driveFolderId = ref.driveFolderId
        } else {
            folder = nil
            driveFolderId = try c.decode(BareDestination.self, forKey: .destination).driveFolderId
        }
        docUrl = try c.decode(URL.self, forKey: .docUrl)
        exportedAt = try c.decode(Date.self, forKey: .exportedAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let folder {
            try c.encode(folder, forKey: .destination)
        } else {
            try c.encode(BareDestination(driveFolderId: driveFolderId, name: nil), forKey: .destination)
        }
        try c.encode(docUrl, forKey: .docUrl)
        try c.encode(exportedAt, forKey: .exportedAt)
    }
}

// MARK: - Connection and picker trips

/// `POST /api/google/connection/start` and `POST /api/google/picker/start`.
///
/// The app opens `authorizeUrl` in a web auth session and, when it ends, always asks
/// `googleSession(id: sessionId)` for the outcome rather than trusting the callback URL.
public struct GoogleAuthStart: Codable, Equatable, Sendable {
    public let sessionId: String
    public let authorizeUrl: URL
    public let callbackScheme: String

    public init(sessionId: String, authorizeUrl: URL, callbackScheme: String) {
        self.sessionId = sessionId
        self.authorizeUrl = authorizeUrl
        self.callbackScheme = callbackScheme
    }
}

/// `GET /api/google/sessions/:id`: how one browser trip ended.
public struct GoogleSessionResult: Codable, Equatable, Sendable {
    public let status: GoogleSessionStatus
    public let error: ExportError?
    /// The folders picked on this trip, if it was a pick.
    public let folders: [DriveFolderRef]

    public init(status: GoogleSessionStatus, error: ExportError?, folders: [DriveFolderRef]) {
        self.status = status
        self.error = error
        self.folders = folders
    }

    private enum CodingKeys: String, CodingKey { case status, error, folders }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(GoogleSessionStatus.self, forKey: .status)
        error = try c.decodeIfPresent(ExportError.self, forKey: .error)
        folders = try c.decodeIfPresent([DriveFolderRef].self, forKey: .folders) ?? []
    }
}

/// `DELETE /api/google/connection`.
public struct GoogleDisconnection: Codable, Equatable, Sendable {
    public let disconnected: Bool
    /// Whether Google confirmed it cancelled the key. False does not undo the disconnect.
    public let revoked: Bool
    public let cancelledRuns: Int

    public init(disconnected: Bool, revoked: Bool, cancelledRuns: Int) {
        self.disconnected = disconnected
        self.revoked = revoked
        self.cancelledRuns = cancelledRuns
    }
}
