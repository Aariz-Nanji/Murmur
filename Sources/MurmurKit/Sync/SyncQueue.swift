import Foundation

/// One capture waiting to reach the server, plus how badly it has been going.
public struct QueuedCapture: Codable, Equatable, Sendable {
    public var payload: CapturePayload
    public var failureCount: Int
    public var lastAttemptAt: Date?
    /// Set when the item has run out of retries or was refused outright. It stays on disk;
    /// the user can re-drive it from the UI.
    public var isParked: Bool

    /// Where this recording is to be filed once the server has it — **the durable half of
    /// "record into a folder".**
    ///
    /// It is on the queue entry, and not held on the screen that started the recording, because
    /// of where the gap is. The folder is chosen at the moment of the tap; the capture it applies
    /// to does not exist on the server until transcription finishes and this queue drains, which
    /// on a phone in a lecture theatre with no signal can be hours later and several launches
    /// away. A `@State` on the library, an argument passed to `CaptureCoordinator.finish`, or a
    /// `PATCH` fired from the view once sync returns all have the same hole in them: the app dies
    /// in the window and the folder is gone, with the lecture filed nowhere and nothing anywhere
    /// saying where it should have been. Written here it goes to disk with the payload, in the
    /// same atomic write, and survives everything the transcript survives.
    ///
    /// It is `CaptureUpdate.Filing` and not `String?` for the reason that type exists. See it.
    public var filing: CaptureUpdate.Filing

    /// The id the server gave this capture, once the transcript has landed.
    ///
    /// Non-nil means the lecture is safe — it is in the user's library — and only the filing is
    /// still owed. That distinction is what stops a failed `PATCH` from re-uploading a
    /// ninety-minute transcript on every retry just to set a uuid, and it is what tells `drain`
    /// that giving up on this item is not the same thing as giving up on a lecture.
    public var syncedId: String?

    /// Whether the server has this recording. False is the only state "Waiting to upload" is
    /// honestly about.
    public var hasReachedServer: Bool { syncedId != nil }

    public init(
        payload: CapturePayload,
        failureCount: Int = 0,
        lastAttemptAt: Date? = nil,
        isParked: Bool = false,
        filing: CaptureUpdate.Filing = .unchanged,
        syncedId: String? = nil
    ) {
        self.payload = payload
        self.failureCount = failureCount
        self.lastAttemptAt = lastAttemptAt
        self.isParked = isParked
        self.filing = filing
        self.syncedId = syncedId
    }

    // MARK: - Coding

    private enum CodingKeys: String, CodingKey {
        case payload, failureCount, lastAttemptAt, isParked, filing, syncedId
    }

    /// Written by hand for one reason: **the items already on a user's phone do not have these
    /// keys.**
    ///
    /// Synthesised decoding of a non-optional `filing` throws `keyNotFound` on every file written
    /// by a build that predates it, and `pending()` treats an item it cannot decode as an item
    /// that is not there. So the synthesised version does not fail loudly on upgrade — it makes
    /// every unsynced lecture on the phone silently vanish, which is the exact failure the whole
    /// outbox exists to prevent. An absent filing is "no folder was asked for", which is what
    /// every one of those recordings meant.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        payload = try container.decode(CapturePayload.self, forKey: .payload)
        failureCount = try container.decode(Int.self, forKey: .failureCount)
        lastAttemptAt = try container.decodeIfPresent(Date.self, forKey: .lastAttemptAt)
        isParked = try container.decode(Bool.self, forKey: .isParked)
        filing = try container.decodeIfPresent(CaptureUpdate.Filing.self, forKey: .filing) ?? .unchanged
        syncedId = try container.decodeIfPresent(String.self, forKey: .syncedId)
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

    /// The items a screen should show as waiting — the ones the server has never seen.
    ///
    /// Not the same as `pending()` any more, and the difference is one transient state: a capture
    /// whose transcript synced but whose filing has not yet gone through is still in the outbox,
    /// because the queue owes it a `PATCH`. It is also already a row in the library, fetched from
    /// the server. Listing it in both places would show one lecture twice, in two sections, one
    /// of which says it is not on the server.
    ///
    /// `drain()` still reads `pending()`, because it is the thing that owes the work.
    public func unsent() -> [QueuedCapture] {
        pending().filter { !$0.hasReachedServer }
    }

    private func write(_ item: QueuedCapture) throws {
        let data = try CapturePayload.encoder.encode(item)
        // `.atomic` so a crash mid-write cannot leave a half-written lecture that fails to
        // decode on relaunch — which would look exactly like losing it.
        try data.write(to: url(for: item.payload.clientId), options: .atomic)
    }

    /// Put a finished recording in the outbox, with where it is to be filed.
    ///
    /// `filing` defaults to `.unchanged` so every existing call site means what it always meant.
    /// It is a parameter of *this* method rather than something applied later because this is the
    /// write that makes the recording durable, and the folder has to be inside it — a second
    /// write to add the filing afterwards is a second window in which the app can die holding a
    /// lecture that has forgotten where it belongs.
    public func enqueue(
        _ payload: CapturePayload, filing: CaptureUpdate.Filing = .unchanged
    ) async throws {
        try write(QueuedCapture(payload: payload, filing: filing))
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
    ///
    /// An item is two requests when it carries a filing, because the server will not take a
    /// `folderId` on the way in — see `CaptureSyncing`. The two are done here, together, rather
    /// than by whatever screen happened to start the recording, so that "the lecture is on the
    /// server in the right folder" is a single durable piece of work that a relaunch resumes.
    public func drain() async -> DrainReport {
        var report = DrainReport()

        for var item in pending() {
            if item.isParked { continue }
            guard isDue(item) else {
                report.deferred += 1
                continue
            }

            do {
                // Skipped when the transcript is already up there. A filing that failed and is
                // being retried must not resend the payload: that is megabytes of transcript over
                // cellular to set one uuid, and on the server a resend deletes and rewrites the
                // transcript rows, which resets the note job and throws away chunk summaries
                // already paid for.
                if item.syncedId == nil {
                    item.syncedId = try await client.sync(item.payload).id
                }
                if let id = item.syncedId, item.filing != .unchanged {
                    // The filing carried through as the enum, not rebuilt from an id. Going via
                    // `CaptureUpdate.file(into:)` would mean unwrapping to a `String?` and
                    // mapping back, which is the round trip through an optional that turns
                    // "unchanged" into "unfile me".
                    try await client.updateCapture(id: id, CaptureUpdate(title: nil, filing: item.filing))
                }
                remove(item.payload.clientId)
                report.synced += 1
            } catch {
                item.failureCount += 1
                item.lastAttemptAt = now()

                let retryable = (error as? APIError)?.isRetryable ?? true
                if !retryable || !policy.shouldRetry(after: item.failureCount) {
                    // Parking protects a lecture the server has never seen. This one it has: the
                    // transcript landed, the row is in the library, and the only thing that did
                    // not work is the folder. Keeping the entry to preserve that would leave a
                    // recording listed twice — once as a row, once as "waiting to upload" — hold
                    // its audio file on a phone that refuses to record when space runs short, and
                    // offer a retry button for a folder that has most likely been deleted, which
                    // is the usual reason a filing is refused outright. So it goes, and the
                    // recording sits unfiled where the user can file it with the same two taps
                    // they would have used anyway.
                    if item.syncedId != nil {
                        remove(item.payload.clientId)
                        report.synced += 1
                    } else {
                        item.isParked = true
                        report.parked += 1
                        try? write(item)
                    }
                } else {
                    report.deferred += 1
                    try? write(item)
                }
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
