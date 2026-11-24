import Foundation

public enum APIError: LocalizedError, Equatable, Sendable {
    /// The device key is missing, unknown or revoked.
    case unauthorized
    /// The bootstrap secret was wrong or absent.
    case forbidden
    /// The server understood the request and refused it. Resending unchanged will not help.
    case rejected(String)
    /// The deployment is missing something the request needs — an API key it has never been
    /// given, typically. The detail names the setting and never its value.
    ///
    /// Separate from `.server` because it is the one 5xx that never heals on its own: telling the
    /// user "it will retry" would be false, and would hide the only actionable thing there is.
    case notConfigured(String)
    case server(Int)
    case transport(String)

    /// Whether trying again later could plausibly succeed.
    ///
    /// This is the only thing the queue needs from an error, and getting it wrong is expensive
    /// in both directions: retrying a rejected payload loops forever, and giving up on a 503
    /// loses a lecture to a thirty-second outage.
    public var isRetryable: Bool {
        switch self {
        case .server, .transport: return true
        case .unauthorized, .forbidden, .rejected, .notConfigured: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unauthorized: return "This device is not authorised. Register it again in Settings."
        case .forbidden: return "Registration was refused."
        case .rejected(let detail): return "The server rejected this recording: \(detail)"
        case .notConfigured(let detail): return "The server is not set up to do that yet: \(detail)."
        case .server(let code): return "The server had a problem (HTTP \(code)). It will retry."
        case .transport(let detail): return "Could not reach the server: \(detail)"
        }
    }
}

public struct SyncOutcome: Equatable, Sendable {
    public let id: String
    /// False when the server already had this `clientId` — a successful idempotent replay.
    public let created: Bool

    // Explicitly public: this is the return type of a public protocol method, and a synthesised
    // memberwise initialiser is only internal. Without this, nothing outside MurmurKit could
    // implement `CaptureSyncing` — including a test double in the iOS app target.
    public init(id: String, created: Bool) {
        self.id = id
        self.created = created
    }
}

public struct DeviceRegistration: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    /// Returned exactly once. Store it in the Keychain immediately; it cannot be fetched again.
    public let key: String
}

/// What one pass of the server's note queue accomplished, and what it still owes.
///
/// The two halves answer different questions, and only the second one is safe to loop on.
///
/// `steps`/`done`/`failed` describe what *this invocation* managed. All three zero is
/// **ambiguous**: the queue may be empty, or every claim may have lost a race to another worker —
/// which on this deployment is routine, because a sync fires an eager server-side drain that can
/// hold a job for most of a minute while the phone is nudging at the same moment.
///
/// `outstanding` describes the queue itself and has no such ambiguity: it counts jobs that are
/// neither finished nor abandoned, whoever is currently holding them, so zero means zero.
/// `retryInMs` says how long before the earliest of them can be worked — zero when one is
/// claimable now, a backoff gate when one is waiting out a failure, a short poll when the only
/// work left is in someone else's hands.
///
/// Both are optional because a deployment older than this field will not send them. A client that
/// does not see them has to fall back to timing around the ambiguity; see `NoteJobDriver`.
public struct JobRunReport: Codable, Equatable, Sendable {
    public let steps: Int
    public let done: Int
    public let failed: Int
    public let outstanding: Int?
    public let retryInMs: Int?

    public init(steps: Int, done: Int, failed: Int, outstanding: Int? = nil, retryInMs: Int? = nil) {
        self.steps = steps
        self.done = done
        self.failed = failed
        self.outstanding = outstanding
        self.retryInMs = retryInMs
    }

    /// True when this pass moved nothing. Says nothing about whether work remains — see above.
    public var isIdle: Bool { steps == 0 && done == 0 && failed == 0 }
}

/// What the server did with a request to regenerate a capture's notes.
///
/// `alreadyRunning` is the field that stops the phone from lying. A regenerate used to reset
/// whatever job was there — clearing chunk summaries already paid for and re-pinning the job to
/// the premium model — so "queued on a different, stronger model" was always true and always
/// expensive. The server now leaves an unfinished job alone, which means the phone can be told
/// "there is already a version on the way, on *this* model" and can say so instead of claiming
/// credit for a job it did not queue.
///
/// Both fields are optional on the wire: a deployment older than them answers 202 with neither,
/// which decodes as "queued, model unknown", the same thing the phone used to assume.
public struct RegenerationRequest: Codable, Equatable, Sendable {
    /// The model the job will actually run on, as the server named it. Nil when it did not say.
    public let model: String?
    /// True when a job for this capture was already unfinished, so nothing was re-queued and
    /// nothing already generated was discarded.
    public let alreadyRunning: Bool

    public init(model: String?, alreadyRunning: Bool) {
        self.model = model
        self.alreadyRunning = alreadyRunning
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        alreadyRunning = try container.decodeIfPresent(Bool.self, forKey: .alreadyRunning) ?? false
    }
}

/// The seam the sync queue depends on, so the queue's tests need no network at all.
///
/// Two methods rather than one since a recording can be started from inside a folder. The filing
/// cannot ride along with `sync`: `POST /api/captures` does not read `folderId` — it is not in
/// the server's `parseCapturePayload` and not in the row `syncCapture` writes — so a capture is
/// born unfiled whatever the phone sends, and the only way to file it is the `PATCH` that
/// `updateCapture` performs once the capture exists and has an id. Putting the second call behind
/// the same protocol is what lets `SyncQueue` own both halves, which is what makes the folder
/// durable; see `QueuedCapture.filing`.
///
/// Deliberately *not* given a default implementation in an extension. A default would let a
/// conformer — a test double especially — silently answer "filed" without filing anything, and
/// the assertion that matters most in this suite is that the filing actually went out.
public protocol CaptureSyncing: Sendable {
    func sync(_ payload: CapturePayload) async throws -> SyncOutcome

    @discardableResult
    func updateCapture(id: String, _ update: CaptureUpdate) async throws -> CaptureEdited
}

public struct MurmurAPIClient: CaptureSyncing {

    private let baseURL: URL
    private let deviceKey: String
    private let session: URLSession
    private let timeouts: MurmurAPITimeouts

    /// The session every Murmur request goes through, unless a test supplies its own.
    ///
    /// **Not `URLSession.shared`, and that is the point.** The shared session is process-wide, so
    /// there is nowhere to put a timeout that belongs to this API: setting
    /// `timeoutIntervalForRequest` on `URLSession.shared.configuration` either does nothing (the
    /// shared session's configuration is a copy) or, if it did work, would silently stretch the
    /// patience of every unrelated request the process ever makes. A purpose-built session is the
    /// only place `timeoutIntervalForResource` can honestly live.
    ///
    /// One instance for the process, created once. `MurmurAPIClient` is a value type that call
    /// sites construct freely — every reload of the library and every nudge makes one — and a
    /// `URLSession` per client would be a leak: a session created with `init(configuration:)`
    /// retains itself until `invalidateAndCancel()` or `finishTasksAndInvalidate()`, and nothing
    /// here has a lifetime to hang that on.
    ///
    /// `ephemeral` rather than `default`: nothing this API returns should be written to a
    /// URL cache on disk, and every response here is either authenticated or a one-shot report.
    public static let sharedSession: URLSession = makeSession(timeouts: .default)

    /// Build a session that applies `timeouts`. Exposed so tests can build one the same way.
    ///
    /// `timeoutIntervalForRequest` here is only the fallback for requests that do not set their
    /// own: each call below stamps the bound its endpoint actually needs onto the `URLRequest`,
    /// which takes precedence. What *cannot* be set per request is
    /// `timeoutIntervalForResource` — it is a session-level setting, which is the second reason
    /// `URLSession.shared` could never have carried this.
    public static func makeSession(timeouts: MurmurAPITimeouts) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeouts.standard
        configuration.timeoutIntervalForResource = timeouts.resource
        return URLSession(configuration: configuration)
    }

    public init(
        baseURL: URL,
        deviceKey: String,
        session: URLSession = MurmurAPIClient.sharedSession,
        timeouts: MurmurAPITimeouts = .default
    ) {
        self.baseURL = baseURL
        self.deviceKey = deviceKey
        self.session = session
        self.timeouts = timeouts
    }

    public func sync(_ payload: CapturePayload) async throws -> SyncOutcome {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/captures"))
        request.httpMethod = "POST"
        // A whole lecture's transcript going up, possibly on cellular. See `capturePayload`.
        request.timeoutInterval = timeouts.capturePayload
        request.setValue("Bearer \(deviceKey)", forHTTPHeaderField: "authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try CapturePayload.encoder.encode(payload)

        let (data, status) = try await send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        struct Response: Decodable { let id: String; let created: Bool }
        do {
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            return SyncOutcome(id: decoded.id, created: decoded.created)
        } catch {
            throw APIError.rejected("unreadable response from the server")
        }
    }

    /// Every capture this device can see, newest first — or one folder's worth.
    ///
    /// The server does the ordering; this deliberately does not re-sort. Two sources of truth
    /// about ordering eventually disagree, and the one the user sees should be the one the
    /// server paginates by.
    ///
    /// The filter goes through `FolderFilter.queryValue`, which is the only thing that knows that
    /// "everything" means *omitting* the parameter. Interpolating an optional id into the URL
    /// would produce `?folderId=`, which the server rejects outright rather than treating as
    /// "everything" — so the library's default view would 400.
    public func listCaptures(in filter: FolderFilter = .all) async throws -> [CaptureSummary] {
        var request = authorised(URLRequest(url: Self.capturesURL(base: baseURL, filter: filter)))
        // A page of titles and timestamps — no transcripts, no model. See `standard`.
        request.timeoutInterval = timeouts.standard
        let (data, status) = try await Self.send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        struct Response: Decodable { let items: [CaptureSummary] }
        do {
            return try CapturePayload.decoder.decode(Response.self, from: data).items
        } catch {
            throw APIError.rejected("unreadable capture list")
        }
    }

    private static func capturesURL(base: URL, filter: FolderFilter) -> URL {
        let url = base.appendingPathComponent("api/captures")
        guard let value = filter.queryValue else { return url }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.queryItems = [URLQueryItem(name: "folderId", value: value)]
        return components.url ?? url
    }

    /// One capture, with its transcript, bookmarks and any generated notes.
    public func fetchCapture(id: String) async throws -> CaptureDetail {
        var request = authorised(URLRequest(url: baseURL.appendingPathComponent("api/captures/\(id)")))
        // The same lecture coming back down, transcript and all. See `capturePayload`.
        request.timeoutInterval = timeouts.capturePayload
        let (data, status) = try await Self.send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        do {
            return try CapturePayload.decoder.decode(CaptureDetail.self, from: data)
        } catch {
            throw APIError.rejected("unreadable capture")
        }
    }

    /// Ask the server to work its note queue, once.
    ///
    /// Generation is server-side and takes minutes, so the phone does not wait for notes — it
    /// drives the queue one invocation at a time and finds the result on a later refresh. The
    /// server does as much as fits inside its function ceiling and returns what it managed, so a
    /// single call is rarely enough to finish a lecture; `NoteJobDriver` is the thing that loops.
    @discardableResult
    public func runNoteJobs() async throws -> JobRunReport {
        var request = authorised(URLRequest(url: baseURL.appendingPathComponent("api/jobs/run")))
        request.httpMethod = "POST"
        // The one request that is silent for minutes by design. Sized against the route's own
        // `maxDuration`, which is what `DRAIN_BUDGET_MS` is carved out of. See `queueDrain`.
        request.timeoutInterval = timeouts.queueDrain

        let (data, status) = try await Self.send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        do {
            return try JSONDecoder().decode(JobRunReport.self, from: data)
        } catch {
            throw APIError.rejected("unreadable job report")
        }
    }

    /// Queue a fresh set of notes for a capture, on the premium model. Existing versions are kept.
    ///
    /// Returns as soon as the job is queued — 202, not 200. The notes themselves arrive minutes
    /// later, which is why nothing here returns a `NoteVersion`.
    @discardableResult
    public func regenerateNotes(captureId: String) async throws -> RegenerationRequest {
        var request = authorised(URLRequest(
            url: baseURL.appendingPathComponent("api/captures/\(captureId)/notes")
        ))
        request.httpMethod = "POST"
        // Answers 202 as soon as the row exists; it never waits for a model. See `standard`.
        request.timeoutInterval = timeouts.standard

        let (data, status) = try await Self.send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        // Unlike every other response here, an unreadable body is *not* an error. The server
        // said 202: the request was accepted and a job exists. What the body adds is which model
        // and whether one was already running, both of which only affect the wording of a
        // message — and a server older than those fields sends neither. Throwing would turn a
        // successful regenerate into an alert.
        guard let decoded = try? JSONDecoder().decode(RegenerationRequest.self, from: data) else {
            return RegenerationRequest(model: nil, alreadyRunning: false)
        }
        return decoded
    }

    // MARK: - Editing and deleting a capture

    /// Rename a recording, file it into a folder, or take it out of one.
    ///
    /// One endpoint for both because the server has one, and for the same reason: they are the
    /// same write on the same row, and splitting them would give a client two requests that can
    /// half-fail. Answers with only the fields that can have changed — see `CaptureEdited`.
    ///
    /// The body is `CaptureUpdate`'s hand-written encoding, which is the only thing standing
    /// between a rename and a silent unfiling. Read the comment on that type before touching this.
    @discardableResult
    public func updateCapture(id: String, _ update: CaptureUpdate) async throws -> CaptureEdited {
        // Refused here rather than sent and rejected: the server's 400 says the same thing a
        // network round trip later, and by then the user is looking at a spinner.
        guard update.changesSomething else { throw CaptureEditError.nothingToChange }

        var request = authorised(URLRequest(url: baseURL.appendingPathComponent("api/captures/\(id)")))
        request.httpMethod = "PATCH"
        // A title and maybe a uuid, against one indexed update. See `standard`.
        request.timeoutInterval = timeouts.standard
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONEncoder().encode(update)

        let (data, status) = try await Self.send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        do {
            return try JSONDecoder().decode(CaptureEdited.self, from: data)
        } catch {
            throw APIError.rejected("unreadable response to the change")
        }
    }

    /// Delete a recording, with its transcript, bookmarks and every version of its notes.
    ///
    /// **The one irreversible thing this app can do.** There is no soft delete and no undo on
    /// either side, which is why the confirmation lives on the device next to the person who can
    /// still see what they are about to lose, and why nothing here retries: an `APIError.rejected`
    /// from this call means the recording is still there, which is the safe direction.
    ///
    /// Returns the id the server confirmed, so a caller draining several deletions can tell which
    /// one it is being answered about.
    @discardableResult
    public func deleteCapture(id: String) async throws -> String {
        var request = authorised(URLRequest(url: baseURL.appendingPathComponent("api/captures/\(id)")))
        request.httpMethod = "DELETE"
        // One delete and its cascades, all indexed. See `standard`.
        request.timeoutInterval = timeouts.standard

        let (data, status) = try await Self.send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        struct Response: Decodable { let deleted: Bool; let id: String }
        do {
            return try JSONDecoder().decode(Response.self, from: data).id
        } catch {
            // Unlike the regenerate endpoint, an unreadable body here is an error. A 200 does mean
            // the row is gone, but a caller that cannot read *which* row is gone has nothing it
            // can safely do with that, and quietly returning the id it asked about would be
            // asserting something this function did not verify.
            throw APIError.rejected("unreadable response to the deletion")
        }
    }

    // MARK: - Folders

    /// Every folder, with its capture count, ordered by name.
    ///
    /// Unpaged, because the server does not page it: folders are made by hand, so there are tens.
    public func listFolders() async throws -> [Folder] {
        var request = authorised(URLRequest(url: baseURL.appendingPathComponent("api/folders")))
        // Tens of names and counts. See `standard`.
        request.timeoutInterval = timeouts.standard
        let (data, status) = try await Self.send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        struct Response: Decodable { let items: [Folder] }
        do {
            return try CapturePayload.decoder.decode(Response.self, from: data).items
        } catch {
            throw APIError.rejected("unreadable folder list")
        }
    }

    /// Make a folder, optionally with a colour the user picked.
    ///
    /// Not idempotent on the name, deliberately, and this must not paper over that: two folders
    /// called "Week 3" are the user's business, and returning an existing one instead would file
    /// the next recording somewhere they did not choose.
    ///
    /// `tint: nil` omits the key, which is what every build before colours sent and what the server
    /// reads as "the user did not choose" — so the folder comes back with a null tint and the phone
    /// derives it. On a create, absent and null mean the same thing; see `FolderCreation`.
    public func createFolder(name: String, tint: FolderTint? = nil, subject: FolderSubject? = nil) async throws -> Folder {
        try await sendFolderBody(
            try FolderCreation(name: name, tint: tint, subject: subject),
            method: "POST", path: "api/folders", failure: "unreadable new folder"
        )
    }

    /// Rename a folder, recolour it, or both.
    ///
    /// The body is `FolderUpdate`'s hand-written encoding, which is the only thing standing between
    /// a rename and a silently reset colour: the server distinguishes an absent `tint` from
    /// `tint: null`, and a synthesised `Encodable` cannot. Read the comment on that type before
    /// touching this.
    @discardableResult
    public func updateFolder(id: String, _ update: FolderUpdate) async throws -> Folder {
        // Refused here rather than sent and rejected: the server's `400 body must contain name or
        // tint` says the same thing a round trip later, by which point the user is on a spinner.
        guard update.changesSomething else { throw CaptureEditError.nothingToChange }

        return try await sendFolderBody(
            update, method: "PATCH", path: "api/folders/\(id)",
            failure: "unreadable edited folder"
        )
    }

    /// Rename a folder and say nothing about its colour. Nothing filed in it is rewritten — the
    /// name lives on the folder row alone.
    ///
    /// Kept as its own call, on top of `updateFolder`, because "rename" is what three call sites
    /// actually mean and `FolderUpdate.rename(to:)` is the thing that guarantees no `tint` key goes
    /// out with it. A call site building its own `FolderUpdate` from a sheet's state is the one
    /// that resets a colour it never meant to touch.
    public func renameFolder(id: String, name: String) async throws -> Folder {
        try await updateFolder(id: id, FolderUpdate.rename(to: name))
    }

    /// Delete a folder. **Every recording in it survives, unfiled.**
    ///
    /// The returned `unfiled` count is how many moved. The caller is expected to have said so
    /// *before* calling this, using the count from `listFolders` — a warning that arrives with the
    /// result is not a warning.
    @discardableResult
    public func deleteFolder(id: String) async throws -> FolderDeletion {
        var request = authorised(URLRequest(url: baseURL.appendingPathComponent("api/folders/\(id)")))
        request.httpMethod = "DELETE"
        // One delete, plus the foreign key's `SET NULL` sweep over an indexed column. See `standard`.
        request.timeoutInterval = timeouts.standard

        let (data, status) = try await Self.send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        do {
            return try JSONDecoder().decode(FolderDeletion.self, from: data)
        } catch {
            throw APIError.rejected("unreadable response to the folder deletion")
        }
    }

    /// The shared plumbing of `createFolder` and `updateFolder`, which differ only in verb, path
    /// and body.
    ///
    /// Shared down to the request and no further. The *bodies* are deliberately two types with two
    /// encoders — see `FolderCreation` and `FolderUpdate` — because the two endpoints disagree
    /// about what an absent `tint` means, and one body type shared between them is how that
    /// disagreement gets flattened into a bug. What is genuinely common is the envelope: the
    /// authorisation header, the timeout, and what an unreadable response means.
    private func sendFolderBody(
        _ body: some Encodable, method: String, path: String, failure: String
    ) async throws -> Folder {
        var request = authorised(URLRequest(url: baseURL.appendingPathComponent(path)))
        request.httpMethod = method
        // One insert or one update. See `standard`.
        request.timeoutInterval = timeouts.standard
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, status) = try await Self.send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        do {
            return try CapturePayload.decoder.decode(Folder.self, from: data)
        } catch {
            throw APIError.rejected(failure)
        }
    }

    private func authorised(_ request: URLRequest) -> URLRequest {
        var request = request
        request.setValue("Bearer \(deviceKey)", forHTTPHeaderField: "authorization")
        return request
    }

    public static func register(
        name: String,
        baseURL: URL,
        bootstrapSecret: String,
        session: URLSession = MurmurAPIClient.sharedSession,
        timeouts: MurmurAPITimeouts = .default
    ) async throws -> DeviceRegistration {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/devices"))
        request.httpMethod = "POST"
        // One insert behind one secret comparison. See `standard`.
        request.timeoutInterval = timeouts.standard
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(bootstrapSecret, forHTTPHeaderField: "x-bootstrap-secret")
        request.httpBody = try JSONEncoder().encode(["name": name])

        let (data, status) = try await send(request, using: session)
        try throwIfFailure(status: status, data: data)

        do {
            return try JSONDecoder().decode(DeviceRegistration.self, from: data)
        } catch {
            throw APIError.rejected("unreadable registration response")
        }
    }

    // MARK: - Plumbing

    private func send(_ request: URLRequest, using session: URLSession) async throws -> (Data, Int) {
        try await Self.send(request, using: session)
    }

    private static func send(_ request: URLRequest, using session: URLSession) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (data, status)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
    }

    private static func throwIfFailure(status: Int, data: Data) throws {
        switch status {
        case 200...299:
            return
        case 401:
            throw APIError.unauthorized
        case 403:
            throw APIError.forbidden
        case 400...499:
            // `detail` when the payload was malformed, `error` otherwise. Neither ever contains
            // credential material — the backend is careful about that and so is this.
            let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let detail = (body?["detail"] as? String) ?? (body?["error"] as? String) ?? "HTTP \(status)"
            throw APIError.rejected(detail)
        default:
            // A 503 `not_configured` is a deployment that has never been given a key, so it will
            // still be a 503 in ten minutes. Reporting it as a transient server problem would be
            // a lie told on the one screen where the user just pressed a button.
            if let detail = notConfiguredDetail(in: data) {
                throw APIError.notConfigured(detail)
            }
            throw APIError.server(status)
        }
    }

    /// The `detail` of a `not_configured` body, which names a setting and never its value.
    private static func notConfiguredDetail(in data: Data) -> String? {
        guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["error"] as? String == "not_configured"
        else { return nil }
        return (body["detail"] as? String) ?? "a required setting is missing"
    }
}

// MARK: - Google Drive export

/// The Drive export routes (`docs/superpowers/specs/2026-11-20-drive-export-design.md`, "API").
///
/// In an extension at the end of this file, rather than its own file, because it needs the
/// client's private plumbing — `authorised`, `send` and `throwIfFailure` — and making those
/// internal would hand them to the whole module.
extension MurmurAPIClient: DriveExporting {

    public func googleConnection() async throws -> GoogleConnection? {
        struct Response: Decodable { let connection: GoogleConnection? }
        return try await drive("GET", "api/google/connection", as: Response.self,
                               failure: "unreadable Google connection").connection
    }

    public func startGoogleConnect() async throws -> GoogleAuthStart {
        try await drive("POST", "api/google/connection/start", body: EmptyBody(),
                        as: GoogleAuthStart.self, failure: "unreadable connect response")
    }

    public func googleSession(id: String) async throws -> GoogleSessionResult {
        try await drive("GET", "api/google/sessions/\(id)", as: GoogleSessionResult.self,
                        failure: "unreadable Google session")
    }

    public func disconnectGoogle() async throws -> GoogleDisconnection {
        try await drive("DELETE", "api/google/connection", as: GoogleDisconnection.self,
                        failure: "unreadable disconnect response")
    }

    public func setDefaultFolder(ref: String) async throws -> GoogleConnection {
        struct Response: Decodable { let connection: GoogleConnection }
        return try await drive("PUT", "api/google/connection/default-folder",
                               body: ["driveFolderRef": ref], as: Response.self,
                               failure: "unreadable Google connection").connection
    }

    public func startPicker(target: PickTarget, multiple: Bool) async throws -> GoogleAuthStart {
        struct Body: Encodable { let target: PickTarget; let multiple: Bool }
        return try await drive("POST", "api/google/picker/start",
                               body: Body(target: target, multiple: multiple),
                               as: GoogleAuthStart.self, failure: "unreadable picker response")
    }

    public func driveFolders() async throws -> [DriveFolderRef] {
        struct Response: Decodable { let items: [DriveFolderRef] }
        return try await drive("GET", "api/drive/folders", as: Response.self,
                               failure: "unreadable Drive folder list").items
    }

    public func createDriveFolder(
        name: String, parent: String, requestId: UUID, mapFolderId: String?
    ) async throws -> DriveFolderRef {
        // `requestId` lowercased, as every uuid this client sends: the server compares it as text.
        struct Body: Encodable { let name: String; let parent: String; let requestId: String; let mapFolderId: String? }
        struct Response: Decodable { let folder: DriveFolderRef }
        let body = Body(name: name, parent: parent, requestId: requestId.uuidString.lowercased(),
                        mapFolderId: mapFolderId)
        return try await drive("POST", "api/drive/folders", body: body, as: Response.self,
                               failure: "unreadable new Drive folder").folder
    }

    public func mappings() async throws -> [FolderMapping] {
        struct Response: Decodable { let items: [FolderMapping] }
        return try await drive("GET", "api/drive/mappings", as: Response.self,
                               failure: "unreadable folder pairings").items
    }

    public func setMapping(folderId: String, ref: String) async throws -> DriveFolderRef {
        struct Response: Decodable { let folderId: String; let driveFolder: DriveFolderRef }
        return try await drive("PUT", "api/drive/mappings/\(folderId)", body: ["driveFolderRef": ref],
                               as: Response.self, failure: "unreadable folder pairing").driveFolder
    }

    public func removeMapping(folderId: String) async throws -> Bool {
        struct Response: Decodable { let folderId: String; let removed: Bool }
        return try await drive("DELETE", "api/drive/mappings/\(folderId)", as: Response.self,
                               failure: "unreadable folder pairing").removed
    }

    public func startExport(_ request: ExportRequest) async throws -> ExportRunSummary {
        struct Response: Decodable { let run: ExportRunSummary }
        return try await drive("POST", "api/exports", body: request, as: Response.self,
                               failure: "unreadable export").run
    }

    public func activeExports() async throws -> [ExportRunSummary] {
        struct Response: Decodable { let items: [ExportRunSummary] }
        return try await drive(
            "GET", "api/exports",
            query: [URLQueryItem(name: "active", value: "true"), URLQueryItem(name: "limit", value: "20")],
            as: Response.self, failure: "unreadable export list"
        ).items
    }

    public func export(id: String, items: ExportItemFilter) async throws -> ExportRunDetail {
        try await drive("GET", "api/exports/\(id)", query: [URLQueryItem(name: "items", value: items.rawValue)],
                        as: ExportRunDetail.self, failure: "unreadable export")
    }

    public func runExports() async throws -> ExportDrainReport {
        // The route works for up to `EXPORT_DRAIN_BUDGET_MS` (25 s) inside a `maxDuration` of
        // 60 s, so `standard` (60 s) would race the server's own ceiling. `queueDrain` outlasts it.
        try await drive("POST", "api/exports/run", body: EmptyBody(), timeout: timeouts.queueDrain,
                        as: ExportDrainReport.self, failure: "unreadable export progress")
    }

    public func retryExport(id: String, itemIds: [String]?) async throws -> ExportRunSummary {
        struct Body: Encodable { let itemIds: [String]? }
        struct Response: Decodable { let run: ExportRunSummary }
        return try await drive("POST", "api/exports/\(id)/retry", body: Body(itemIds: itemIds),
                               as: Response.self, failure: "unreadable export").run
    }

    public func cancelExport(id: String) async throws -> ExportRunSummary {
        struct Response: Decodable { let run: ExportRunSummary }
        return try await drive("POST", "api/exports/\(id)/cancel", as: Response.self,
                               failure: "unreadable export").run
    }

    public func captureExports(captureId: String) async throws -> [CaptureExportLocation] {
        struct Response: Decodable { let items: [CaptureExportLocation] }
        return try await drive("GET", "api/captures/\(captureId)/exports", as: Response.self,
                               failure: "unreadable export locations").items
    }

    // MARK: Plumbing

    /// `{}`, for the routes whose documented request is an empty object.
    private struct EmptyBody: Encodable {}

    private func drive<Response: Decodable>(
        _ method: String, _ path: String, query: [URLQueryItem] = [],
        timeout: TimeInterval? = nil, as type: Response.Type, failure: String
    ) async throws -> Response {
        try await drive(method, path, query: query, bodyData: nil, timeout: timeout, as: type, failure: failure)
    }

    private func drive<Response: Decodable>(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: some Encodable,
        timeout: TimeInterval? = nil, as type: Response.Type, failure: String
    ) async throws -> Response {
        try await drive(method, path, query: query, bodyData: try JSONEncoder().encode(body),
                        timeout: timeout, as: type, failure: failure)
    }

    private func drive<Response: Decodable>(
        _ method: String, _ path: String, query: [URLQueryItem], bodyData: Data?,
        timeout: TimeInterval?, as type: Response.Type, failure: String
    ) async throws -> Response {
        var url = baseURL.appendingPathComponent(path)
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = query
            url = components.url ?? url
        }
        var request = authorised(URLRequest(url: url))
        request.httpMethod = method
        // Every route but the drain is a few indexed rows and at most one Drive call. See `standard`.
        request.timeoutInterval = timeout ?? timeouts.standard
        if let bodyData {
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = bodyData
        }

        let (data, status) = try await Self.send(request, using: session)
        // Checked before `throwIfFailure`, which would fold a 409 into `.rejected` and lose the
        // run id the app needs to open the export already going.
        if status == 409 { throw Self.driveConflict(in: data) }
        try Self.throwIfFailure(status: status, data: data)

        do {
            return try CapturePayload.decoder.decode(Response.self, from: data)
        } catch {
            throw APIError.rejected(failure)
        }
    }

    /// A `409`'s `error` code and, for `export_in_progress`, the id of the run already going.
    private static func driveConflict(in data: Data) -> DriveAPIError {
        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let code = (body?["error"] as? String).map { ExportErrorCode(rawValue: $0) ?? .unknownValue }
        return .conflict(code: code ?? .unknownValue, runId: body?["runId"] as? String)
    }
}
