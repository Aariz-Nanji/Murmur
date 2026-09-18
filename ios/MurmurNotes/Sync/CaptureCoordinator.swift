import AVFoundation
import Foundation
import MurmurKit

/// Everything that happens after Stop: decode the file, transcribe it, queue the transcript.
///
/// Ordering is deliberate. The payload is enqueued to disk *before* any upload is attempted, so
/// killing the app between transcription and sync costs nothing — the queue picks it up on the
/// next launch, and sync is idempotent on `clientId`, so a resend updates rather than duplicates.
@MainActor
final class CaptureCoordinator {

    static let shared = CaptureCoordinator()

    private var cachedQueue: SyncQueue?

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
            client: MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        )
        cachedQueue = built
        return built
    }

    /// **Shared, not owned.** This used to be `ParakeetTranscriber()` — a private instance, which
    /// was correct while this was the only thing in the app that transcribed. The live pass is a
    /// second caller and the model is ~461 MB resident, so a second instance would be a second
    /// copy of the weights and an app iOS would kill rather than background. See `SpeechEngine`.
    ///
    /// The sharing also pays: by the time Stop is pressed the live pass has usually already loaded
    /// and warmed the model, so `prepare()` below returns immediately instead of costing the user
    /// a cold load they watch a progress bar for.
    private let transcriber = SpeechEngine.shared

    /// Takes the whole plan rather than a title.
    ///
    /// The folder has to travel with the title because it has the same problem and a worse
    /// deadline: it was decided when Record was tapped, and the capture it applies to does not
    /// exist on the server until the line below has run and a drain has succeeded. Passing it as
    /// far as the `enqueue` — into the same atomic write as the transcript — is what makes it
    /// survive the app dying anywhere in between. See `QueuedCapture.filing`.
    func finish(
        recording url: URL,
        session: RecordingSession,
        plan: CapturePlan,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try await transcriber.prepare()

        let samples = try Self.decode(url)
        let chunked = ChunkedTranscriber(transcriber: transcriber)
        let transcript = try await chunked.transcribe(samples, progress: progress)

        // **The measurement that would justify deleting the wait the user just sat through.**
        //
        // The live pass transcribed most of this recording while it was being made, on the same
        // chunk boundaries, with a fresh decoder state per chunk — so its text *should* be
        // identical to what has just been produced above, and if it reliably is then the
        // authoritative pass is doing work that was already done and Stop could return straight to
        // the library. "Should" is an argument; this is the counter that turns it into evidence, a
        // term of real lectures at a time.
        //
        // Log-only, deliberately. Nothing branches on it, nothing is shown, and the payload below
        // is the post-stop result whatever this says — promoting the live result is a decision to
        // be made from the numbers, not one to be slipped in by the code that gathers them.
        if let liveTranscript = await LiveTranscriptLog.shared.take(session.clientId) {
            let audit = LiveTranscriptAudit.compare(live: liveTranscript, against: transcript.segments)
            murmurLog(.info, Log.asr, "live", audit.summary)
        }

        let payload = CapturePayload(
            clientId: session.clientId,
            type: session.type,
            title: plan.title,
            startedAt: session.startedAt,
            durationSeconds: session.durationSeconds,
            transcript: transcript,
            bookmarks: session.bookmarks
        )

        // Enqueue first, drain second. If the app dies between the two, the lecture is safely on
        // disk — and now so is where it belongs — and the next drain sends both.
        try await queue?.enqueue(payload, filing: plan.filing)
        await drainPending()

        // Then push the note queue. The server does start a job when the transcript lands, but its
        // eager drain is best-effort and does nothing at all when the sync itself ate the sixty
        // second budget — which a large transcript insert against a cold database easily does. So
        // the phone is the primary driver, not a backstop.
        //
        // Not awaited, and deliberately outside the caller's error path: a lecture that synced
        // fine must not report an error because a nudge did not land.
        NoteQueueNudger.shared.nudge()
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

        let before = Set(await queue.pending().map(\.payload.clientId))
        let report = await queue.drain()
        let after = Set(await queue.pending().map(\.payload.clientId))

        // Whatever left the outbox during that drain reached the server, because the only way out
        // is `remove()` on a successful sync. See `discardAudio`.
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
    func discardWaiting(_ clientId: UUID) async {
        guard let queue else { return }
        await queue.remove(clientId)
        Self.discardAudio(for: [clientId])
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
    /// Two things do exist and both go:
    ///
    /// - The audio, at whichever extension this install wrote it with.
    /// - The live pass's preview text, which is about a file that no longer exists. Small, and
    ///   evicted after two more lectures anyway — but "the transcript of a recording I deleted" is
    ///   exactly the thing that must not be sitting in memory afterwards.
    ///
    /// The live pass has already been stood down by `AudioRecorderService.discard()` before this
    /// runs, but it does not have to have *finished*: a chunk can still be inside the model when
    /// the file is unlinked. That is safe rather than merely unlikely — the pass is a pure reader
    /// holding its own descriptor, and unlinking a file that is open leaves the reader with a valid
    /// inode until it closes. Its result is then dropped by the cancellation check before `append`,
    /// so a late chunk cannot publish text about a recording that no longer exists.
    ///
    /// **No `SyncActivity.publish`, unlike `discardWaiting`.** Nothing the library lists has
    /// changed: a recording in progress has never been a row, so a reload would re-fetch the same
    /// captures and re-read the same outbox to draw the identical screen. The one thing that does
    /// change — the record button coming back where the "return to recording" button was — is
    /// `recorder.isCapturing`, which is `@Observable` and updates itself.
    func discardInProgress(_ clientId: UUID) async {
        Self.discardAudio(for: [clientId])
        await LiveTranscriptLog.shared.forget(clientId)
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
    private static func decode(_ url: URL) throws -> [Float] {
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
