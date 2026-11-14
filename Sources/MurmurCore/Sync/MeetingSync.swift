import Foundation
import MurmurKit

/// Everything that happens to a recorded class after Stop, on the Mac, in an order that cannot
/// lose one.
///
/// ### Why this type is so thin
///
/// It is thin on purpose. The ordering it is built around — **write the outbox entry first, then
/// transcribe, then attach the transcript** — is the fix for a bug that cost a real user four real
/// lectures (18, 92, 45 and 26 minutes, on 2026-09-22). The phone used to run model preparation,
/// the decode and the whole transcription pass *before* the first durable write, so every failure
/// in between left audio in a folder no screen read: not in the library, which lists what the
/// server has, and not in the outbox, which is what "waiting" means. The recording was invisible
/// rather than deleted, which is worse, because nobody goes looking until the lecture is wanted.
///
/// That ordering now lives in `CaptureFinisher`, and this type **does not restate it** — it holds
/// one and calls it. A second implementation of the same ordering would be a second place for the
/// bug to come back, in the target where it would be least visible. What is genuinely new here is
/// the Mac's half: what a meeting's payload says (`type: .meeting`, `source: .macos`), where its
/// audio lives, and the drain that follows.
///
/// ### An actor
///
/// Because `CaptureFinisher` is one, `SyncQueue` is one, and `AppState` — the only caller — is on
/// the main actor and must not wait on a ninety-minute transcription there.
///
/// ### Why entries are not stamped with the account that recorded them
///
/// Written down because it was tried, shipped for two commits, and removed — and because the
/// reasoning depends on facts about the backend that are not visible from here.
///
/// The worry was real: the outbox on disk outlives any one enrolment, so a Mac that disconnects
/// and reconnects finds the previous session's classes still in it. Stamping each entry with a
/// fingerprint of the device key and refusing anything that did not match looked like the careful
/// answer. It is not, for two reasons that only show up in `backend/`.
///
/// **There is nothing stable to stamp.** `POST /api/devices` mints a brand-new key on every
/// enrolment and stores only its hash, so the old key is unrecoverable by anyone, including its
/// owner. Reconnecting *the same Mac to the same account* therefore produces a different
/// fingerprint every time. The stamp does not distinguish "somebody else" from "you, yesterday" —
/// it cannot, because the backend has no account identity to ask for: `schema.ts` says in as many
/// words that a device row *is* the identity and there is no users table. So the ordinary path —
/// Disconnect, Connect again — refused the user's own lectures, for ever, with a note telling them
/// to sign in to an account that no longer has a name. **That is this sub-project's founding
/// failure wearing a different costume: a lecture on disk that no action can send.**
///
/// **And it was guarding a door with no room behind it.** The base URL is a compile-time constant,
/// so every device talks to the same deployment; `listCaptures` filters on type and folder and
/// *not* on `deviceId`, so every enrolled device already reads every capture there. Two keys on
/// this backend are two devices of one person, by that schema's own design. The cross-account
/// leak the stamp existed to prevent cannot occur until the server grows real accounts.
///
/// What survives is the half that needed no identity: `SyncQueue` asks, per item, whether this Mac
/// is connected **at all**, so disconnecting stops an upload that was about to happen. Being
/// refused for that reason is lifted by reconnecting, by any means, with any key — which is what
/// makes a permanently unsendable recording unrepresentable rather than merely unlikely.
///
/// **If the server ever filters reads by device or grows a users table, this has to come back** —
/// and it will then need an account id that survives re-enrolment, which is exactly what does not
/// exist today.
public actor MeetingSync {

    private let queue: SyncQueue
    private let finisher: CaptureFinisher
    private let recordingsDirectory: URL

    /// - Parameters:
    ///   - queue: the outbox. Shared, not owned: one process, one outbox.
    ///   - pipeline: the three fallible steps. Injected so a test can make a model download fail
    ///     on demand, which is the only way to assert on the bug above.
    ///   - recordingsDirectory: where meeting audio is written — `MeetingAudioFile.directory()`
    ///     in the app, a temporary directory in a test.
    public init(
        queue: SyncQueue,
        pipeline: any TranscriptionPipeline,
        recordingsDirectory: URL
    ) {
        self.queue = queue
        self.recordingsDirectory = recordingsDirectory
        self.finisher = CaptureFinisher(
            queue: queue,
            pipeline: pipeline,
            recordingsDirectory: recordingsDirectory,
            // A meeting from this Mac, and both halves matter on the server: `type` picks which of
            // the six note shapes the class is written up in, and `source` is how the phone's
            // library says where a recording came from.
            adopting: CaptureFinisher.Adoption(type: .meeting, source: .macos) { startedAt in
                CaptureNaming.titled(MeetingSync.defaultKind, at: startedAt)
            }
        )
    }

    /// What a meeting is called when nothing knew which app it was in — an adopted orphan, or a
    /// recording of an app not in `MeetingPromptText.knownNames`.
    public static let defaultKind = "Meeting"

    /// The name for a class recorded from a known app: "Zoom meeting — 24 Sep 2026 at 14:00".
    ///
    /// The app is worth naming because it is the one thing about a meeting recording the user did
    /// not type and would recognise. Falls back to the plain form rather than to "Lecture", which
    /// is what the phone calls something recorded with its own microphone.
    public static func title(appNamed appName: String?, at date: Date) -> String {
        guard let appName, !appName.trimmingCharacters(in: .whitespaces).isEmpty else {
            return CaptureNaming.titled(defaultKind, at: date)
        }
        return CaptureNaming.titled("\(appName) meeting", at: date)
    }

    // MARK: - Stop

    /// Record that the class exists, transcribe it, then send it.
    ///
    /// The first of those three is a single atomic write to local storage and cannot reach the
    /// network; the second is a 600 MB model download, a file read and minutes of inference, any
    /// of which can fail; the third needs a server. They are in that order, and `CaptureFinisher`
    /// is what holds them in it. A throw from here always leaves a visible, named, retryable
    /// entry behind — see `WaitingSectionText.status(for:)` for what the user is told.
    ///
    /// - Parameters:
    ///   - recording: the CAF `MeetingRecorder` just closed. **Its file name is the capture's
    ///     identity** — see the `clientId` below.
    ///   - duration: seconds that actually reached the file, not wall clock. `MeetingRecorder`
    ///     measures it that way so a capture that died mid-lecture reports what it really has.
    ///   - appName: the app the call was in, if it was recognised.
    public func finish(
        recording: URL,
        startedAt: Date,
        duration: TimeInterval,
        appName: String? = nil,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        // Taken from the file rather than generated, and that is what makes a retry idempotent:
        // the server keys a capture on `clientId`, so the id has to be the same on every attempt,
        // including an attempt made by a later launch that has only the file to go on. A file this
        // app did not name has no id to recover, so it gets a fresh one — the transcript still
        // attaches, because `finish` is handed the audio URL directly.
        let clientId = RecordingFile.clientId(forFileName: recording.lastPathComponent) ?? UUID()

        let payload = CapturePayload(
            clientId: clientId,
            type: .meeting,
            title: Self.title(appNamed: appName, at: startedAt),
            startedAt: startedAt,
            durationSeconds: Int(duration.rounded()),
            source: .macos,
            // There is no transcript at this instant, and not waiting for one is the entire point.
            // `needsTranscription` on the queue entry is what stops this placeholder being sent;
            // see `QueuedCapture.needsTranscription`.
            transcript: .notYetTranscribed
        )

        do {
            try await finisher.finish(payload, filing: .unchanged, audio: recording, progress: progress)
        } catch {
            // Drained anyway, because the outbox can be holding *other* classes that are ready to
            // go and this one failing says nothing about them. An entry that still owes a
            // transcript is skipped by `drain()` itself, so this cannot send a placeholder.
            await drain()
            throw error
        }
        await drain()
    }

    // MARK: - Picking up what was left

    /// Transcribe and send everything in the outbox that still owes a transcript.
    ///
    /// Deliberately not run at launch. The failure this whole task is about was a *missing model*,
    /// and an automatic resume would answer it with minutes of failing inference on every launch
    /// for ever. This is what a button calls once the user has the model.
    public func resumeUnfinished(
        progress: @escaping @Sendable (UUID, Double) -> Void = { _, _ in }
    ) async throws {
        do {
            try await finisher.resumeUnfinished(progress: progress)
        } catch {
            await drain()
            throw error
        }
        await drain()
    }

    /// Give a queue entry to meeting audio that has none.
    ///
    /// **This is what makes the durability claim true on the Mac rather than merely intended.**
    /// `applicationWillTerminate` cannot stop the recorder — it is synchronous and `stop()` is
    /// not — and `kill -9` does not call it at all, so a quit or a crash mid-lecture leaves a CAF
    /// on disk that nothing references. CAF is readable in that state by design (see
    /// `MeetingAudioFile`), so the audio is fine; what was missing was anything that looks for it.
    ///
    /// `live` is the meeting being recorded **right now**, and passing it is not politeness. The
    /// mixer writes continuously, so a class in progress is on disk from its first second and has
    /// no outbox entry until Stop: by the file alone it is indistinguishable from an orphan.
    /// Adopting it would enqueue a recording the writer still has open. `CaptureFinisher.adoptOrphans`
    /// states the full rule and holds the other two exclusions.
    @discardableResult
    public func adoptOrphans(excluding live: Set<UUID> = []) async -> [UUID] {
        await finisher.adoptOrphans(excluding: live)
    }

    // MARK: - The outbox

    /// Send whatever is ready, and throw away the audio of whatever got there.
    ///
    /// Safe to call as often as a screen likes: items inside their backoff are skipped, parked
    /// ones are skipped, and sync is idempotent on `clientId`.
    ///
    /// ### Why the deletion is here, and why it is a diff rather than a sweep
    ///
    /// **Without it the Mac re-records history for ever.** `drain` removes an entry the instant
    /// the server has it, and until now nothing removed the CAF beside it — so a class that
    /// uploaded perfectly became, on the next launch, a file with no queue entry, which is
    /// precisely `OrphanedRecordings.identify`'s definition of an orphan. Adoption would enqueue
    /// it again with `durationSeconds: 0` and a title made from the file's creation date, and
    /// "Finish transcribing" would re-run ninety minutes of inference and re-`sync` on the same
    /// `clientId` — which on the server deletes and rewrites the transcript rows, resets the note
    /// job, discards chunk summaries already paid for, and overwrites the title the user gave it.
    /// Every launch, for every class ever recorded, while 346 MB per lecture accumulated until
    /// `DiskSpaceGuard` refused to record anything at all.
    ///
    /// `CaptureFinisher.adoptOrphans` calls this case "close to unheard of — a failed `unlink`".
    /// That is true on the iPhone, where `CaptureCoordinator` deletes the audio. On the Mac it was
    /// the default path, because no one owned the end of the file's life: one task wrote the file,
    /// another sent it.
    ///
    /// **The set is the difference across this drain, never a listing of the directory**, and that
    /// distinction is load-bearing in the same way it is on the iPhone. A file with no queue entry
    /// is also what a class being recorded right now looks like, and what a class killed
    /// mid-transcription looks like. A sweep would delete both. A diff can only ever name entries
    /// that were in the outbox a moment ago and are not now, and the only way out of the outbox is
    /// `remove()` on a successful sync — including the one branch that gives up on a *filing*,
    /// which keeps the entry only when `syncedId == nil`. So every id in this set names a capture
    /// the server has acknowledged.
    ///
    /// Considered and rejected: marking the file "sent" — renaming it, or writing a sidecar — and
    /// teaching adoption to skip marked files. It keeps the audio, which sounds safer, but it puts
    /// a second record of "has this reached the server?" on disk beside the outbox, free to
    /// disagree with it, and it never frees a byte. The audio has no reader left once the
    /// transcript is up: there is no player on the Mac, and re-transcribing produces something the
    /// server already has.
    @discardableResult
    public func drain() async -> DrainReport {
        let before = Set(await queue.pending().map(\.payload.clientId))
        let report = await queue.drain()
        let after = Set(await queue.pending().map(\.payload.clientId))

        for id in before.subtracting(after) {
            // Every extension this app has ever written, not just the current one, for the reason
            // `RecordingFile.removeAll` exists: rebuilding one path walks past a file written by
            // an older build and leaves it for the life of the install.
            let removed = RecordingFile.removeAll(for: id, in: recordingsDirectory)
            if !removed.isEmpty {
                murmurLog(.info, Log.audio, "audio",
                          "\(id) reached the server; its audio is no longer needed here")
            }
        }
        return report
    }

    /// What this Mac is still holding, for the menu bar to say so.
    public func waiting() async -> [QueuedCapture] {
        await queue.unsent()
    }

    /// Un-park everything and try again — the action behind "Try uploading again".
    @discardableResult
    public func retryParked() async -> DrainReport {
        await queue.retryParked()
        return await drain()
    }

    // MARK: - What to say when it did not work

    /// What to tell the user about a transcription that did not finish.
    ///
    /// Here rather than on `AppState` — where it was first written, with a comment claiming it was
    /// `static` "so the wording can be checked without an app" — because that claim was false:
    /// `AppState` imports AppKit and is in neither test runner, so nothing could check it. This
    /// file is in both.
    ///
    /// Anything that is not a `TranscriptionAttemptFailure` falls through to its own description:
    /// that is a failure from outside the three steps, and inventing a reassuring sentence for it
    /// would be a guess.
    public static func failureMessage(_ error: any Error) -> String {
        guard let attempt = error as? TranscriptionAttemptFailure else {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        return WaitingSectionText.explanation(for: attempt.reason, on: .mac)
    }
}

/// The process's one `MeetingSync`, and **the device key it was built for**.
///
/// ### Why the key is part of the cache and not just a `nil` check
///
/// A `MeetingSync` holds a `MurmurAPIClient` holding a device key, and that key is a bearer
/// credential for one account. Memoising the sync on "have we built one yet?" alone — which is
/// what this replaced — meant the object outlived the key it was built from: after "Disconnect
/// this Mac" deleted the Keychain item, the cached sync was still there, still non-nil, still
/// pointed at the account the user had just left. Every class recorded afterwards would have been
/// enqueued and uploaded to it, and the menu bar would have gone on listing them, until the app
/// happened to be relaunched. Connecting to a *different* account was worse: the stale client won.
///
/// Keying the cache on the credential makes that unrepresentable rather than merely remembered. A
/// changed key builds a new sync; an absent key answers nil and drops what it was holding, which
/// is what "not connected" has to mean the instant it becomes true.
///
/// A `struct` with no isolation of its own: it lives on `AppState`, on the main actor, and the
/// value it hands out is an actor that does the work off it.
struct MeetingSyncCache {

    private var builtForKey: String?
    private var cached: MeetingSync?

    /// - Parameters:
    ///   - key: the device key as it is **right now**, or nil when this Mac is not connected.
    ///   - build: makes one for a key. Only called when there is nothing usable to hand back.
    mutating func value(for key: String?, build: (String) -> MeetingSync) -> MeetingSync? {
        guard let key else {
            clear()
            return nil
        }
        if let cached, builtForKey == key { return cached }
        let built = build(key)
        cached = built
        builtForKey = key
        return built
    }

    /// Drop whatever is held. Called on sign-out, so that nothing is still pointed at the account
    /// the user just left even for the moment before the next read.
    mutating func clear() {
        cached = nil
        builtForKey = nil
    }
}
