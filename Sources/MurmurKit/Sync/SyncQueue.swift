import Foundation

/// Why transcribing a recording on this phone did not work.
///
/// **Four cases rather than a message string, because the user can act on three of them and the
/// action is different each time.** "Couldn't transcribe" is a sentence nobody can do anything
/// with; "the speech model has not downloaded" sends them to the one screen that fixes it. The
/// distinction is not guessed from an error's text — which would be string-matching against
/// FluidAudio's and WhisperKit's wording, and would rot the first time either changed it — but
/// taken from **which step threw**, which `CaptureFinisher` knows for certain because it is the
/// thing calling them in order.
public enum TranscriptionFailureReason: String, Codable, Equatable, Sendable {

    /// `prepare()` threw: the model is not on this phone and could not be fetched. This is what
    /// actually happened — five lectures on one phone, `Application Support` missing entirely,
    /// no compiled model anywhere, and a WhisperKit download that stopped after two JSON files.
    case speechModelUnavailable

    /// `decode()` threw: the audio is there and cannot be read.
    case audioUnreadable

    /// The transcription pass itself threw, or was cancelled.
    case transcriptionFailed

    /// There is an entry and the audio it names is gone. Nothing can recover this one; the entry
    /// stays anyway, because it is the last record that the lecture happened.
    case audioMissing

    /// The pass was stopped by something other than the user or the engine: iOS took the
    /// background time back, or a new recording started and transcription gave way to it.
    ///
    /// **Not a failure, and the difference is what happens next.** Every other reason waits for a
    /// person to tap something; this one is picked up again on its own — at the next foreground,
    /// the next background processing window, or the next Stop — from its chunk checkpoint, so
    /// nothing already transcribed is done twice. An older build that does not know this value
    /// reads it as nil ("Not transcribed yet"), which is also true.
    case interrupted
}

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

    /// This entry exists but its `payload.transcript` is a placeholder — the audio on this phone
    /// has not been turned into text yet.
    ///
    /// **This flag is what makes the outbox writable at Stop rather than at the end of
    /// transcription, and that reordering is the whole point of it.** Everything between Stop and
    /// the transcript can fail — the model download (a connection timeout lost a real user a real
    /// lecture), the decode, a chunk pass, a cancellation, the app being killed outright — and
    /// before this flag existed the first durable record of a recording was written *after* all of
    /// it. A failure anywhere in there left an audio file on disk with no queue entry, which is a
    /// lecture no screen in the app could see, retry, or offer back.
    ///
    /// It is a flag on the entry rather than an optional `transcript` on `CapturePayload`, and the
    /// difference is what it costs to be wrong. `CapturePayload` is the body of
    /// `POST /api/captures`; making its transcript optional would make "a capture with no
    /// transcript" expressible all the way to the wire, in a type shared with the server contract,
    /// where the compiler would stop reminding anyone about it. Here it is local to the outbox,
    /// where exactly one thing reads it — `drain()`, which refuses to send such an entry — and the
    /// server's contract is untouched.
    ///
    /// **The flag is the sole authority, never the transcript's contents.** A genuinely silent
    /// recording transcribes to an empty string, so "is `fullText` empty?" would be a second,
    /// wrong answer to this question that happened to agree most of the time.
    public var needsTranscription: Bool

    /// Why the last attempt at transcribing this recording failed, or nil if it has not been
    /// tried yet. Only ever set while `needsTranscription` is true.
    public var transcriptionFailure: TranscriptionFailureReason?

    /// Whether the server has this recording. False is the only state "Waiting to upload" is
    /// honestly about.
    public var hasReachedServer: Bool { syncedId != nil }

    public init(
        payload: CapturePayload,
        failureCount: Int = 0,
        lastAttemptAt: Date? = nil,
        isParked: Bool = false,
        filing: CaptureUpdate.Filing = .unchanged,
        syncedId: String? = nil,
        needsTranscription: Bool = false,
        transcriptionFailure: TranscriptionFailureReason? = nil
    ) {
        self.payload = payload
        self.failureCount = failureCount
        self.lastAttemptAt = lastAttemptAt
        self.isParked = isParked
        self.filing = filing
        self.syncedId = syncedId
        self.needsTranscription = needsTranscription
        self.transcriptionFailure = transcriptionFailure
    }

    // MARK: - Coding

    private enum CodingKeys: String, CodingKey {
        case payload, failureCount, lastAttemptAt, isParked, filing, syncedId
        case needsTranscription, transcriptionFailure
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
        // Absent means false, and that is the only safe default in this direction: every entry
        // written by a build that predates the key was written *after* transcription succeeded,
        // so it holds a real transcript and is ready to send. Defaulting the other way would take
        // every unsent lecture already on a user's phone and refuse to upload it.
        needsTranscription = try container.decodeIfPresent(Bool.self, forKey: .needsTranscription) ?? false
        // `decodeIfPresent` on the *reason* as well, and additionally tolerant of a value this
        // build does not know: a reason written by a newer build must not make an older one treat
        // the whole entry as undecodable, which `pending()` renders as the lecture not existing.
        transcriptionFailure = try? container.decodeIfPresent(
            TranscriptionFailureReason.self, forKey: .transcriptionFailure
        )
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
    private let isAuthorised: @Sendable () -> Bool
    private let protector: any FileProtecting
    /// Recordings the student discarded. Asked inside this actor wherever an entry is written or
    /// sent, and cleared only here. Nil on the Mac, which has no discard markers.
    private let discards: DiscardedRecordings?

    /// - Parameter isAuthorised: whether this device may talk to the server **right now** —
    ///   whether it is still signed in.
    ///
    ///   **A closure, read afresh on every item, not a value captured at construction.** That is
    ///   the whole of how signing out takes effect on work already in flight: `finish()` holds a
    ///   queue across minutes of transcription, and its drain at the end asks again rather than
    ///   using what was true when the recording stopped. A stored `Bool` would be a snapshot of
    ///   the truth at the moment the queue was built, which for a queue held that long is exactly
    ///   the wrong moment.
    ///
    ///   Deliberately a question about *permission*, not about *identity*. An earlier version of
    ///   this asked "which account is signed in?" and stamped the answer onto every entry so a
    ///   mismatch could be refused. That is documented where it was removed — `MeetingSync` — and
    ///   the short version is that it strands lectures for ever on this backend and guards nothing
    ///   it claimed to. Refusing while signed *out* has no such failure mode: signing back in, by
    ///   any means, lifts it.
    ///
    ///   Defaults to always-authorised, which is what the iPhone passes: it has one key and drops
    ///   the whole queue when that key goes.
    public init(
        directory: URL,
        client: any CaptureSyncing,
        policy: BackoffPolicy = .standard,
        now: @escaping @Sendable () -> Date = { Date() },
        activity: SyncActivity = .shared,
        isAuthorised: @escaping @Sendable () -> Bool = { true },
        protector: any FileProtecting = PlatformFileProtection(),
        discards: DiscardedRecordings? = nil
    ) {
        self.discards = discards
        self.directory = directory
        self.client = client
        self.policy = policy
        self.now = now
        self.activity = activity
        self.isAuthorised = isAuthorised
        self.protector = protector
        let checkpoints = directory.appendingPathComponent(Self.checkpointsFolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: checkpoints, withIntermediateDirectories: true)
        // The directories as well as the files: a new file inherits its directory's class on iOS.
        // See `MurmurFileKind` for why this is stated rather than left to the default.
        protector.protect(directory, as: MurmurFileKind.outboxEntry.requiredProtection)
        protector.protect(checkpoints, as: MurmurFileKind.checkpoint.requiredProtection)
    }

    /// A subdirectory, not a sibling `.json`: `pending()` lists this directory's `.json` files and
    /// would otherwise try to decode every checkpoint as an outbox entry.
    static let checkpointsFolder = "Checkpoints"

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

    /// The entries that still owe a transcript — what a resume has to work through.
    ///
    /// Includes parked ones deliberately. Parking an untranscribed entry is how a failed
    /// transcription is recorded, so a resume that skipped parked items would skip precisely the
    /// lectures it exists to rescue.
    public func awaitingTranscription() -> [QueuedCapture] {
        pending().filter(\.needsTranscription)
    }

    /// One entry, by id. Read fresh from disk rather than from a `pending()` snapshot, because
    /// transcription takes minutes and the entry can have been discarded by the user in between.
    private func item(for id: UUID) -> QueuedCapture? {
        guard let data = try? Data(contentsOf: url(for: id)) else { return nil }
        return try? CapturePayload.decoder.decode(QueuedCapture.self, from: data)
    }

    private func write(_ item: QueuedCapture) throws {
        let data = try CapturePayload.encoder.encode(item)
        // Temp file, fsync, rename — so a crash mid-write cannot leave a half-written lecture that
        // fails to decode on relaunch, which would look exactly like losing it. And in a class
        // readable with the phone locked, because a pass running in a pocket rewrites this entry
        // when its transcript lands.
        try DurableFile.write(
            data, to: url(for: item.payload.clientId),
            protection: MurmurFileKind.outboxEntry.requiredProtection, protector: protector
        )
    }

    // MARK: - Checkpoints

    private func checkpointURL(for id: UUID) -> URL {
        directory
            .appendingPathComponent(Self.checkpointsFolder, isDirectory: true)
            .appendingPathComponent("\(id.uuidString.lowercased()).json")
    }

    /// How far a previous pass over this recording got, if one was interrupted.
    public func checkpoint(for id: UUID) -> TranscriptCheckpoint? {
        guard let data = try? Data(contentsOf: checkpointURL(for: id)) else { return nil }
        return try? JSONDecoder().decode(TranscriptCheckpoint.self, from: data)
    }

    /// Save a pass's progress. Crash-safe: a kill mid-write leaves the previous checkpoint.
    ///
    /// Returns false, and writes nothing, when the entry is gone or no longer owes a transcript.
    /// That is the discard guarantee held from this side: a pass that finishes a chunk a moment
    /// after the user discarded the recording must not leave its text behind on disk.
    @discardableResult
    public func saveCheckpoint(_ checkpoint: TranscriptCheckpoint) -> Bool {
        guard let entry = item(for: checkpoint.clientId), entry.needsTranscription else {
            return false
        }
        do {
            let data = try JSONEncoder().encode(checkpoint)
            try DurableFile.write(
                data, to: checkpointURL(for: checkpoint.clientId),
                protection: MurmurFileKind.checkpoint.requiredProtection, protector: protector
            )
            return true
        } catch {
            // Losing a checkpoint costs re-transcribing some chunks on a resume, never a lecture,
            // so this is logged and the pass carries on.
            murmurLog(.error, Log.app, "sync", "checkpoint not saved: \(error.localizedDescription)")
            return false
        }
    }

    public func removeCheckpoint(_ id: UUID) {
        try? FileManager.default.removeItem(at: checkpointURL(for: id))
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
        try refuseIfDiscarded(payload.clientId)
        try write(QueuedCapture(payload: payload, filing: filing))
        // So the library can show "waiting to upload" the moment a recording is transcribed,
        // rather than only once it reaches the server — which, on a phone with no signal, is
        // never. Published after the write, so a subscriber that reacts by reading `pending()`
        // sees the item it is being told about.
        await activity.publish(.capturesChanged)
    }

    /// Record that a recording exists, **before** anything has been done with its audio.
    ///
    /// The first durable trace of a lecture, written the moment Stop is pressed. Its payload
    /// carries `TranscriptPayload.notYetTranscribed` — a placeholder the `needsTranscription`
    /// flag makes safe, because `drain()` will not send an entry carrying it.
    ///
    /// A separate method rather than a `needingTranscription:` parameter on `enqueue`, because a
    /// defaulted parameter is the kind of thing a call site picks up by accident: there are
    /// exactly two ways into this outbox and they mean opposite things ("this is finished and
    /// owes the server an upload" against "this is not finished and owes this phone a
    /// transcript"), so they are two names.
    public func enqueueAwaitingTranscription(
        _ payload: CapturePayload, filing: CaptureUpdate.Filing = .unchanged
    ) async throws {
        try refuseIfDiscarded(payload.clientId)
        try write(QueuedCapture(payload: payload, filing: filing, needsTranscription: true))
        // Published for the same reason `enqueue` publishes, and it matters more here: this is the
        // event that puts the recording on screen at Stop rather than minutes later, which is what
        // makes a failure in between visible instead of silent.
        await activity.publish(.capturesChanged)
    }

    /// Fill in the transcript a resumed or just-finished pass produced.
    ///
    /// Returns false when there is no entry to fill in, and that answer is load-bearing: the user
    /// can discard a waiting recording while it is being transcribed, and re-creating the entry
    /// here would resurrect a lecture they deleted. Never writes in that case.
    ///
    /// Clears the failure state as well as the flag. An entry that has just been transcribed is
    /// not a failed upload waiting out a backoff; it has never been uploaded at all, and leaving a
    /// `lastAttemptAt` from a failed *transcription* on it would have `isDue` hold the first
    /// upload back for no reason.
    ///
    /// `durationSecondsIfUnknown` exists for adopted orphans, which have no session to ask. It is
    /// applied only when the stored duration is zero, so a real recording's duration — measured by
    /// `RecordingSession`, which excludes paused and interrupted time — always wins over a count
    /// of samples, which cannot know about a gap.
    @discardableResult
    public func attachTranscript(
        _ transcript: TranscriptPayload, to clientId: UUID, durationSecondsIfUnknown: Int? = nil
    ) async throws -> Bool {
        guard var found = item(for: clientId) else { return false }
        found.payload.transcript = transcript
        if found.payload.durationSeconds <= 0, let durationSecondsIfUnknown {
            found.payload.durationSeconds = durationSecondsIfUnknown
        }
        found.needsTranscription = false
        found.transcriptionFailure = nil
        found.isParked = false
        found.failureCount = 0
        found.lastAttemptAt = nil
        try write(found)
        // After the write, not before: if the app dies between the two, the stale checkpoint is
        // ignored (the entry no longer needs transcribing) rather than the transcript being lost.
        removeCheckpoint(clientId)
        await activity.publish(.capturesChanged)
        return true
    }

    /// Record that transcribing this recording did not work.
    ///
    /// Parks it, which here means "this will not move again until a person asks", and that is the
    /// honest state: unlike a failed upload there is no backoff worth waiting out — the model
    /// download that timed out will time out again in thirty seconds, and re-running a
    /// ninety-minute transcription on a timer would flatten the battery of a phone whose owner is
    /// still in the lecture theatre. The library shows it with a button.
    ///
    /// Returns false for an entry that is not awaiting transcription, so a stray call cannot park
    /// a lecture that is merely waiting to upload.
    @discardableResult
    public func markTranscriptionFailed(
        _ clientId: UUID, reason: TranscriptionFailureReason
    ) async -> Bool {
        guard var found = item(for: clientId), found.needsTranscription else { return false }
        found.failureCount += 1
        found.lastAttemptAt = now()
        found.isParked = true
        found.transcriptionFailure = reason
        try? write(found)
        await activity.publish(.capturesChanged)
        return true
    }

    /// Delete the entry **and its checkpoint**. The checkpoint holds text from the recording, so
    /// leaving it would keep part of a transcript of a lecture the user discarded.
    public func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(for: id))
        removeCheckpoint(id)
    }

    // MARK: - Discards

    /// Thrown by the two enqueues for a recording the student discarded.
    public struct DiscardedRecordingError: Error {}

    /// Only a marker that is confirmed present refuses the write. An enqueue is what makes a
    /// recording durable at Stop, so when the marker cannot be looked at the recording is kept:
    /// never losing one wins.
    private func refuseIfDiscarded(_ id: UUID) throws {
        if discards?.state(of: id) == .marked { throw DiscardedRecordingError() }
    }

    /// Give an orphaned recording its entry, if it is still an orphan **now**.
    ///
    /// Every condition is checked here, synchronously, in the same actor turn as the write, so
    /// nothing the adopter saw earlier is trusted across a suspension:
    ///
    /// - it is confirmed not discarded (a marker that cannot be looked at defers the adoption to
    ///   the next pass; the audio is untouched, so nothing is lost by waiting);
    /// - its audio is there;
    /// - it has no entry file at all. An entry that exists but cannot be read is still an entry:
    ///   overwriting it would replace a lecture's name, folder and transcript with a guess.
    ///
    /// False, and nothing written, when any of those fails.
    public func adopt(
        _ payload: CapturePayload,
        filing: CaptureUpdate.Filing,
        audio: URL
    ) async throws -> Bool {
        let id = payload.clientId
        if let discards, discards.state(of: id) != .unmarked { return false }
        guard ConfirmedAbsence.isPresent(audio),
              ConfirmedAbsence.isConfirmed(of: url(for: id))
        else { return false }
        try write(QueuedCapture(payload: payload, filing: filing, needsTranscription: true))
        await activity.publish(.capturesChanged)
        return true
    }

    /// Discard a recording that is in the outbox: marker, entry, audio, marker removed.
    ///
    /// One synchronous turn of this actor, so no enqueue, adoption or drain step can run between
    /// the marker and the removal. Throws when the marker cannot be written, and then nothing has
    /// been removed. Nil when this queue keeps no markers (the Mac): the entry is removed as it
    /// always was and the audio is the caller's to delete.
    @discardableResult
    public func discard(_ id: UUID) throws -> DiscardedRecordings.Completion? {
        guard let discards else {
            remove(id)
            return nil
        }
        try discards.mark(id)
        return complete(id, with: discards)
    }

    /// Finish one committed discard. Nil when this queue keeps no markers.
    @discardableResult
    public func completeDiscard(_ id: UUID) -> DiscardedRecordings.Completion? {
        discards.map { complete(id, with: $0) }
    }

    /// Finish every committed discard that was interrupted. Answers the recordings it found
    /// marked; empty when there are none or the recordings directory cannot be listed.
    @discardableResult
    public func completeDiscards() -> Set<UUID> {
        guard let discards, let marked = discards.markedNow() else { return [] }
        for id in marked { complete(id, with: discards) }
        return marked
    }

    /// The order that keeps the marker until nothing is left to come back: entry and checkpoint
    /// first, each confirmed gone by its own `unlink` (an entry that cannot be read or removed is
    /// not gone), then the audio, then the marker.
    @discardableResult
    private func complete(_ id: UUID, with discards: DiscardedRecordings) -> DiscardedRecordings.Completion {
        let entryGone = ConfirmedAbsence.unlink(url(for: id))
        let checkpointGone = ConfirmedAbsence.unlink(checkpointURL(for: id))
        guard entryGone, checkpointGone else { return .entryRemains }
        return discards.finish(id)
    }

    /// Whether a drain may send this item now: its entry is still there and it is confirmed not
    /// discarded. Asked before each request, because the one before it suspended.
    private func mayStillSend(_ id: UUID) -> Bool {
        guard ConfirmedAbsence.isPresent(url(for: id)) else { return false }
        return discards.map { $0.state(of: id) == .unmarked } ?? true
    }

    /// Record a failed attempt on an entry that is still there. **Never creates one**: the request
    /// suspended, and a recording discarded meanwhile has no entry to update. Writing it back
    /// would bring a discarded recording back into the outbox.
    private func rewrite(_ item: QueuedCapture) {
        guard ConfirmedAbsence.isPresent(url(for: item.payload.clientId)) else { return }
        try? write(item)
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
            // **First, before the park check, and that order is deliberate.** This is the guard
            // that stops a placeholder transcript reaching the server, so it must hold for every
            // entry awaiting one — parked or not, due or not — rather than being reachable only
            // through whichever branch happens to be taken. Uploading an empty transcript would
            // create the capture with nothing in it, and since sync is idempotent on `clientId`
            // the real transcript arriving later would be an *update* to a row the user has
            // already seen fail to generate notes.
            //
            // Counted as deferred, because that is exactly what it is: still waiting, unchanged,
            // and not something the drain can act on. `deferred` publishes nothing, so a phone
            // holding an untranscribed lecture does not reload the library on every drain.
            if item.needsTranscription {
                report.deferred += 1
                continue
            }
            // **Second, and before anything that can send.** The user may have disconnected this
            // device since this drain began — `finish()` holds a queue across minutes of
            // transcription, and Disconnect is one click during that. Uploading afterwards would
            // use a credential the user has just revoked their consent to.
            //
            // Read here, per item, rather than held from construction, so a disconnect part-way
            // through a pass is seen by the very next one.
            //
            // Deferred rather than parked: nothing has failed and nothing needs fixing. The entry
            // is waiting for this device to be connected again, and it goes the moment it is —
            // **with whatever key that reconnection produces**, which is what keeps a recording
            // from ever becoming permanently unsendable.
            guard isAuthorised() else {
                report.deferred += 1
                continue
            }
            if item.isParked { continue }
            guard isDue(item) else {
                report.deferred += 1
                continue
            }

            // **And last before sending:** a recording the student discarded is not sent, whether
            // or not its entry could be removed yet. Nor is one whose entry has gone since this
            // drain read the outbox.
            guard mayStillSend(item.payload.clientId) else {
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
                // Discarded while the upload was in flight: stop here, and write nothing back.
                guard mayStillSend(item.payload.clientId) else { continue }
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
                        rewrite(item)
                    }
                } else {
                    report.deferred += 1
                    rewrite(item)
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
