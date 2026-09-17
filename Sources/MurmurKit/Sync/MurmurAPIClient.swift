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
public protocol CaptureSyncing: Sendable {
    func sync(_ payload: CapturePayload) async throws -> SyncOutcome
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

    /// Every capture this device can see, newest first.
    ///
    /// The server does the ordering; this deliberately does not re-sort. Two sources of truth
    /// about ordering eventually disagree, and the one the user sees should be the one the
    /// server paginates by.
    public func listCaptures() async throws -> [CaptureSummary] {
        var request = authorised(URLRequest(url: baseURL.appendingPathComponent("api/captures")))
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
