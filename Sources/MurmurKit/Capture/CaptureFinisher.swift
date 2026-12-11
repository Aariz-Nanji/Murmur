import Foundation

/// The three fallible steps between Stop and a transcript, as one injectable thing.
///
/// This protocol exists because of where the bug it guards against lived. The ordering it is
/// driven by — durable record first, model second — was written inside the iOS app target, which
/// **neither test runner compiles**: the app is not in `Package.swift`, so a `swift test` cannot
/// reach a line of it. That is exactly where an ordering whose only symptom is a lost lecture
/// should not live. Split out here, "a model download that times out must leave a recoverable
/// item" is an ordinary unit test with a stub that throws from `prepare()`.
///
/// Three members rather than one `transcribe(fileAt:)` closure, because the three fail for
/// genuinely different reasons and a test has to be able to pick one: `prepare` is a network
/// download (the step that actually cost the user a lecture), `decode` is a file read, and
/// `transcribe` is minutes of inference that a kill, a cancellation or a bad chunk can end.
public protocol TranscriptionPipeline: Sendable {

    /// Load the speech models, downloading them if this phone has not got them yet. The step that
    /// times out on a bad connection.
    func prepare() async throws

    /// Read the recording off disk as 16 kHz mono Float32.
    func decode(_ audio: URL) throws -> [Float]

    /// Turn samples into text. Long-running; reports 0...1 as it goes.
    func transcribe(
        _ samples: [Float], progress: @escaping @Sendable (Double) -> Void
    ) async throws -> TranscriptPayload

    /// Turn samples into text, resuming from a checkpoint and writing one after every chunk.
    ///
    /// Defaulted to the plain pass above, so a pipeline that cannot checkpoint (the Mac's meeting
    /// pipeline, the test doubles that predate this) keeps exactly its old behaviour: it ignores the
    /// checkpoint and starts from zero, which is what every pass did before.
    func transcribe(
        _ samples: [Float], context: TranscriptionPassContext
    ) async throws -> TranscriptPayload

    /// Release whatever the pass borrowed, however the pass ended.
    ///
    /// Called on the success path and on every error path, so it must be idempotent: the app's
    /// implementation shuts down the second engine, and shutting down a model that is already
    /// down has to cost nothing.
    func finishedPass() async
}

extension TranscriptionPipeline {
    public func transcribe(
        _ samples: [Float], context: TranscriptionPassContext
    ) async throws -> TranscriptPayload {
        try await transcribe(samples, progress: context.progress)
    }
}

/// A transcription attempt that failed, and which step it failed at.
///
/// Thrown rather than the engine's own error, and shown to the user in preference to it, because
/// the engine's wording is the reason five lectures were lost quietly: "The operation couldn’t be
/// completed" over a model that was never downloaded tells the user nothing they can act on. The
/// underlying error is kept so it still reaches the log.
///
/// **Every message ends by saying the recording is safe**, because after this change it always is
/// — that is what the outbox entry written at Stop guarantees — and the one thing a user needs to
/// know when transcription fails is that the lecture has not gone.
public struct TranscriptionAttemptFailure: LocalizedError {

    public let reason: TranscriptionFailureReason
    public let underlying: any Error

    public init(_ reason: TranscriptionFailureReason, _ underlying: any Error) {
        self.reason = reason
        self.underlying = underlying
    }

    public var errorDescription: String? {
        switch reason {
        case .speechModelUnavailable:
            return "The speech model has not finished downloading to this phone, so this "
                + "recording could not be transcribed. Open Settings to download it. The "
                + "recording is saved here and will wait."
        case .audioUnreadable:
            return "This recording's audio could not be read: "
                + "\(underlying.localizedDescription) It is still saved on this phone."
        case .transcriptionFailed:
            return "Transcribing did not finish: \(underlying.localizedDescription) The "
                + "recording is saved on this phone and you can try again."
        case .audioMissing:
            return "The audio for this recording is no longer on this phone."
        case .interrupted:
            return "Transcribing paused part-way through. The recording is saved on this phone "
                + "and carries on from where it stopped."
        }
    }
}

/// Everything that happens to a recording after Stop, in an order that cannot lose one.
///
/// ### The bug this type is the answer to
///
/// The sequence used to be: download the model, decode the file, transcribe it, *then* write the
/// first durable record of the lecture. Every one of those steps can fail, and when one did the
/// audio sat in `Documents/Recordings/` with no queue entry beside it — which meant it was not in
/// the library (that lists what the server has), not in "Waiting to upload" (that reads the
/// outbox), and not reachable by any screen in the app. A real user lost a real ninety-minute
/// lecture to exactly this: `prepare()` timed out fetching the speech model, and the recording
/// was simply gone.
///
/// So the order is inverted, and the inversion is the entire fix: **`finish` writes the outbox
/// entry before it touches anything that can throw.** From that instant the recording is a row on
/// screen. Whatever happens next — a timeout, a corrupt file, a cancelled pass, the app being
/// killed outright — leaves a visible, named, retryable item rather than an orphan.
///
/// ### Why an actor
///
/// `inFlight` is the reason. Two things must never transcribe the same recording at once (two
/// passes writing the same entry, and two copies of a 600 MB model), and "is this one already
/// being worked on?" is also the question that keeps orphan adoption from adopting a recording
/// this process is in the middle of. One set, one isolation domain, no locks.
public actor CaptureFinisher {

    /// What an adopted orphan becomes, for the platform doing the adopting.
    ///
    /// Adoption is the one path that has to *invent* a payload — the session that knew what this
    /// recording was died with the process — and the three things it invents are not the same on
    /// every device. An iPhone finds a lecture it recorded itself; a Mac finds a meeting it
    /// captured from a call, and sending that up as `type: .lecture, source: .ios` would file a
    /// class under the wrong kind and credit it to the wrong device, in rows the user cannot
    /// correct. Parameterising it here rather than writing a second adopter is the point: the
    /// exclusion rules — which are the part that can lose a recording, or enqueue one out from
    /// under a live recorder — stay in one place with one test suite.
    public struct Adoption: Sendable {
        public let type: CaptureType
        public let source: CaptureSource
        /// What to call it, given the only timestamp that survived: the file's creation date.
        public let title: @Sendable (Date) -> String

        public init(
            type: CaptureType,
            source: CaptureSource,
            title: @escaping @Sendable (Date) -> String
        ) {
            self.type = type
            self.source = source
            self.title = title
        }

        /// What every caller meant before this was a parameter, spelled out so it keeps meaning it.
        public static let lecture = Adoption(type: .lecture, source: .ios) { startedAt in
            CaptureNaming.suggestedTitle(folderName: nil, at: startedAt)
        }
    }

    private let queue: SyncQueue
    private let pipeline: any TranscriptionPipeline
    private let recordingsDirectory: URL
    private let adoption: Adoption
    /// The latest name and folder chosen for each recording still being made. Nil on the Mac and
    /// in tests that predate it: adoption then invents a plan, as it always did.
    private let plans: RecordingPlanStore?
    /// Recordings the student discarded. Never adopted; their discards are finished here.
    private let discards: DiscardedRecordings?
    private let host: (any ContinuedTranscriptionHost)?
    private let betweenChunks: @Sendable () async throws -> Void
    private let now: @Sendable () -> Date

    /// Why the pass in progress is being cancelled, set by whoever cancels it. See the type.
    public nonisolated let stopSignal: TranscriptionStopSignal

    /// A `resumeUnfinished` loop is running in this actor.
    ///
    /// The answer to "is a run already in progress?", which decides whether a Stop submits a new
    /// background task or leaves the recording for the running loop to find (spec piece 5: serial,
    /// never concurrent — two decodes of two lectures is ~700 MB of audio on top of the models).
    private var runActive = false

    /// Set when something was enqueued, or a resume was asked for, while the loop was suspended.
    /// The loop checks it before ending, which closes the window between "the loop read an empty
    /// outbox" and "the loop marked itself finished" in which a Stop would otherwise join a run
    /// that was about to stop looking.
    private var lookAgain = false

    /// When a background task was last accepted and has not yet started its run. A Stop in that
    /// window joins it rather than submitting a second; the window is bounded because a task the
    /// system accepted and then never launched must not swallow every later Stop.
    private var submittedAt: Date?
    private static let submissionWindow: TimeInterval = 60

    /// Recordings this process is transcribing right now.
    ///
    /// Held rather than derived, because there is nothing on disk that distinguishes "being
    /// transcribed" from "waiting to be transcribed" — both are an entry with
    /// `needsTranscription` and a file beside it. A second resume triggered while the first is
    /// still running (the user taps the button twice, a foreground refresh lands mid-pass) would
    /// otherwise run the whole pass again.
    private var inFlight: Set<UUID> = []

    /// - Parameters:
    ///   - host: asks the system for time to transcribe with the screen off. Nil — the Mac, and
    ///     every test that predates this — means transcribe inline, exactly as before.
    ///   - betweenChunks: called before every chunk; where pacing (heat, Low Power Mode, a live
    ///     recording) waits. See `TranscriptionPacing`.
    ///   - stopSignal: shared with whoever cancels a run, so a cancellation carries its reason.
    public init(
        queue: SyncQueue,
        pipeline: any TranscriptionPipeline,
        recordingsDirectory: URL,
        adopting adoption: Adoption = .lecture,
        plans: RecordingPlanStore? = nil,
        discards: DiscardedRecordings? = nil,
        host: (any ContinuedTranscriptionHost)? = nil,
        betweenChunks: @escaping @Sendable () async throws -> Void = {},
        stopSignal: TranscriptionStopSignal = TranscriptionStopSignal(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.queue = queue
        self.pipeline = pipeline
        self.recordingsDirectory = recordingsDirectory
        self.adoption = adoption
        self.plans = plans
        self.discards = discards
        self.host = host
        self.betweenChunks = betweenChunks
        self.stopSignal = stopSignal
        self.now = now
    }

    /// What this process is currently working on. Exposed so a caller assembling the "do not
    /// adopt these" set does not have to guess.
    public var transcribingNow: Set<UUID> { inFlight }

    /// Whether a run is in progress or about to start. A screen uses it to decide whether to show
    /// the pill; `finish` uses it to decide whether to submit.
    public var isBusy: Bool { runActive || !inFlight.isEmpty || submissionPending }

    private var submissionPending: Bool {
        guard let submittedAt else { return false }
        return now().timeIntervalSince(submittedAt) < Self.submissionWindow
    }

    /// The order a run works through the outbox: oldest recording first, so a lecture paused by a
    /// newer one resumes before it, and a backlog clears in the order it was recorded. Ties broken
    /// by id so the order is deterministic.
    public static func runOrder(_ a: QueuedCapture, _ b: QueuedCapture) -> Bool {
        if a.payload.startedAt != b.payload.startedAt {
            return a.payload.startedAt < b.payload.startedAt
        }
        return a.payload.clientId.uuidString < b.payload.clientId.uuidString
    }

    // MARK: - Stop

    /// Record the lecture's existence, then transcribe it.
    ///
    /// Two statements, and the order of them is the feature. Read the second one as "everything
    /// that can go wrong", because it is: the enqueue above it is a single atomic write to local
    /// storage, and every network call, every file read and every minute of inference is below
    /// it.
    ///
    /// `payload` arrives carrying `TranscriptPayload.notYetTranscribed`. It is not a lie the queue
    /// can act on — `needsTranscription` is set on the entry and `drain()` refuses to send it —
    /// and it is what lets the durable write happen at Stop without making `CapturePayload`'s
    /// transcript optional, which would put "a capture with no transcript" into the type that is
    /// the body of `POST /api/captures`.
    ///
    /// Throws whatever the pipeline threw, so the screen can still say what went wrong. The
    /// difference from before is what the throw now leaves behind.
    ///
    /// ### Three statements now, and the first one has not moved
    ///
    /// 1. The durable write. Still first, still before anything that can fail — **a background
    ///    task is never what makes a recording durable.**
    /// 2. If a run is already going, stop here: it re-reads the outbox and will find this one
    ///    (serial, never concurrent). Otherwise ask the host to run in the background.
    /// 3. Only if that was refused — or there is no host — transcribe inline, exactly as before.
    ///    The user loses the screen-off benefit for this lecture and nothing else.
    @discardableResult
    public func finish(
        _ payload: CapturePayload,
        filing: CaptureUpdate.Filing,
        audio: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> FinishRoute {
        try await queue.enqueueAwaitingTranscription(payload, filing: filing)
        // The outbox entry carries the name and folder from here on.
        plans?.remove(for: payload.clientId)

        if runActive || submissionPending {
            lookAgain = true
            return .joinedRunningPass
        }
        if try await submitToHost() { return .submitted }
        // `submitToHost` suspended; a run may have begun meanwhile (a tap, a launch handler).
        if runActive {
            lookAgain = true
            return .joinedRunningPass
        }

        try await transcribe(payload.clientId, audio: audio, progress: progress)
        return .transcribedInline
    }

    /// Ask the host for a background run covering everything awaiting transcription. True when it
    /// accepted. Never throws for a refusal — a refusal is the ordinary "transcribe it here" case;
    /// it throws only if cancelled.
    private func submitToHost(
        including include: @Sendable (QueuedCapture) -> Bool = { _ in true }
    ) async throws -> Bool {
        guard let host else { return false }
        let awaiting = await queue.awaitingTranscription()
            .filter { include($0) && !inFlight.contains($0.payload.clientId) }
            .sorted(by: Self.runOrder)
        guard let first = awaiting.first else { return false }
        let request = TranscriptionTaskRequest(
            title: TranscriptionTaskPresentation.title(for: first),
            subtitle: TranscriptionTaskPresentation.subtitle(position: 1, of: awaiting.count),
            totalUnitCount: Int64(awaiting.count) * TranscriptionTaskPresentation.unitsPerRecording
        )
        do {
            try await host.submit(request)
            submittedAt = now()
            return true
        } catch {
            try Task.checkCancellation()
            murmurLog(.info, Log.asr, "asr",
                      "background run not accepted (\(error.localizedDescription)); transcribing here")
            return false
        }
    }

    /// Start working through what is waiting — the "Finish transcribing" button, and an automatic
    /// resume — by the same route a Stop takes: join a run if one is going, else ask the host,
    /// else do it here. A tap followed by locking the phone gets the same outcome as a Stop
    /// followed by locking it.
    @discardableResult
    public func startResume(
        including include: @escaping @Sendable (QueuedCapture) -> Bool = { _ in true },
        progress: @escaping @Sendable (UUID, Double) -> Void,
        status: (@Sendable (TranscriptionRunStatus) -> Void)? = nil
    ) async throws -> FinishRoute {
        if runActive || submissionPending {
            lookAgain = true
            return .joinedRunningPass
        }
        if try await submitToHost(including: include) { return .submitted }
        if runActive {
            lookAgain = true
            return .joinedRunningPass
        }
        try await resumeUnfinished(including: include, progress: progress, status: status)
        return .transcribedInline
    }

    // MARK: - Picking up where it left off

    /// Transcribe everything in the outbox that still owes a transcript.
    ///
    /// **This is a resume, not a restart, and the distinction is what the outbox entry buys.**
    /// Everything decided about the recording already exists and is not recomputed: its
    /// `clientId` (so the eventual sync updates rather than duplicates), the title the user typed
    /// before the microphone opened, the folder it is to be filed into, its bookmarks, its
    /// measured duration. Nothing here rebuilds any of that from a fresh `Date()` — it reads the
    /// entry and fills in the one field that is missing. A recording whose transcript landed and
    /// whose *upload* then failed has `needsTranscription == false`, so it is not in this list at
    /// all: retrying it re-sends, it never re-transcribes.
    ///
    /// Keeps going after a failure and throws the first error at the end. One unreadable
    /// recording must not strand every other lecture behind it — which is the same mistake
    /// `ChunkedTranscriber` made at the chunk level and fixed for the same reason.
    ///
    /// Progress is reported per recording so a screen can show which one it is on.
    ///
    /// ### A loop, not a snapshot
    ///
    /// It used to take one snapshot of `awaitingTranscription()` and walk it, so a recording
    /// stopped *during* a run sat untranscribed until the next tap — the exact thing background
    /// transcription exists to remove. It now re-reads the outbox after every recording and keeps
    /// going while there is an entry **this call has not already attempted**. Tracking attempted
    /// ids, rather than looping until the list is empty, is what makes it terminate: a parked
    /// failure stays in `awaitingTranscription()` for ever by design, and "until empty" would re-run
    /// a ninety-minute pass that just failed, on a loop, in the user's pocket.
    ///
    /// Stops at the first cancellation without touching the rest: an expired background task or a
    /// pre-empting recording means *stop now*, and the recordings not yet reached keep whatever
    /// state they had.
    ///
    /// - Parameters:
    ///   - include: which entries this run is for. An automatic resume passes
    ///     `TranscriptionResumePolicy.resumesAutomatically`; a tap passes everything.
    ///   - status: position, total and fraction, for the system UI. The total only ever grows.
    public func resumeUnfinished(
        including include: @escaping @Sendable (QueuedCapture) -> Bool = { _ in true },
        progress: @escaping @Sendable (UUID, Double) -> Void,
        status: (@Sendable (TranscriptionRunStatus) -> Void)? = nil
    ) async throws {
        // The task the host was asked for has started (this is its body), or a tap got here first.
        submittedAt = nil
        if runActive {
            // One loop at a time. The running one will see whatever this call would have.
            lookAgain = true
            return
        }
        runActive = true
        defer { runActive = false }

        var firstError: (any Error)?
        var attempted: Set<UUID> = []
        var total = 0

        /// Set the moment `prepare()` fails, and it stops the loop attempting anything else.
        ///
        /// **This is what keeps a recovery from becoming a retry loop.** The model is one thing
        /// shared by every recording on the phone: if it could not be fetched for the first
        /// lecture it will not be there for the second, so attempting all five means five network
        /// timeouts, several minutes of a spinner and a flat battery, ending in exactly the state
        /// one attempt would have reached. The remaining entries are marked with the same reason
        /// without being attempted, so every card says the same true thing and the screen offers
        /// the one action that can change it.
        var speechModelUnavailable = false

        while !Task.isCancelled {
            lookAgain = false
            let candidates = await queue.awaitingTranscription()
                .filter { !attempted.contains($0.payload.clientId) }
                .filter { !inFlight.contains($0.payload.clientId) }
                .filter(include)
                .sorted(by: Self.runOrder)
            guard let item = candidates.first else {
                // Something arrived while the read above was suspended. Look once more.
                if lookAgain { continue }
                break
            }
            let id = item.payload.clientId
            attempted.insert(id)
            total = max(total, attempted.count + candidates.count - 1)

            if speechModelUnavailable {
                await queue.markTranscriptionFailed(id, reason: .speechModelUnavailable)
                continue
            }

            guard let audio = RecordingFile.existingURL(for: id, in: recordingsDirectory) else {
                // The entry says there is audio and there is not. Unrecoverable, but the entry
                // stays: deleting it would destroy the only remaining record that the lecture
                // happened, which is the failure this whole type exists to prevent, arrived at
                // from the other direction. Parked, so the card says so and stops offering a
                // retry that cannot work.
                await queue.markTranscriptionFailed(id, reason: .audioMissing)
                continue
            }

            let title = TranscriptionTaskPresentation.title(for: item)
            let position = attempted.count
            let runTotal = total
            let report: @Sendable (Double) -> Void = { fraction in
                progress(id, fraction)
                status?(TranscriptionRunStatus(
                    clientId: id, title: title, position: position, total: runTotal,
                    fraction: fraction
                ))
            }
            report(0)

            do {
                try await transcribe(id, audio: audio, progress: report)
            } catch let attempt as TranscriptionAttemptFailure {
                if attempt.reason == .speechModelUnavailable { speechModelUnavailable = true }
                firstError = firstError ?? attempt
            } catch {
                firstError = firstError ?? error
            }
        }

        if let firstError { throw firstError }
    }

    /// One pass over one recording. The only place the pipeline is driven.
    ///
    /// Shared by `finish` and `resumeUnfinished` so that a first attempt and a retry cannot drift
    /// — in particular so that both of them record their failure the same way, which is what makes
    /// "the app was killed" and "the download threw" land in the same visible state.
    private func transcribe(
        _ clientId: UUID, audio: URL, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard !inFlight.contains(clientId) else { return }
        inFlight.insert(clientId)
        defer { inFlight.remove(clientId) }
        // A reason left over from a cancellation that never reached a pass must not label this one.
        if !Task.isCancelled { stopSignal.clear() }

        do {
            // Each step is caught separately, and that is the whole of how a failure gets a
            // *reason*. The alternative — one `do` around all three and a guess at the message —
            // would mean matching on FluidAudio's and WhisperKit's error text, which is a rule
            // that rots silently the first time either of them rewords something. Here the reason
            // is structural: whichever call is on the failing line is what went wrong.
            do { try await pipeline.prepare() }
            catch {
                // Cancelled while loading is a cancellation, not a missing model: labelling it
                // `.speechModelUnavailable` would send the user to download something they have.
                if Self.isCancellation(error) { throw CancellationError() }
                throw TranscriptionAttemptFailure(.speechModelUnavailable, error)
            }
            try Task.checkCancellation()

            let samples: [Float]
            do { samples = try pipeline.decode(audio) }
            catch { throw TranscriptionAttemptFailure(.audioUnreadable, error) }

            // Read fresh: whatever an earlier, interrupted pass got through. The pipeline checks
            // it matches this audio before trusting it.
            let resumingFrom = await queue.checkpoint(for: clientId)
            let context = TranscriptionPassContext(
                clientId: clientId,
                resumingFrom: resumingFrom,
                checkpoint: { [queue] checkpoint in await queue.saveCheckpoint(checkpoint) },
                betweenChunks: betweenChunks,
                progress: progress
            )

            let transcript: TranscriptPayload
            do { transcript = try await pipeline.transcribe(samples, context: context) }
            catch {
                if Self.isCancellation(error) { throw CancellationError() }
                throw TranscriptionAttemptFailure(.transcriptionFailed, error)
            }

            await pipeline.finishedPass()

            // Only ever used when the entry has no duration of its own — an adopted orphan, which
            // has no session to ask. See `SyncQueue.attachTranscript`.
            let seconds = Int((Double(samples.count) / AudioFormat.sampleRate).rounded())
            try await queue.attachTranscript(
                transcript, to: clientId, durationSecondsIfUnknown: seconds
            )
        } catch {
            // Released here as well, because the pass is over whichever way it ended and the
            // second engine is ~150 MB. Idempotent by contract, so the success path above having
            // already released is not a problem.
            await pipeline.finishedPass()

            // A cancellation gets whatever reason its canceller gave: `.interrupted` for iOS
            // taking the time back or a recording pre-empting the pass (which resume by
            // themselves), `.transcriptionFailed` for a Stop in the system UI (which waits for
            // "Finish transcribing"). Nobody saying is read as a failure — the old behaviour.
            // The checkpoint written after the last finished chunk stays either way.
            if Self.isCancellation(error) {
                let reason = stopSignal.consume() ?? .transcriptionFailed
                await queue.markTranscriptionFailed(clientId, reason: reason)
                throw TranscriptionAttemptFailure(reason, CancellationError())
            }
            let attempt = error as? TranscriptionAttemptFailure
            await queue.markTranscriptionFailed(
                clientId, reason: attempt?.reason ?? .transcriptionFailed
            )
            throw error
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let attempt = error as? TranscriptionAttemptFailure {
            return attempt.underlying is CancellationError
        }
        return Task.isCancelled
    }

    // MARK: - Recordings from before any of this existed

    /// Find audio on disk that no queue entry knows about, and give it one.
    ///
    /// There is at least one such file on the user's phone right now — the lecture that was lost
    /// — and it is reachable by nothing. This is what reaches it. An adopted recording becomes an
    /// ordinary untranscribed outbox entry, which is to say a visible row with a button.
    ///
    /// **`busy` is the whole of the care this needs, because a file with no queue entry is also
    /// what a recording in progress looks like.** `AVAudioRecorder` writes continuously, so the
    /// audio for a lecture happening right now is on disk from its first second, and it has no
    /// outbox entry until Stop. Adopting that would enqueue a recording that is still being made:
    /// the library would show it as waiting, a resume could start transcribing a file the recorder
    /// still has open, and the entry Stop then writes would collide with it. So the caller passes
    /// the id of anything live in this process, and this actor adds whatever it is transcribing
    /// itself. The three exclusions together are the definition of an orphan:
    ///
    /// 1. it has a queue entry → not an orphan, it is already recoverable;
    /// 2. it is the recording in progress (or paused, or interrupted) → not an orphan, it is a
    ///    lecture happening now, and Stop will enqueue it;
    /// 3. it is being transcribed by this process → not an orphan, its entry already exists and
    ///    a pass is filling it in.
    ///
    /// A discarded recording is never adopted: its marker is in the same directory listing as its
    /// audio, and a marked id is excluded whether or not the audio could be removed yet. See
    /// `DiscardedRecordings`.
    ///
    /// The one case this cannot distinguish is a recording that synced successfully and whose
    /// audio deletion then failed — a failed `unlink`, which is close to unheard of. Re-adopting
    /// it costs a re-transcription and an idempotent re-send on the same `clientId`, so the server
    /// updates the row rather than duplicating the lecture. Being wrong in that direction is the
    /// safe one: the alternative rule that avoids it is "sweep whatever has no entry", which is
    /// what deletes a lecture that has not synced.
    ///
    /// Returns what it adopted, so a caller can say something and a test can assert on it.
    @discardableResult
    public func adoptOrphans(excluding busy: Set<UUID> = []) async -> [UUID] {
        await completeDiscards()
        let queued = Set(await queue.pending().map(\.payload.clientId))
        // One listing, taken after the awaits above, for the audio and the discard markers
        // together. If it fails nothing is known to exist, so nothing is adopted and nothing is
        // removed; the next pass tries again.
        guard let names = recordingNames() else { return [] }
        let candidates = OrphanedRecordings.identify(
            fileNames: names, queued: queued,
            busy: busy.union(inFlight).union(DiscardedRecordings.marked(in: names))
        )

        var adopted: [UUID] = []
        for id in candidates {
            // Listed again for each recording, immediately before its entry is written: the
            // enqueue below suspends, so the listing above is old news for every candidate after
            // the first. A recording discarded or removed in the meantime is not adopted.
            guard let fresh = recordingNames(),
                  !DiscardedRecordings.marked(in: fresh).contains(id),
                  fresh.contains(where: { RecordingFile.clientId(forFileName: $0) == id }),
                  let audio = RecordingFile.existingURL(for: id, in: recordingsDirectory)
            else { continue }
            // The file's creation date, because it is the only record of when the lecture
            // happened that survived: the session that knew `startedAt` died with the process.
            // It is right to within the time it took the recorder to create the file.
            let startedAt = (try? audio.resourceValues(forKeys: [.creationDateKey]).creationDate)
                ?? Date()
            // The plan the student last chose (a folder switched mid-lecture, a name typed), if
            // the recording's process saved one before it died. Without one there is no folder:
            // inventing one would file a lecture somewhere the user did not ask for.
            let stored = plans?.plan(for: id)
            let payload = CapturePayload(
                clientId: id,
                type: adoption.type,
                // The same function that names a recording nobody typed a name for, so an adopted
                // lecture is called what it would have been called had nothing gone wrong —
                // unless a stored plan says what the student called it.
                title: stored?.title ?? adoption.title(startedAt),
                startedAt: startedAt,
                // Unknown until the audio is decoded; filled in from the sample count when the
                // transcript lands. Zero is what "not measured" is spelled as here, and
                // `attachTranscript` is the only thing that reads it that way.
                durationSeconds: 0,
                source: adoption.source,
                transcript: .notYetTranscribed
            )
            do {
                try await queue.enqueueAwaitingTranscription(
                    payload, filing: stored?.filing ?? .unchanged
                )
                plans?.remove(for: id)
                adopted.append(id)
            } catch {
                // A single unwritable entry must not stop the others being adopted. It stays an
                // orphan and the next launch tries again.
                continue
            }
        }
        // A plan an earlier process left for a recording with no audio creates nothing and goes.
        // Checked per plan at the moment of removal, never from the listings above.
        let directory = recordingsDirectory
        plans?.prune(whereAudioIsConfirmedAbsent: { id in
            RecordingFile.possibleURLs(for: id, in: directory)
                .allSatisfy(ConfirmedAbsence.isConfirmed(of:))
        })
        return adopted
    }

    /// The recordings directory as it is now, or nil when it cannot be listed.
    private func recordingNames() -> [String]? {
        try? FileManager.default.contentsOfDirectory(atPath: recordingsDirectory.path)
    }

    // MARK: - Discards

    /// Throw away a recording that is in the outbox: its entry, its audio and its stored plan.
    ///
    /// The marker first. Removing the entry and then the audio left a window (the app killed
    /// between the two, or an audio file that would not go) in which the audio had no entry, and
    /// the next adoption brought the discarded recording back. With the marker written first,
    /// every later step can fail or be interrupted and `completeDiscards` finishes the job.
    ///
    /// Throws when the marker cannot be written, and then nothing has been removed: the recording
    /// is still in the outbox, exactly as it was.
    public func discardWaiting(_ clientId: UUID) async throws {
        guard let discards else {
            await queue.remove(clientId)
            RecordingFile.removeAll(for: clientId, in: recordingsDirectory)
            return
        }
        try discards.mark(clientId)
        await complete(clientId, with: discards)
    }

    /// Finish every discard that was written down and not completed: the app was killed part-way,
    /// or the audio could not be removed at the time.
    ///
    /// Run before adoption and before the outbox is drained, so a recording whose discard was
    /// committed is neither adopted nor sent.
    public func completeDiscards() async {
        guard let discards, let names = recordingNames() else { return }
        for id in DiscardedRecordings.marked(in: names) {
            await complete(id, with: discards)
        }
    }

    /// One discard, in the order that keeps the marker until nothing is left to come back: the
    /// outbox entry, then the audio, then (inside `finish`) the marker.
    private func complete(_ id: UUID, with discards: DiscardedRecordings) async {
        await queue.remove(id)
        plans?.remove(for: id)
        // The queue does not report a failed removal, so look. While an entry is still there the
        // marker and the audio stay, and the next pass tries again.
        let stillQueued = await queue.pending().contains { $0.payload.clientId == id }
        guard !stillQueued else { return }
        discards.finish(id)
    }
}

/// Which files in the recordings directory belong to no capture the app knows about.
///
/// Pure, and separated from the actor above for one reason: this is the rule that decides whether
/// a lecture currently being recorded gets enqueued out from under the recorder, and that rule
/// deserves a test that does not need a filesystem, a model or a microphone.
public enum OrphanedRecordings {

    /// - Parameters:
    ///   - fileNames: the contents of the recordings directory, names only.
    ///   - queued: every `clientId` that already has an outbox entry, of any kind.
    ///   - busy: ids that must be left alone — anything live or being transcribed in this process.
    /// - Returns: the orphans, in a deterministic order. Directory enumeration order is not.
    public static func identify(
        fileNames: [String], queued: Set<UUID>, busy: Set<UUID>
    ) -> [UUID] {
        var seen: Set<UUID> = []
        var found: [UUID] = []
        for name in fileNames.sorted() {
            // Not a recording this app wrote — a sidecar, a `.DS_Store`, a partial download.
            guard let id = RecordingFile.clientId(forFileName: name) else { continue }
            guard !queued.contains(id), !busy.contains(id) else { continue }
            // A phone updated from the `.m4a` build can hold both extensions for one recording.
            // That is one lecture, so it is adopted once.
            guard seen.insert(id).inserted else { continue }
            found.append(id)
        }
        return found
    }
}
