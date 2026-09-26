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
public actor MeetingSync {

    private let queue: SyncQueue
    private let finisher: CaptureFinisher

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

    /// Send whatever is ready. Safe to call as often as a screen likes: items inside their backoff
    /// are skipped, parked ones are skipped, and sync is idempotent on `clientId`.
    @discardableResult
    public func drain() async -> DrainReport {
        await queue.drain()
    }

    /// What this Mac is still holding for the account it is signed in to, for the menu bar to say
    /// so.
    ///
    /// Excludes anything recorded for a different account: those cannot be sent from here and
    /// listing them under "waiting to upload" would promise something that is not going to happen.
    /// They are `stranded()` instead, which says why.
    public func waiting() async -> [QueuedCapture] {
        let stranded = Set(await queue.strandedByAccountChange().map(\.payload.clientId))
        return await queue.unsent().filter { !stranded.contains($0.payload.clientId) }
    }

    /// Classes this Mac is holding for an account it is no longer signed in to.
    ///
    /// Kept, never purged. The alternative considered was deleting the outbox on disconnect, and
    /// it is the wrong trade: this sub-project exists because lectures vanished, and a sign-out is
    /// not a statement about a recording the user may still want. They stay, they are refused by
    /// `drain`, and signing back in makes them sendable again with nothing lost.
    public func stranded() async -> [QueuedCapture] {
        await queue.strandedByAccountChange()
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
