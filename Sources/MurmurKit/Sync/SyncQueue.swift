import Foundation

/// One capture waiting to reach the server, plus how badly it has been going.
public struct QueuedCapture: Codable, Equatable, Sendable {
    public var payload: CapturePayload
    public var failureCount: Int
    public var lastAttemptAt: Date?
    /// Set when the item has run out of retries or was refused outright. It stays on disk;
    /// the user can re-drive it from the UI.
    public var isParked: Bool

    public init(payload: CapturePayload, failureCount: Int = 0, lastAttemptAt: Date? = nil, isParked: Bool = false) {
        self.payload = payload
        self.failureCount = failureCount
        self.lastAttemptAt = lastAttemptAt
        self.isParked = isParked
    }
}

public struct DrainReport: Equatable, Sendable {
    public var synced = 0
    public var deferred = 0
    public var parked = 0

    // Public for the same reason as `SyncOutcome`: a synthesised memberwise initialiser is only
    // internal, and this is returned from a public API.
    public init(synced: Int = 0, deferred: Int = 0, parked: Int = 0) {
        self.synced = synced
        self.deferred = deferred
        self.parked = parked
    }
}

/// A durable outbox for transcripts.
///
/// Every item is a file on disk, written before any network call is attempted. That ordering is
/// the whole design: the app can be killed at any moment — by a crash, by the system reclaiming
/// memory, by the user — and the lecture is still there on relaunch.
///
/// Retrying is safe because sync is idempotent on `clientId`: the server turns a resend into an
/// update. Nothing here ever regenerates that id.
///
/// **The queue is durable, but it is not self-driving.** Nothing in this type schedules anything;
/// `drain()` and `retryParked()` do what they are told, when they are told. Until recently
/// `drain()` had exactly one call site — immediately after a recording was transcribed — and
/// `retryParked()` had none, which meant a lecture recorded in a basement got precisely one
/// attempt and then waited, invisibly, for the user to happen to record another. The fix is in
/// the callers (the library's load path and app foregrounding); what this type adds is a way for
/// them to find out something changed, via `SyncActivity`.
public actor SyncQueue {

    private let directory: URL
    private let client: any CaptureSyncing
    private let policy: BackoffPolicy
    private let now: @Sendable () -> Date
    private let activity: SyncActivity

    public init(
        directory: URL,
        client: any CaptureSyncing,
        policy: BackoffPolicy = .standard,
        now: @escaping @Sendable () -> Date = { Date() },
        activity: SyncActivity = .shared
    ) {
        self.directory = directory
        self.client = client
        self.policy = policy
        self.now = now
        self.activity = activity
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - Reading and writing

    private func url(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString.lowercased()).json")
    }

    /// Sorted by `clientId` so ordering is deterministic across runs and platforms — directory
    /// enumeration order is not.
    public func pending() -> [QueuedCapture] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? CapturePayload.decoder.decode(QueuedCapture.self, from: data)
            }
            .sorted { $0.payload.clientId.uuidString < $1.payload.clientId.uuidString }
    }

    private func write(_ item: QueuedCapture) throws {
        let data = try CapturePayload.encoder.encode(item)
        // `.atomic` so a crash mid-write cannot leave a half-written lecture that fails to
        // decode on relaunch — which would look exactly like losing it.
        try data.write(to: url(for: item.payload.clientId), options: .atomic)
    }

    public func enqueue(_ payload: CapturePayload) async throws {
        try write(QueuedCapture(payload: payload))
        // So the library can show "waiting to upload" the moment a recording is transcribed,
        // rather than only once it reaches the server — which, on a phone with no signal, is
        // never. Published after the write, so a subscriber that reacts by reading `pending()`
        // sees the item it is being told about.
        await activity.publish(.capturesChanged)
    }

    public func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(for: id))
    }

    /// Un-park everything, for a "try again" button.
    ///
    /// Returns how many items it un-parked, so a caller can skip a pointless drain and so a
    /// button can say whether it did anything.
    @discardableResult
    public func retryParked() async -> Int {
        var revived = 0
        for var item in pending() where item.isParked {
            item.isParked = false
            item.failureCount = 0
            item.lastAttemptAt = nil
            try? write(item)
            revived += 1
        }
        if revived > 0 { await activity.publish(.capturesChanged) }
        return revived
    }

    // MARK: - Draining

    /// Attempt every item that is due. Never throws: a queue that gives up on the first failure
    /// is not a queue.
    public func drain() async -> DrainReport {
        var report = DrainReport()

        for var item in pending() {
            if item.isParked { continue }
            guard isDue(item) else {
                report.deferred += 1
                continue
            }

            do {
                _ = try await client.sync(item.payload)
                remove(item.payload.clientId)
                report.synced += 1
            } catch {
                item.failureCount += 1
                item.lastAttemptAt = now()

                let retryable = (error as? APIError)?.isRetryable ?? true
                if !retryable || !policy.shouldRetry(after: item.failureCount) {
                    item.isParked = true
                    report.parked += 1
                } else {
                    report.deferred += 1
                }
                try? write(item)
            }
        }

        // Only when the library would actually look different. A `deferred` item is one that is
        // still waiting exactly as it was waiting before, so republishing on every drain would
        // have a phone with no signal reload the library on a timer for nothing.
        if report.synced > 0 || report.parked > 0 {
            await activity.publish(.capturesChanged)
        }

        return report
    }

    private func isDue(_ item: QueuedCapture) -> Bool {
        guard let last = item.lastAttemptAt else { return true }
        return now().timeIntervalSince(last) >= policy.delay(forAttempt: item.failureCount)
    }
}
