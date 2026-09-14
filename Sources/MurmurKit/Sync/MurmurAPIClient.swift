import Foundation

public enum APIError: LocalizedError, Equatable, Sendable {
    /// The device key is missing, unknown or revoked.
    case unauthorized
    /// The bootstrap secret was wrong or absent.
    case forbidden
    /// The server understood the request and refused it. Resending unchanged will not help.
    case rejected(String)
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
        case .unauthorized, .forbidden, .rejected: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unauthorized: return "This device is not authorised. Register it again in Settings."
        case .forbidden: return "Registration was refused."
        case .rejected(let detail): return "The server rejected this recording: \(detail)"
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

/// What one pass of the server's note queue accomplished.
///
/// `steps` counts claimed jobs the server actually advanced, `done` those it finished and
/// `failed` those it gave up on. All three zero is **ambiguous**: the queue may be empty, or the
/// server may have lost three claim races in a row and stopped asking. `NoteJobDriver` is what
/// resolves that ambiguity; nothing should read a single zero report as "there is no work left".
public struct JobRunReport: Codable, Equatable, Sendable {
    public let steps: Int
    public let done: Int
    public let failed: Int

    public init(steps: Int, done: Int, failed: Int) {
        self.steps = steps
        self.done = done
        self.failed = failed
    }

    /// True when this pass moved nothing — see the ambiguity described above.
    public var isIdle: Bool { steps == 0 && done == 0 && failed == 0 }
}

/// The seam the sync queue depends on, so the queue's tests need no network at all.
public protocol CaptureSyncing: Sendable {
    func sync(_ payload: CapturePayload) async throws -> SyncOutcome
}

public struct MurmurAPIClient: CaptureSyncing {

    private let baseURL: URL
    private let deviceKey: String
    private let session: URLSession

    public init(baseURL: URL, deviceKey: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.deviceKey = deviceKey
        self.session = session
    }

    public func sync(_ payload: CapturePayload) async throws -> SyncOutcome {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/captures"))
        request.httpMethod = "POST"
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
        let request = authorised(URLRequest(url: baseURL.appendingPathComponent("api/captures")))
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
        let request = authorised(URLRequest(url: baseURL.appendingPathComponent("api/captures/\(id)")))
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
    public func regenerateNotes(captureId: String) async throws {
        var request = authorised(URLRequest(
            url: baseURL.appendingPathComponent("api/captures/\(captureId)/notes")
        ))
        request.httpMethod = "POST"

        let (data, status) = try await Self.send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)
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
        session: URLSession = .shared
    ) async throws -> DeviceRegistration {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/devices"))
        request.httpMethod = "POST"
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
            throw APIError.server(status)
        }
    }
}
