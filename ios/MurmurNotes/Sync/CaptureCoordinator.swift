import AVFoundation
import Foundation
import MurmurKit

/// Everything that happens after Stop: record that the lecture exists, transcribe it, sync it.
///
/// **The order of those three is the fix for a lecture this app lost.** It used to be the other
/// way round — download the model, decode, transcribe, and only then write the first durable
/// record — so every failure in between (a model download that timed out, a decode that threw, a
/// cancelled pass, the app being killed) left an audio file in `Documents/Recordings/` with no
/// queue entry beside it. That file is invisible to every screen in the app: the library lists
/// what the server has, "Waiting to upload" reads the outbox, and it was in neither. A user lost
/// five lectures to exactly this, over five days, while a 600 MB model download failed silently.
///
/// The ordering itself now lives in `CaptureFinisher`, in MurmurKit, and it moved for the reason
/// this bug survived so long: **nothing in this file is compiled by either test runner.** The iOS
/// target is not in `Package.swift`, so "the durable write happens before anything that can
/// throw" was, here, an untestable claim in a comment. There it is a unit test with a stub that
/// throws from `prepare()`.
///
/// What is left in this class is the part that genuinely needs the app: the real audio decode, the
/// real speech engines, the outbox's drain and the deletion of audio that has synced.
@MainActor
final class CaptureCoordinator {

    static let shared = CaptureCoordinator()

    private var cachedQueue: SyncQueue?

    /// The latest name and folder for each recording still being made. Beside the outbox, not in
    /// the recordings directory. See `RecordingPlanStore`.
    static let plans = RecordingPlanStore(
        directory: URL.documentsDirectory.appendingPathComponent("RecordingPlans", isDirectory: true)
    )

    /// Recordings the student discarded, marked before the discard is acknowledged so adoption
    /// never brings one back. The markers sit in the recordings directory, beside the audio they
    /// condemn. See `DiscardedRecordings`.
    static let discards = DiscardedRecordings(
        recordingsDirectory: AudioRecorderService.recordingsDirectory
    )

    /// Nil until the device has been enrolled.
    ///
    /// Built on demand and cached rather than `lazy`, and the difference is load-bearing: a
    /// `lazy var` is evaluated exactly once, so a read taken before enrolment would memoise
    /// `nil` and this singleton would have no queue for the rest of the process — every
    /// recording silently unsendable. Now the only thing memoised is a queue that was actually
    /// built.
    private var queue: SyncQueue? {
        if let cachedQueue { return cachedQueue }
        guard let key = DeviceEnrolment.deviceKey else { return nil }
        let built = SyncQueue(
            directory: URL.documentsDirectory.appendingPathComponent("SyncQueue", isDirectory: true),
            client: MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key),
            // The queue is where a discard is enforced: it asks for the marker before it writes
            // or sends an entry, and it is the only thing that clears one.
            discards: Self.discards
        )
        cachedQueue = built
        return built
    }

    /// The thing that owns the ordering. Built on demand for the same reason the queue is, and
    /// from the queue, so there is exactly one outbox in the process.
    private var cachedFinisher: CaptureFinisher?

    private var finisher: CaptureFinisher? {
        if let cachedFinisher { return cachedFinisher }
        guard let queue else { return nil }
        let built = CaptureFinisher(
            queue: queue,
            pipeline: SpeechPipeline(),
            recordingsDirectory: AudioRecorderService.recordingsDirectory,
            plans: Self.plans,
            // Screen-off transcription: iOS 26's continued-processing task when the system will
            // run one, inline otherwise. See `BackgroundTranscription`.
            host: ContinuedTaskHost(),
            betweenChunks: { try await BackgroundTranscription.awaitClearance() },
            stopSignal: BackgroundTranscription.shared.stopSignal
        )
        cachedFinisher = built
        return built
    }

    /// Takes the whole plan rather than a title.
    ///
    /// The folder has to travel with the title because it has the same problem and a worse
    /// deadline: it was decided when Record was tapped, and the capture it applies to does not
    /// exist on the server until the line below has run and a drain has succeeded. Passing it as
    /// far as the `enqueue` — into the same atomic write as the transcript — is what makes it
    /// survive the app dying anywhere in between. See `QueuedCapture.filing`.
    @discardableResult
    func finish(
        recording url: URL,
        session: RecordingSession,
        plan: CapturePlan,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> FinishRoute {
        // Built with a placeholder transcript, because at this instant there is no transcript and
        // the whole point is not to wait for one before writing anything down. Everything else in
        // it is already known and is the thing worth saving: the id that makes a later sync an
        // update rather than a duplicate, the title decided before the microphone opened, the
        // folder, the bookmarks, the measured duration.
        let payload = CapturePayload(
            clientId: session.clientId,
            type: session.type,
            title: plan.title,
            startedAt: session.startedAt,
            durationSeconds: session.durationSeconds,
            transcript: .notYetTranscribed,
            bookmarks: session.bookmarks
        )

        // **Unenrolled is the one case this still cannot make safe, and it is worth being plain
        // about.** With no device key there is no queue to write to, so there is nowhere durable
        // to put the recording. The audio is on disk, and `adoptOrphanedRecordings` is what picks
        // it up once a key exists — which is the strongest available answer, and is new: before
        // this, the recording was simply lost.
        guard let finisher else { return .transcribedInline }

        // The durable write is the first statement inside `finish`; submitting a background run
        // is the second; the fallible work is the third. See `CaptureFinisher`.
        let route = try await finisher.finish(
            payload, filing: plan.filing, audio: url, progress: progress
        )
        // A submitted or joined run drains and nudges when it ends; see `BackgroundTranscription`.
        guard route == .transcribedInline else { return route }
        await drainPending()

        // Then push the note queue. The server does start a job when the transcript lands, but its
        // eager drain is best-effort and does nothing at all when the sync itself ate the sixty
        // second budget — which a large transcript insert against a cold database easily does. So
        // the phone is the primary driver, not a backstop.
        //
        // Not awaited, and deliberately outside the caller's error path: a lecture that synced
        // fine must not report an error because a nudge did not land.
        NoteQueueNudger.shared.nudge()
        return route
    }

    // MARK: - Picking up what was left unfinished

    /// Transcribe everything on this phone that still owes a transcript.
    ///
    /// The action behind "Finish transcribing". Deliberately **not** run automatically at launch,
    /// and the reason is the failure that produced this work: on the user's phone the model was
    /// not there, so an automatic resume would have been five ninety-minute passes that each
    /// timed out fetching 600 MB, on every launch, for ever. Adoption at launch is automatic
    /// because it is a directory listing; transcription is a deliberate act because it is minutes
    /// of Neural Engine, a large download, and something the user may reasonably want to do on
    /// Wi-Fi rather than in a lecture theatre.
    ///
    /// Resumes rather than restarts: the outbox entry already holds the identity, name, folder,
    /// bookmarks and duration, so this fills in the one missing field. A recording whose
    /// transcript landed and whose *upload* failed is untouched by this — it is not awaiting a
    /// transcript — so retrying an upload never re-transcribes ninety minutes of audio.
    ///
    /// **One exception now, and it is narrow:** a recording whose pass iOS *interrupted* (or a
    /// recording pre-empted), or that was never attempted because the app was killed, is resumed
    /// automatically — but only when the speech model is already on this phone, which is what
    /// removes the reason above: an automatic resume can never start a download. See
    /// `TranscriptionResumePolicy`.
    @discardableResult
    func startResume(
        including include: @escaping @Sendable (QueuedCapture) -> Bool,
        status: @escaping @Sendable (TranscriptionRunStatus) -> Void
    ) async throws -> FinishRoute {
        guard let finisher else { return .transcribedInline }
        return try await finisher.startResume(
            including: include, progress: { _, _ in }, status: status
        )
    }

    /// The body of a background run: everything awaiting transcription that `include` admits,
    /// oldest first, re-reading the outbox after each so a recording stopped mid-run is reached.
    func runUnfinished(
        including include: @escaping @Sendable (QueuedCapture) -> Bool,
        status: @escaping @Sendable (TranscriptionRunStatus) -> Void
    ) async throws {
        guard let finisher else { return }
        try await finisher.resumeUnfinished(including: include, progress: { _, _ in }, status: status)
    }

    /// Adopt any audio on this phone that no queue entry knows about.
    ///
    /// **There is at least one such file on the user's phone right now** — in fact five — left by
    /// the ordering this build replaces. They are unreachable from every screen. This is what
    /// reaches them, and it runs on every refresh rather than only at launch because "every
    /// launch" is not a thing an iOS app reliably gets.
    ///
    /// `live` is the recording in progress, if there is one, and passing it is not optional
    /// politeness: audio for a lecture being recorded right now is on disk from its first second
    /// and has no queue entry until Stop, so it is indistinguishable from an orphan by the file
    /// alone. See `CaptureFinisher.adoptOrphans`, which states the full rule.
    @discardableResult
    func adoptOrphanedRecordings(excluding live: UUID?) async -> [UUID] {
        guard let finisher else { return [] }
        return await finisher.adoptOrphans(excluding: live.map { [$0] } ?? [])
    }

    // MARK: - Re-driving the outbox

    /// Send anything still sitting on disk.
    ///
    /// `SyncQueue.drain()` used to have exactly one call site — the line above, right after a
    /// recording was transcribed — which made the outbox durable but single-shot. A lecture
    /// recorded with no signal got one attempt, failed it, and then waited for the user to
    /// happen to record *another* lecture, because nothing else ever drained. That also made
    /// `BackoffPolicy.standard`'s documented "roughly an hour of trying" fictional: twelve
    /// attempts at growing intervals only happen if something asks twelve times.
    ///
    /// Safe to call as often as a screen likes. Items inside their backoff are skipped by
    /// `isDue`, parked items are skipped entirely, and sync is idempotent on `clientId`.
    @discardableResult
    func drainPending() async -> DrainReport {
        guard let queue else { return DrainReport() }

        // A discard that was committed and then interrupted is finished before anything is sent,
        // so a recording the student discarded is never uploaded by a drain that got here first.
        await finisher?.completeDiscards()

        let before = Set(await queue.pending().map(\.payload.clientId))
        let report = await queue.drain()
        let after = Set(await queue.pending().map(\.payload.clientId))

        // Whatever left the outbox during that drain reached the server, because the only way out
        // is `remove()` on a successful sync. See `discardAudio`.
        //
        // **Still true now that an entry can exist before its transcript does.** `drain()` skips
        // anything with `needsTranscription` outright, so such an entry is in both snapshots and
        // in neither difference — its audio is never a candidate for deletion, which is precisely
        // what must hold, because that audio is the only copy of a lecture the server has never
        // seen.
        Self.discardAudio(for: before.subtracting(after))
        return report
    }

    /// What is still waiting to reach the server, so the library can show it.
    ///
    /// Worth showing for the same reason the outbox exists: until a capture syncs it does not
    /// appear in the library at all, because the library lists what the *server* has. A lecture
    /// recorded in a basement therefore vanished from the user's point of view while being
    /// perfectly safe on disk, which is the worst possible combination of true and reassuring.
    /// `unsent()` and not `pending()`, and the difference is one state that only exists now that
    /// a capture can owe the server a filing as well as a transcript. An item whose transcript
    /// landed but whose folder has not been set is still in the outbox — the queue owes it a
    /// `PATCH` — and is also already a row in the library, fetched from the server. Listing it
    /// here as well would show one lecture in two sections, under a footer promising it is not on
    /// the server yet.
    func pendingUploads() async -> [QueuedCapture] {
        await queue?.unsent() ?? []
    }

    /// One recording's outbox entry, or nil once it has left — which only a successful sync does.
    func entry(for clientId: UUID) async -> QueuedCapture? {
        await queue?.pending().first { $0.payload.clientId == clientId }
    }

    /// Un-park everything and try it immediately — the "try again" button's action.
    ///
    /// `retryParked()` had zero call sites before this. Parking exists precisely so a user can
    /// re-drive an item the queue gave up on, and nothing in the app could.
    @discardableResult
    func retryParkedUploads() async -> DrainReport {
        guard let queue else { return DrainReport() }
        await queue.retryParked()
        return await drainPending()
    }

    // MARK: - What this phone still holds

    /// Throw away a recording that never reached the server.
    ///
    /// The delete button's other half. A capture in the outbox has no server id — that is what
    /// being in the outbox means — so `DELETE /api/captures/{id}` cannot touch it, and before this
    /// there was no way to get rid of one at all. A payload the server refuses outright (a
    /// `rejected` sync parks it) would otherwise sit in "Waiting to upload" for the life of the
    /// install, with a "Try uploading again" button that can only ever fail again.
    ///
    /// Both halves go, queue entry and audio, and there is nothing else: this is the complete set
    /// of what the phone holds for an unsynced capture.
    ///
    /// Through the same marker as a live discard, written first, so a kill between the two
    /// removals or an audio file that will not go cannot let orphan adoption bring the recording
    /// back. If the marker cannot be written nothing is removed and the row stays where it was.
    /// See `CaptureFinisher.discardWaiting`.
    func discardWaiting(_ clientId: UUID) async {
        guard let finisher else { return }
        do {
            try await finisher.discardWaiting(clientId)
        } catch {
            murmurLog(.error, Log.app, "app",
                      "could not record a discard, so the recording is kept: \(error.localizedDescription)")
        }
        // Through the same broadcaster as everything else, so the library reloads by the one
        // mechanism it already has rather than by a second one invented for this.
        await SyncActivity.shared.publish(.capturesChanged)
    }

    /// Throw away a recording the user abandoned while it was still being made.
    ///
    /// **Its own function rather than a call to `discardWaiting`, because the two differ in what
    /// there is to clean up, and the difference is the whole feature.** A waiting capture has been
    /// through `finish` — it has a transcript, a queue entry on disk and a place in the library's
    /// "Waiting to upload" list — so discarding one is a removal from the outbox. This one has been
    /// through none of that. It was never transcribed, so it was **never enqueued**, so there is no
    /// outbox entry to remove, nothing for `drainPending` to pick up on the next launch, and
    /// nothing the server will ever hear about. That is the guarantee the button promises, and it
    /// is kept by not writing the entry rather than by writing it and deleting it afterwards.
    ///
    /// Exactly one thing exists, and it goes: the audio, at whichever extension this install wrote
    /// it with.
    ///
    /// **It used to be two.** The live preview held text about the recording in
    /// `LiveTranscriptLog`, and forgetting it here was half the discard guarantee — "the transcript
    /// of a recording I deleted" being precisely the thing that must not survive the delete. The
    /// live pass has been removed, so there is no longer anywhere in the process for text about an
    /// un-transcribed recording to be: nothing reads the audio until `finish`, and `finish` is
    /// never reached for a discarded session. The guarantee is now held by there being nothing to
    /// clear rather than by clearing it, which is the stronger of the two.
    ///
    /// **No `SyncActivity.publish`, unlike `discardWaiting`.** Nothing the library lists has
    /// changed: a recording in progress has never been a row, so a reload would re-fetch the same
    /// captures and re-read the same outbox to draw the identical screen. The one thing that does
    /// change — the record button coming back where the "return to recording" button was — is
    /// `recorder.isCapturing`, which is `@Observable` and updates itself.
    func discardInProgress(_ clientId: UUID) async {
        // Through the marker written before the discard was acknowledged: it goes only once no
        // file of this recording is left, and every later pass retries until then. Inside the
        // queue when there is one, so the marker cannot be cleared between an adoption's checks
        // and its write. With no device key there is no queue, so nothing can adopt or send.
        if let finisher {
            await finisher.completeDiscard(clientId)
        } else {
            Self.plans.remove(for: clientId)
            Self.discards.finish(clientId)
        }
    }

    /// Delete the audio for captures that no longer need it.
    ///
    /// **This is the app's only local copy of a recording, and until now it was never deleted.**
    /// Finding that out was the point of looking: `Documents/Recordings/<clientId>.m4a` is written
    /// when recording starts, read once by `finish()` to be transcribed, and then kept for ever.
    /// Nothing in the app ever reads it again — there is no player, and re-transcription would
    /// need the model and the audio and produces something the server already has. At ~21 MB for a
    /// 90-minute lecture that is a term's worth of dead files, and the cost is not merely disk:
    /// `DiskSpaceGuard` refuses to *start* a recording when space is short, so the leak ends in an
    /// app that will not record.
    ///
    /// It also matters for delete specifically. A server-side delete cannot reach these files —
    /// the API identifies a capture by its server id and the audio is named by `clientId`, which
    /// the server never sends back — so every deleted lecture would have left an unreachable file
    /// behind that no screen could ever offer to remove.
    ///
    /// Called with exactly the ids that left the outbox by syncing, never with a sweep of the
    /// directory. A sweep looks equivalent and is not: a file with no queue entry is *also* what a
    /// recording looks like between Stop and the end of transcription, so a sweep after a crash
    /// mid-transcription would delete a lecture that happened once and was never sent.
    ///
    /// **Every extension, not the current one.** The recorder writes `.caf` as of this build and
    /// wrote `.m4a` before it, and an install that is being *updated* has both on disk. A delete
    /// that rebuilt only the new path would walk past every pre-update recording and leave it
    /// there for good — the unreachable-file failure this function's own comment is about,
    /// reintroduced by the fix for something else. `possibleRecordingURLs` is the single list of
    /// names a recording can have; removing a path that does not exist costs a failed syscall.
    ///
    /// The loop that used to be written out here is now `RecordingFile.removeAll`, in MurmurKit,
    /// and it moved for the same reason the naming rule did: a user-facing irreversible button now
    /// goes through it, and the interesting case — a phone updated from the `.m4a` build — is
    /// unreachable from anything either test runner can compile while it lives in this target.
    /// Same list of names, same failed syscall, one place that can be tested.
    private static func discardAudio(for clientIds: some Sequence<UUID>) {
        for id in clientIds {
            RecordingFile.removeAll(for: id, in: AudioRecorderService.recordingsDirectory)
        }
    }

    /// Read the recording back as 16 kHz mono Float32 — the format the model wants.
    ///
    /// **This used to drive an `AVAudioConverter` and no longer needs to.** The recorder now writes
    /// 16 kHz mono 16-bit LPCM (see `AudioRecorderService.start`), and `AVAudioFile` hands a file
    /// like that back in its `processingFormat`, which for that file *is* Float32 / 16 kHz / mono
    /// non-interleaved — the target the converter was being built to reach. The whole apparatus was
    /// converting a format to itself: a second buffer, a `@Sendable` input block, an object invented
    /// purely to hold one pointer across it, and an `OSStatus` error path. All of it deleted, which
    /// is the one kind of change that cannot introduce a bug in what it removes.
    ///
    /// The old code is not merely redundant, it was the wrong shape for the new file: an AAC frame
    /// decodes to whatever the codec says, so the converter had to cope with a resample. LPCM does
    /// not. What replaces it is a read loop and nothing else.
    ///
    /// `processingFormat` is asserted rather than assumed. A pre-CAF `.m4a` left on disk by an
    /// older install decodes at 16 kHz mono too — the recorder asked for that — but if a file ever
    /// arrives that does not, failing with a sentence beats feeding the model interleaved 48 kHz
    /// audio, which produces a chipmunk transcript rather than an error.
    ///
    /// Note this still loads the entire recording into memory: ~344 MB for a 90-minute lecture at
    /// 16 kHz, alongside a ~461 MB model. `ChunkedTranscriber` bounds what the *model* sees, not
    /// what the process holds. Streaming chunk-by-chunk from the file would fix that; the live pass
    /// does exactly that and is proof it is possible here too, but this is the authoritative path
    /// and changing it is not this build's business.
    /// `nonisolated` so the pipeline can call it off the main actor, which is where it belongs:
    /// this reads ~344 MB of a ninety-minute lecture off disk and must never run on the actor
    /// drawing the progress bar. It was implicitly main-actor only because the enclosing class is,
    /// and the only reason that never showed up is that it was called from a main-actor context
    /// and hopped nowhere.
    fileprivate nonisolated static func decode(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat

        guard format.commonFormat == .pcmFormatFloat32,
              format.channelCount == AVAudioChannelCount(AudioFormat.channelCount),
              format.sampleRate == AudioFormat.sampleRate
        else {
            throw TranscriptionError.engineFailed(
                "recording is \(format.sampleRate) Hz / \(format.channelCount) ch, expected "
                + "\(AudioFormat.sampleRate) Hz mono"
            )
        }

        let accumulator = SampleAccumulator(sampleRate: AudioFormat.sampleRate)
        accumulator.prepare(forSeconds: Double(file.length) / format.sampleRate + 1)

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16384) else {
            throw TranscriptionError.engineFailed("could not allocate a read buffer")
        }

        // Driven by `framePosition` against `length`, NOT by waiting for a zero-length read.
        //
        // `AVAudioFile.read(into:)` **throws** at end of file rather than returning a buffer with
        // `frameLength == 0`, so a `while true` loop that breaks on zero never reaches its exit
        // condition — it consumes the whole file and then throws on the following read. That
        // surfaced as "OSStatus error -39" (eofErr) on every single recording, which looked like
        // a corrupt-file problem and was really an off-by-one-read.
        while file.framePosition < file.length {
            try file.read(into: buffer)
            // Belt and braces: if a future SDK does return an empty buffer at EOF, stop rather
            // than spinning forever against a `framePosition` that no longer advances.
            if buffer.frameLength == 0 { break }
            if let channel = buffer.floatChannelData?[0] {
                accumulator.append(channel, count: Int(buffer.frameLength))
            }
        }

        return accumulator.takeSamples()
    }
}

/// The real three steps, wired to the real engines.
///
/// This is the whole of what `CaptureFinisher` could not be given in MurmurKit: an `AVAudioFile`
/// read and two CoreML models. Everything *about the order they are called in* is on the other
/// side of this seam, where it can be tested; everything that needs a phone is here, where it
/// cannot.
///
/// A `struct` with no stored state, so it is trivially `Sendable`: the models it drives are
/// `SpeechEngine`'s, shared process-wide, and a pipeline that held its own would be the second
/// copy of the weights that `SpeechEngine` exists to prevent.
private struct SpeechPipeline: TranscriptionPipeline {

    /// The step that failed on the user's phone, every time, for five days.
    ///
    /// `DualEngineTranscriber.prepare` only throws when the **primary** cannot be loaded — the
    /// secondary is allowed to fail quietly — so a throw here really does mean "this phone cannot
    /// transcribe anything", which is what `CaptureFinisher` reports it as.
    func prepare() async throws {
        try await SpeechEngine.dual.prepare()
    }

    func decode(_ audio: URL) throws -> [Float] {
        try CaptureCoordinator.decode(audio)
    }

    func transcribe(
        _ samples: [Float], progress: @escaping @Sendable (Double) -> Void
    ) async throws -> TranscriptPayload {
        try await ChunkedTranscriber(transcriber: SpeechEngine.dual)
            .transcribe(samples, progress: progress)
    }

    /// The checkpointed pass: resumes from where an interrupted one stopped and writes its
    /// progress beside the outbox entry after every thirty seconds of audio.
    func transcribe(
        _ samples: [Float], context: TranscriptionPassContext
    ) async throws -> TranscriptPayload {
        try await ChunkedTranscriber(transcriber: SpeechEngine.dual)
            .transcribe(samples, context: context)
    }

    /// **Hand back the second engine the moment the pass is over, including when it fails.**
    ///
    /// ~150 MB, and the entire argument for spending it is that it is spent with the app
    /// foregrounded and the user watching a progress bar. That stops being true the instant
    /// transcription ends, whichever way it ends. The live pass's mistake was a model that
    /// outlived the reason it was loaded; this is what stops that happening again with a
    /// different model.
    ///
    /// It used to be a `do`/`catch` around the transcribe call here, which covered the one error
    /// path that existed at the time. As a protocol member it is called on *every* path by
    /// construction — a decode that throws, a model that never loaded, a cancelled pass — which is
    /// the same guarantee held by the shape of the code rather than by remembering.
    ///
    /// Deliberately `shutdownSecondary()` and not `shutdown()`: Parakeet stays resident, as it
    /// always has, so the next recording does not pay a cold load. Idempotent, as the protocol
    /// requires — shutting down a model that is already down costs nothing.
    func finishedPass() async {
        await SpeechEngine.dual.shutdownSecondary()
    }
}
