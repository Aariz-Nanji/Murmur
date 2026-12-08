import XCTest
@testable import MurmurKit

// MARK: - Doubles

/// Transcribes a chunk to "c<N>", where N is read out of the samples themselves — so the text of a
/// chunk does not depend on how many calls came before it, and a resumed pass produces exactly what
/// an uninterrupted one would. Records which chunks it was asked for, so a test can assert that a
/// resume did not redo finished work. Can be told to hang on one chunk until cancelled, which is
/// what an expiration in the middle of a chunk looks like from the inside.
private actor ScriptedTranscriber: Transcriber {
    nonisolated var engine: TranscriptionEngine { .stub }

    private(set) var transcribed: [Int] = []
    private(set) var hanging: Int?
    private var hangOn: Int?

    init(hangOn: Int? = nil) { self.hangOn = hangOn }

    func stopHanging() { hangOn = nil }

    func prepare() async throws {}
    func warmUp() async {}
    func isReady() async -> Bool { true }
    func shutdown() async {}

    func transcribe(_ samples: [Float]) async throws -> TranscriptionResult {
        let chunk = Int(samples.first ?? -1)
        // Hangs until released or cancelled. `Task.sleep` throws `CancellationError` on cancel.
        while chunk == hangOn {
            hanging = chunk
            try await Task.sleep(for: .milliseconds(2))
        }
        transcribed.append(chunk)
        return TranscriptionResult(
            text: "c\(chunk)", duration: 1, processingTime: 0, engine: .stub
        )
    }
}

/// The real `ChunkedTranscriber`, one-second chunks, over audio whose every sample in chunk N is N.
private struct ChunkedPipeline: TranscriptionPipeline {
    let transcriber: ScriptedTranscriber
    let chunks: Int
    let prepareFails: Bool

    init(_ transcriber: ScriptedTranscriber, chunks: Int = 5, prepareFails: Bool = false) {
        self.transcriber = transcriber
        self.chunks = chunks
        self.prepareFails = prepareFails
    }

    private var chunked: ChunkedTranscriber { ChunkedTranscriber(transcriber: transcriber, chunkSeconds: 1) }

    func prepare() async throws {
        if prepareFails { throw TranscriptionError.engineFailed("the request timed out") }
    }

    func decode(_ audio: URL) throws -> [Float] {
        let perChunk = Int(AudioFormat.sampleRate)
        return (0..<chunks).flatMap { [Float](repeating: Float($0), count: perChunk) }
    }

    func transcribe(
        _ samples: [Float], progress: @escaping @Sendable (Double) -> Void
    ) async throws -> TranscriptPayload {
        try await chunked.transcribe(samples, progress: progress)
    }

    func transcribe(
        _ samples: [Float], context: TranscriptionPassContext
    ) async throws -> TranscriptPayload {
        try await chunked.transcribe(samples, context: context)
    }

    func finishedPass() async {}
}

private enum HostRefusal: Error { case unavailable }

/// A host that accepts or refuses, and remembers what the outbox looked like at the moment it was
/// asked — which is how "the entry is durable before submit" is checked directly.
private actor FakeHost: ContinuedTranscriptionHost {
    private let refuses: Bool
    private let queue: SyncQueue
    private(set) var requests: [TranscriptionTaskRequest] = []
    private(set) var awaitingAtSubmit: [[UUID]] = []

    init(refuses: Bool, queue: SyncQueue) {
        self.refuses = refuses
        self.queue = queue
    }

    func submit(_ request: TranscriptionTaskRequest) async throws {
        awaitingAtSubmit.append(await queue.awaitingTranscription().map(\.payload.clientId))
        requests.append(request)
        if refuses { throw HostRefusal.unavailable }
    }
}

private actor OfflineClient: CaptureSyncing {
    private(set) var attempts = 0
    func sync(_ payload: CapturePayload) async throws -> SyncOutcome {
        attempts += 1
        throw APIError.transport("The Internet connection appears to be offline.")
    }
    func updateCapture(id: String, _ update: CaptureUpdate) async throws -> CaptureEdited {
        throw APIError.transport("The Internet connection appears to be offline.")
    }
}

private final class RecordingProtector: FileProtecting, @unchecked Sendable {
    private let lock = NSLock()
    private var applied: [(String, DataProtectionClass)] = []

    func protect(_ url: URL, as protection: DataProtectionClass) {
        lock.lock(); defer { lock.unlock() }
        applied.append((url.lastPathComponent, protection))
    }

    func classes(forNamesContaining fragment: String) -> [DataProtectionClass] {
        lock.lock(); defer { lock.unlock() }
        return applied.filter { $0.0.contains(fragment) }.map(\.1)
    }

    var all: [DataProtectionClass] {
        lock.lock(); defer { lock.unlock() }
        return applied.map(\.1)
    }
}

/// Transcription that keeps going with the phone locked, and that loses nothing when it cannot.
///
/// Three layers, each tested on its own terms: the chunk checkpoint and its resume cursor; the
/// finisher's ordering (durable write → background submission → inline fallback) and its loop; and
/// the policies that decide what resumes by itself and what the Lock Screen says.
final class LockedTranscriptionTests: XCTestCase {

    private var root: URL!
    private var queueDirectory: URL!
    private var audioDirectory: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("murmur-locked-\(UUID().uuidString)")
        queueDirectory = root.appendingPathComponent("SyncQueue")
        audioDirectory = root.appendingPathComponent("Recordings")
        try FileManager.default.createDirectory(at: queueDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private func makeQueue(
        client: any CaptureSyncing = OfflineClient(), protector: any FileProtecting = RecordingProtector()
    ) -> SyncQueue {
        SyncQueue(directory: queueDirectory, client: client, activity: SyncActivity(), protector: protector)
    }

    @discardableResult
    private func writeAudio(for id: UUID) throws -> URL {
        let url = audioDirectory.appendingPathComponent(RecordingFile.name(for: id))
        try Data("audio".utf8).write(to: url)
        return url
    }

    private func payload(
        _ id: UUID = UUID(), title: String = "Thermodynamics", startedAt: TimeInterval = 1_000
    ) -> CapturePayload {
        CapturePayload(
            clientId: id, type: .lecture, title: title,
            startedAt: Date(timeIntervalSince1970: startedAt), durationSeconds: 5,
            transcript: .notYetTranscribed
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 5, _ condition: @escaping () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out waiting")
    }

    private func entry(_ queue: SyncQueue, _ id: UUID) async -> QueuedCapture? {
        await queue.pending().first { $0.payload.clientId == id }
    }

    /// Start a run over everything, hang it on `chunk`, then stop it with `reason` the way the app
    /// does: say why, then cancel.
    private func interruptedRun(
        queue: SyncQueue, id: UUID, at chunk: Int, reason: TranscriptionFailureReason
    ) async throws -> (CaptureFinisher, ScriptedTranscriber) {
        let transcriber = ScriptedTranscriber(hangOn: chunk)
        let finisher = CaptureFinisher(
            queue: queue, pipeline: ChunkedPipeline(transcriber), recordingsDirectory: audioDirectory
        )
        let run = Task { try await finisher.resumeUnfinished(progress: { _, _ in }) }
        try await waitUntil { await transcriber.hanging == chunk }
        finisher.stopSignal.request(reason)
        run.cancel()
        _ = await run.result
        await transcriber.stopHanging()
        return (finisher, transcriber)
    }

    // MARK: - The checkpoint

    func testTheCursorOnlyAdvancesInOrder() {
        var checkpoint = TranscriptCheckpoint(
            clientId: UUID(), engine: "stub", chunkSeconds: 30, sampleCount: 10, chunkCount: 3
        )
        checkpoint.complete(chunk: 1, segment: nil)
        XCTAssertEqual(checkpoint.nextChunk, 0, "a chunk out of order must not move the cursor")
        checkpoint.complete(chunk: 0, segment: TranscriptSegment(text: "a", startMs: 0, endMs: 1))
        checkpoint.skip(chunk: 1)
        XCTAssertEqual(checkpoint.nextChunk, 2)
        XCTAssertEqual(checkpoint.skippedChunks, [1])
        XCTAssertEqual(checkpoint.fraction, 2.0 / 3.0, accuracy: 0.0001)
        XCTAssertFalse(checkpoint.isComplete)
    }

    func testACheckpointForOtherAudioIsNotCompatible() {
        let id = UUID()
        let checkpoint = TranscriptCheckpoint(
            clientId: id, engine: "stub", chunkSeconds: 30, sampleCount: 100, chunkCount: 4
        )
        XCTAssertTrue(checkpoint.isCompatible(clientId: id, engine: "stub", chunkSeconds: 30, sampleCount: 100, chunkCount: 4))
        XCTAssertFalse(checkpoint.isCompatible(clientId: id, engine: "stub", chunkSeconds: 30, sampleCount: 101, chunkCount: 4))
        XCTAssertFalse(checkpoint.isCompatible(clientId: id, engine: "whisperkit", chunkSeconds: 30, sampleCount: 100, chunkCount: 4))
        XCTAssertFalse(checkpoint.isCompatible(clientId: UUID(), engine: "stub", chunkSeconds: 30, sampleCount: 100, chunkCount: 4))
    }

    /// The resume cursor at the chunker level: chunks before it are not transcribed again, and the
    /// result is the same transcript an uninterrupted pass produces.
    func testAResumedPassSkipsFinishedChunksAndProducesTheSameTranscript() async throws {
        let id = UUID()
        let pipeline = ChunkedPipeline(ScriptedTranscriber(), chunks: 5)
        let samples = try pipeline.decode(URL(fileURLWithPath: "/dev/null"))

        let whole = try await ChunkedTranscriber(transcriber: ScriptedTranscriber(), chunkSeconds: 1)
            .transcribe(samples, context: TranscriptionPassContext(clientId: id))

        // A pass that got through chunks 0–2, as its last checkpoint says.
        let saved = CheckpointBox()
        let first = ScriptedTranscriber(hangOn: 3)
        let interrupted = Task {
            try await ChunkedTranscriber(transcriber: first, chunkSeconds: 1).transcribe(
                samples, context: TranscriptionPassContext(clientId: id, checkpoint: { await saved.set($0) })
            )
        }
        try await waitUntil { await first.hanging == 3 }
        interrupted.cancel()
        _ = await interrupted.result
        let checkpointRead = await saved.value
        let checkpoint = try XCTUnwrap(checkpointRead)
        XCTAssertEqual(checkpoint.nextChunk, 3, "the chunk in flight is not counted as done")

        let second = ScriptedTranscriber()
        var fractions: [Double] = []
        let progress = FractionBox()
        let resumed = try await ChunkedTranscriber(transcriber: second, chunkSeconds: 1).transcribe(
            samples,
            context: TranscriptionPassContext(
                clientId: id, resumingFrom: checkpoint, progress: { f in Task { await progress.add(f) } }
            )
        )
        let transcribedOnResume = await second.transcribed
        XCTAssertEqual(transcribedOnResume, [3, 4], "finished chunks must not be transcribed twice")
        XCTAssertEqual(resumed, whole)
        try await waitUntil { await progress.values.count == 3 }
        fractions = await progress.values.sorted()
        XCTAssertEqual(fractions.first ?? 0, 0.6, accuracy: 0.0001, "the bar starts where it stopped")
    }

    func testAnIncompatibleCheckpointStartsFromZero() async throws {
        let id = UUID()
        let pipeline = ChunkedPipeline(ScriptedTranscriber(), chunks: 3)
        let samples = try pipeline.decode(URL(fileURLWithPath: "/dev/null"))
        var stale = TranscriptCheckpoint(
            clientId: id, engine: "stub", chunkSeconds: 1, sampleCount: samples.count + 1, chunkCount: 3
        )
        stale.complete(chunk: 0, segment: TranscriptSegment(text: "wrong", startMs: 0, endMs: 1))

        let transcriber = ScriptedTranscriber()
        let result = try await ChunkedTranscriber(transcriber: transcriber, chunkSeconds: 1).transcribe(
            samples, context: TranscriptionPassContext(clientId: id, resumingFrom: stale)
        )
        let calls = await transcriber.transcribed
        XCTAssertEqual(calls, [0, 1, 2])
        XCTAssertFalse(result.fullText.contains("wrong"))
    }

    // MARK: - Chunk done, crash, resume

    /// The whole state machine through the finisher: chunks are checkpointed beside the outbox
    /// entry as they finish; the process "dies" (a new finisher over the same directories, as a
    /// relaunch would build); the resume skips what was done and completes; the checkpoint goes.
    func testAKilledPassResumesFromItsCheckpointOnTheNextLaunch() async throws {
        let queue = makeQueue()
        let id = UUID()
        try writeAudio(for: id)
        try await queue.enqueueAwaitingTranscription(payload(id))

        // Cancelled with no reason given: what a kill looks like to the code that survives it is
        // simply that nothing more happened after the last checkpoint.
        _ = try await interruptedRun(queue: queue, id: id, at: 3, reason: .interrupted)
        let checkpointRead = await queue.checkpoint(for: id)
        let checkpoint = try XCTUnwrap(checkpointRead)
        XCTAssertEqual(checkpoint.nextChunk, 3)
        XCTAssertEqual(checkpoint.segments.map(\.text), ["c0", "c1", "c2"])

        // "Next launch": a fresh queue and finisher over the same files.
        let relaunchedQueue = makeQueue()
        let transcriber = ScriptedTranscriber()
        let relaunched = CaptureFinisher(
            queue: relaunchedQueue, pipeline: ChunkedPipeline(transcriber),
            recordingsDirectory: audioDirectory
        )
        try await relaunched.resumeUnfinished(progress: { _, _ in })

        let calls = await transcriber.transcribed
        XCTAssertEqual(calls, [3, 4], "the resume must skip the three chunks already done")
        let doneRead = await entry(relaunchedQueue, id)
        let done = try XCTUnwrap(doneRead)
        XCTAssertFalse(done.needsTranscription)
        XCTAssertEqual(done.payload.transcript.fullText, "c0 c1 c2 c3 c4")
        let leftover = await relaunchedQueue.checkpoint(for: id)
        XCTAssertNil(leftover, "a finished transcript has no use for its checkpoint")
    }

    // MARK: - Expiration and user cancel

    /// iOS takes the background time back in the middle of a chunk: the chunk in flight is lost,
    /// nothing before it is, and the entry reads as paused — it resumes without a tap.
    func testExpirationMidChunkKeepsEveryFinishedChunkAndResumesByItself() async throws {
        let queue = makeQueue()
        let id = UUID()
        try writeAudio(for: id)
        try await queue.enqueueAwaitingTranscription(payload(id))

        _ = try await interruptedRun(queue: queue, id: id, at: 2, reason: .interrupted)

        let pausedRead = await entry(queue, id)

        let paused = try XCTUnwrap(pausedRead)
        XCTAssertTrue(paused.needsTranscription, "an interrupted recording still owes a transcript")
        XCTAssertEqual(paused.transcriptionFailure, .interrupted)
        XCTAssertEqual(WaitingSectionText.status(for: paused).needsAttention, false)
        XCTAssertTrue(TranscriptionResumePolicy.resumesAutomatically(paused))
        let checkpoint = await queue.checkpoint(for: id)
        XCTAssertEqual(checkpoint?.nextChunk, 2)
        XCTAssertEqual(
            AfterStopPhase.of(entry: paused, isTranscribing: false, notesSettled: nil), .paused
        )
    }

    /// The user taps Stop in the system UI. The row must say "Transcribing did not finish" and
    /// offer "Finish transcribing", and nothing may resume it behind their back — but the work done
    /// is kept, so the tap they eventually make does not start again from zero.
    func testStoppingFromTheSystemUIAsksForFinishTranscribingAndKeepsTheWork() async throws {
        let queue = makeQueue()
        let id = UUID()
        try writeAudio(for: id)
        try await queue.enqueueAwaitingTranscription(payload(id))

        _ = try await interruptedRun(queue: queue, id: id, at: 4, reason: .transcriptionFailed)

        let stoppedRead = await entry(queue, id)

        let stopped = try XCTUnwrap(stoppedRead)
        XCTAssertEqual(stopped.transcriptionFailure, .transcriptionFailed)
        XCTAssertEqual(WaitingSectionText.status(for: stopped).label, "Transcribing did not finish")
        XCTAssertEqual(
            WaitingSectionText.action([stopped], isSpeechModelReady: true), .finishTranscribing
        )
        XCTAssertEqual(WaitingSectionText.Action.finishTranscribing.title, "Finish transcribing")
        XCTAssertFalse(TranscriptionResumePolicy.resumesAutomatically(stopped))
        XCTAssertTrue(TranscriptionResumePolicy.automatic([stopped], isSpeechModelReady: true).isEmpty)
        XCTAssertEqual(
            AfterStopPhase.of(entry: stopped, isTranscribing: false, notesSettled: nil), .didNotFinish
        )

        // "Finish transcribing": the same resume, picking up at chunk 4.
        let transcriber = ScriptedTranscriber()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: ChunkedPipeline(transcriber), recordingsDirectory: audioDirectory
        )
        try await finisher.resumeUnfinished(progress: { _, _ in })
        let calls = await transcriber.transcribed
        XCTAssertEqual(calls, [4])
        let finished = await entry(queue, id)
        XCTAssertEqual(finished?.needsTranscription, false)
    }

    /// A cancellation nobody gave a reason for is a failure, as it always was — the Mac, which has
    /// no system UI and never sets a reason, keeps its old behaviour.
    func testACancellationWithNoReasonIsStillReadAsDidNotFinish() async throws {
        let queue = makeQueue()
        let id = UUID()
        try writeAudio(for: id)
        try await queue.enqueueAwaitingTranscription(payload(id))
        let transcriber = ScriptedTranscriber(hangOn: 1)
        let finisher = CaptureFinisher(
            queue: queue, pipeline: ChunkedPipeline(transcriber), recordingsDirectory: audioDirectory
        )
        let run = Task { try await finisher.resumeUnfinished(progress: { _, _ in }) }
        try await waitUntil { await transcriber.hanging == 1 }
        run.cancel()
        _ = await run.result
        let stopped = await entry(queue, id)
        XCTAssertEqual(stopped?.transcriptionFailure, .transcriptionFailed)
    }

    /// The reason given first is the one that sticks: an expiration arriving after a pre-emption
    /// must not turn a pause into a failure.
    func testTheFirstStopReasonWins() {
        let signal = TranscriptionStopSignal()
        signal.request(.interrupted)
        signal.request(.transcriptionFailed)
        XCTAssertEqual(signal.consume(), .interrupted)
        XCTAssertNil(signal.consume())
    }

    // MARK: - A new recording pre-empts

    /// The Action Button starts a lecture while the last one is transcribing. The pass stops at
    /// once (the app cancels it with `.interrupted`), the work is kept, and the next Stop's run
    /// finishes both — the interrupted one first, because it is older.
    func testANewRecordingPreemptsTranscriptionAndBothFinishAfterwards() async throws {
        let queue = makeQueue()
        let older = UUID()
        try writeAudio(for: older)
        try await queue.enqueueAwaitingTranscription(payload(older, startedAt: 1_000))
        _ = try await interruptedRun(queue: queue, id: older, at: 2, reason: .interrupted)

        // The new lecture stops; there is no host (or it refused), so the next run is a resume.
        let newer = UUID()
        try writeAudio(for: newer)
        try await queue.enqueueAwaitingTranscription(payload(newer, title: "Optics", startedAt: 9_000))

        let transcriber = ScriptedTranscriber()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: ChunkedPipeline(transcriber), recordingsDirectory: audioDirectory
        )
        let statuses = StatusBox()
        try await finisher.resumeUnfinished(
            progress: { _, _ in }, status: { s in Task { await statuses.add(s) } }
        )

        let calls = await transcriber.transcribed
        XCTAssertEqual(calls, [2, 3, 4, 0, 1, 2, 3, 4], "older first, from its checkpoint; then the new one")
        let waiting = await queue.awaitingTranscription()
        XCTAssertTrue(waiting.isEmpty)
        try await waitUntil { await statuses.values.contains { $0.clientId == newer } }
        let titles = await statuses.values.map(\.title)
        XCTAssertTrue(titles.contains("Optics"))
    }

    /// The pacing rule: a live recording holds transcription entirely; heat backs off.
    func testPacingGivesWayToARecordingAndToHeat() {
        XCTAssertEqual(TranscriptionPacing.decide(DeviceConditions()), .proceed)
        XCTAssertEqual(
            TranscriptionPacing.decide(DeviceConditions(isRecording: true)),
            .hold(seconds: TranscriptionPacing.recordingRecheckSeconds)
        )
        XCTAssertEqual(
            TranscriptionPacing.decide(DeviceConditions(thermal: .critical)),
            .hold(seconds: TranscriptionPacing.criticalRecheckSeconds)
        )
        XCTAssertEqual(
            TranscriptionPacing.decide(DeviceConditions(thermal: .serious)),
            .rest(seconds: TranscriptionPacing.seriousRestSeconds)
        )
        XCTAssertEqual(
            TranscriptionPacing.decide(DeviceConditions(isLowPowerMode: true)),
            .rest(seconds: TranscriptionPacing.lowPowerRestSeconds)
        )
        XCTAssertEqual(TranscriptionPacing.decide(DeviceConditions(thermal: .fair)), .proceed)
    }

    /// Held while hot, released when it cools — then the chunk goes ahead.
    func testAHoldWaitsUntilConditionsClear() async throws {
        let readings = ConditionsScript([
            DeviceConditions(thermal: .critical),
            DeviceConditions(isRecording: true),
            DeviceConditions(),
        ])
        let sleeps = FractionBox()
        try await TranscriptionPacing.awaitClearance(
            conditions: { await readings.next() },
            sleep: { await sleeps.add($0) }
        )
        let slept = await sleeps.values
        XCTAssertEqual(slept, [TranscriptionPacing.criticalRecheckSeconds, TranscriptionPacing.recordingRecheckSeconds])
    }

    func testAHoldDoesNotOutliveACancelledPass() async throws {
        let wait = Task {
            try await TranscriptionPacing.awaitClearance(conditions: { DeviceConditions(isRecording: true) })
        }
        wait.cancel()
        let result = await wait.result
        XCTAssertThrowsError(try result.get())
    }

    // MARK: - Offline

    /// No network: transcription needs none, so the transcript lands; the upload then waits in the
    /// outbox, and retrying it re-sends rather than re-transcribing.
    func testOfflineTheTranscriptLandsAndTheOutboxHoldsTheUpload() async throws {
        let client = OfflineClient()
        let queue = makeQueue(client: client)
        let id = UUID()
        let audio = try writeAudio(for: id)
        let transcriber = ScriptedTranscriber()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: ChunkedPipeline(transcriber), recordingsDirectory: audioDirectory
        )

        let route = try await finisher.finish(payload(id), filing: .unchanged, audio: audio, progress: { _ in })
        XCTAssertEqual(route, .transcribedInline)

        let report = await queue.drain()
        XCTAssertEqual(report.synced, 0)
        let heldRead = await entry(queue, id)
        let held = try XCTUnwrap(heldRead)
        XCTAssertFalse(held.needsTranscription)
        XCTAssertEqual(held.payload.transcript.fullText, "c0 c1 c2 c3 c4")
        XCTAssertEqual(AfterStopPhase.of(entry: held, isTranscribing: false, notesSettled: nil), .waitingToUpload)

        try await finisher.resumeUnfinished(progress: { _, _ in })
        let calls = await transcriber.transcribed
        XCTAssertEqual(calls.count, 5, "waiting to upload is not a reason to transcribe again")
    }

    // MARK: - File protection

    /// Every file a locked pass touches must be readable while locked.
    func testEveryFileLockedTranscriptionTouchesIsReadableWhileLocked() {
        for kind in MurmurFileKind.allCases {
            XCTAssertEqual(kind.requiredProtection, .completeUntilFirstUserAuthentication, "\(kind)")
        }
    }

    func testOutboxEntriesAndCheckpointsAreWrittenInTheLockedReadableClass() async throws {
        let protector = RecordingProtector()
        let queue = makeQueue(protector: protector)
        let id = UUID()
        try writeAudio(for: id)
        try await queue.enqueueAwaitingTranscription(payload(id))
        _ = try await interruptedRun(queue: queue, id: id, at: 1, reason: .interrupted)

        XCTAssertFalse(protector.all.isEmpty)
        XCTAssertFalse(protector.all.contains(.complete))
        XCTAssertTrue(protector.classes(forNamesContaining: "SyncQueue").allSatisfy { $0 == .completeUntilFirstUserAuthentication })
        XCTAssertFalse(protector.classes(forNamesContaining: "Checkpoints").isEmpty, "the directory, so new files inherit")
        // The temporary files are protected before the bytes go in, then renamed into place.
        XCTAssertFalse(protector.classes(forNamesContaining: ".tmp").isEmpty)
        XCTAssertTrue(protector.classes(forNamesContaining: ".tmp").allSatisfy { $0 == .completeUntilFirstUserAuthentication })
    }

    func testADurableWriteReplacesTheFileAndLeavesNoTemporaryBehind() throws {
        let url = root.appendingPathComponent("entry.json")
        try DurableFile.write(Data("one".utf8), to: url, protection: .completeUntilFirstUserAuthentication)
        try DurableFile.write(Data("two".utf8), to: url, protection: .completeUntilFirstUserAuthentication)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "two")
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertFalse(names.contains(where: DurableFile.isTemporary), "\(names)")
    }

    // MARK: - Discard

    /// Discarding a waiting recording takes its partial transcript with it, and a pass that
    /// finishes a chunk afterwards cannot write one back.
    func testDiscardingARecordingDeletesItsCheckpointAndARacingPassCannotRecreateIt() async throws {
        let queue = makeQueue()
        let id = UUID()
        try writeAudio(for: id)
        try await queue.enqueueAwaitingTranscription(payload(id))
        _ = try await interruptedRun(queue: queue, id: id, at: 2, reason: .interrupted)
        let before = await queue.checkpoint(for: id)
        XCTAssertNotNil(before)

        await queue.remove(id)
        let after = await queue.checkpoint(for: id)
        XCTAssertNil(after)
        let stale = try XCTUnwrap(before)
        let saved = await queue.saveCheckpoint(stale)
        XCTAssertFalse(saved)
        let recreated = await queue.checkpoint(for: id)
        XCTAssertNil(recreated)
    }

    // MARK: - The spec's list: Stop submits, failure falls back

    /// Spec test 1: **the durable write precedes submission.** The host sees the entry already in
    /// the outbox when it is asked; a host that throws leaves it there.
    func testTheOutboxEntryIsWrittenBeforeTheHostIsAsked() async throws {
        let queue = makeQueue()
        let host = FakeHost(refuses: true, queue: queue)
        let id = UUID()
        let audio = try writeAudio(for: id)
        let finisher = CaptureFinisher(
            queue: queue, pipeline: ChunkedPipeline(ScriptedTranscriber(), prepareFails: true),
            recordingsDirectory: audioDirectory, host: host
        )

        _ = try? await finisher.finish(payload(id), filing: .unchanged, audio: audio, progress: { _ in })

        let seen = await host.awaitingAtSubmit
        XCTAssertEqual(seen, [[id]], "the entry must be durable before submission is attempted")
        // Spec test 3: both routes failing is still not a lost lecture.
        let waitingRead = await entry(queue, id)
        let waiting = try XCTUnwrap(waitingRead)
        XCTAssertTrue(waiting.needsTranscription)
        XCTAssertEqual(waiting.transcriptionFailure, .speechModelUnavailable)
    }

    /// Spec test 2 and success criterion 5: a host that always refuses gives today's behaviour.
    func testARefusingHostFallsBackToTranscribingInline() async throws {
        let queue = makeQueue()
        let host = FakeHost(refuses: true, queue: queue)
        let id = UUID()
        let audio = try writeAudio(for: id)
        let finisher = CaptureFinisher(
            queue: queue, pipeline: ChunkedPipeline(ScriptedTranscriber()),
            recordingsDirectory: audioDirectory, host: host
        )
        let route = try await finisher.finish(payload(id), filing: .unchanged, audio: audio, progress: { _ in })
        XCTAssertEqual(route, .transcribedInline)
        let done = await entry(queue, id)
        XCTAssertEqual(done?.needsTranscription, false)
    }

    /// Spec test 4: one submission per Stop, and none while a run is in flight or about to start.
    func testOneSubmissionPerStopAndNoneWhileARunIsPending() async throws {
        let queue = makeQueue()
        let host = FakeHost(refuses: false, queue: queue)
        let finisher = CaptureFinisher(
            queue: queue, pipeline: ChunkedPipeline(ScriptedTranscriber()),
            recordingsDirectory: audioDirectory, host: host
        )
        let first = UUID(), second = UUID()
        let firstAudio = try writeAudio(for: first)
        let secondAudio = try writeAudio(for: second)

        let route1 = try await finisher.finish(payload(first), filing: .unchanged, audio: firstAudio, progress: { _ in })
        let route2 = try await finisher.finish(payload(second), filing: .unchanged, audio: secondAudio, progress: { _ in })
        XCTAssertEqual(route1, .submitted)
        XCTAssertEqual(route2, .joinedRunningPass)
        let requests = await host.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.subtitle, "Transcribing")

        // The task's body: one run clears both.
        try await finisher.resumeUnfinished(progress: { _, _ in })
        let left = await queue.awaitingTranscription()
        XCTAssertTrue(left.isEmpty)
        let busy = await finisher.isBusy
        XCTAssertFalse(busy)
    }

    /// Spec test 5: a recording enqueued while the loop is mid-run is transcribed by that run —
    /// no second submission, and no tap needed afterwards.
    func testARecordingStoppedDuringARunIsPickedUpByThatRun() async throws {
        let queue = makeQueue()
        let first = UUID()
        try writeAudio(for: first)
        try await queue.enqueueAwaitingTranscription(payload(first))
        let transcriber = ScriptedTranscriber(hangOn: 1)
        let host = FakeHost(refuses: false, queue: queue)
        let finisher = CaptureFinisher(
            queue: queue, pipeline: ChunkedPipeline(transcriber), recordingsDirectory: audioDirectory,
            host: host
        )
        let run = Task { try await finisher.resumeUnfinished(progress: { _, _ in }) }
        try await waitUntil { await transcriber.hanging == 1 }

        let second = UUID()
        let audio = try writeAudio(for: second)
        let route = try await finisher.finish(
            payload(second, startedAt: 5_000), filing: .unchanged, audio: audio, progress: { _ in }
        )
        XCTAssertEqual(route, .joinedRunningPass)
        let requests = await host.requests
        XCTAssertTrue(requests.isEmpty, "no submission while a run is going")

        await transcriber.stopHanging()
        try await run.value

        let calls = await transcriber.transcribed
        XCTAssertEqual(calls, [0, 1, 2, 3, 4, 0, 1, 2, 3, 4])
        let left = await queue.awaitingTranscription()
        XCTAssertTrue(left.isEmpty, "the same run must have reached the recording stopped during it")
    }

    /// Spec test 6: the loop terminates when everything left is parked, rather than re-running a
    /// failure it just produced.
    func testTheLoopTerminatesWhenEverythingLeftHasFailed() async throws {
        let queue = makeQueue()
        let id = UUID()
        try writeAudio(for: id)
        try await queue.enqueueAwaitingTranscription(payload(id))
        let finisher = CaptureFinisher(
            queue: queue, pipeline: ChunkedPipeline(ScriptedTranscriber(), prepareFails: true),
            recordingsDirectory: audioDirectory
        )
        do {
            try await finisher.resumeUnfinished(progress: { _, _ in })
            XCTFail("a model that will not load must surface")
        } catch {}
        let still = await queue.awaitingTranscription()
        XCTAssertEqual(still.count, 1, "parked, present, retryable — and the loop came back")
    }

    // MARK: - What the system UI shows

    /// Spec tests 8 and 10.
    func testTheTaskIsNamedForTheLectureAndCountsPosition() {
        let named = QueuedCapture(payload: payload(title: "Thermodynamics 3"), needsTranscription: true)
        let untitled = QueuedCapture(payload: payload(title: "  "), needsTranscription: true)
        XCTAssertEqual(TranscriptionTaskPresentation.title(for: named), "Thermodynamics 3")
        XCTAssertFalse(TranscriptionTaskPresentation.title(for: untitled).isEmpty)
        XCTAssertEqual(TranscriptionTaskPresentation.subtitle(position: 1, of: 3), "Transcribing · 1 of 3")
        XCTAssertEqual(TranscriptionTaskPresentation.subtitle(position: 1, of: 1), "Transcribing")
    }

    /// Spec test 9: 1000 units a recording; the current one counts by its fraction.
    func testProgressUnits() {
        let status = TranscriptionRunStatus(clientId: UUID(), title: "x", position: 2, total: 3, fraction: 0.5)
        XCTAssertEqual(status.totalUnitCount, 3_000)
        XCTAssertEqual(status.completedUnitCount, 1_500)
        XCTAssertEqual(status.subtitle, "Transcribing · 2 of 3")
    }

    // MARK: - What resumes by itself

    func testOnlyUnchosenInterruptionsResumeAutomaticallyAndNeverWithoutTheModel() {
        func item(_ reason: TranscriptionFailureReason?, at time: TimeInterval) -> QueuedCapture {
            QueuedCapture(payload: payload(startedAt: time), needsTranscription: true, transcriptionFailure: reason)
        }
        let killed = item(nil, at: 3)
        let paused = item(.interrupted, at: 1)
        let stoppedByUser = item(.transcriptionFailed, at: 2)
        let noModel = item(.speechModelUnavailable, at: 4)
        let transcribed = QueuedCapture(payload: payload(), needsTranscription: false)
        let all = [killed, paused, stoppedByUser, noModel, transcribed]

        XCTAssertEqual(
            TranscriptionResumePolicy.automatic(all, isSpeechModelReady: true).map(\.payload.clientId),
            [paused.payload.clientId, killed.payload.clientId], "oldest first"
        )
        XCTAssertTrue(
            TranscriptionResumePolicy.automatic(all, isSpeechModelReady: false).isEmpty,
            "an automatic resume must never be the thing that starts a 600 MB download"
        )
    }

    // MARK: - Asking for background time after it has run out

    /// iOS ends an app that begins a background task after its expiration handlers have fired:
    /// the new task's handler is never called, so nothing ends it inside the grace period. Seen in
    /// the simulator on 2026-12-08 — the note-queue nudge after a paused pass got the app
    /// terminated five seconds later (`0x2182BAD2`).
    func testNoNewBackgroundWorkIsBegunOnceBackgroundTimeHasRunOut() {
        XCTAssertFalse(
            BackgroundTimePolicy.mayBeginWork(isInBackground: true, secondsRemaining: 3.9),
            "the expiration handlers have fired; a task begun now is never told to end"
        )
        XCTAssertFalse(BackgroundTimePolicy.mayBeginWork(isInBackground: true, secondsRemaining: 0))
    }

    func testBackgroundWorkIsStillBegunWhileThereIsTimeForIt() {
        XCTAssertTrue(BackgroundTimePolicy.mayBeginWork(isInBackground: true, secondsRemaining: 28))
        XCTAssertTrue(
            BackgroundTimePolicy.mayBeginWork(isInBackground: false, secondsRemaining: 0),
            "in the foreground the remaining time does not apply"
        )
        XCTAssertTrue(BackgroundTimePolicy.mayBeginWork(
            isInBackground: false, secondsRemaining: .greatestFiniteMagnitude
        ))
    }

    // MARK: - The Live Activity after Stop

    func testTheLiveActivityWordsFollowTheDesign() {
        XCTAssertEqual(AfterStopPhase.transcribing.words, "Saved · Transcribing on this iPhone")
        XCTAssertEqual(AfterStopPhase.writingNotes.words, "Writing notes")
        XCTAssertEqual(AfterStopPhase.notesReady.words, "Notes ready")
        XCTAssertEqual(AfterStopPhase.privateTitle, "Your recording")
    }

    func testTheLiveActivityPhaseFollowsTheRecording() {
        let fresh = QueuedCapture(payload: payload(), needsTranscription: true)
        XCTAssertEqual(AfterStopPhase.of(entry: fresh, isTranscribing: true, notesSettled: nil), .transcribing)
        let noModel = QueuedCapture(payload: payload(), needsTranscription: true, transcriptionFailure: .speechModelUnavailable)
        XCTAssertEqual(AfterStopPhase.of(entry: noModel, isTranscribing: false, notesSettled: nil), .needsSpeechModel)
        XCTAssertEqual(AfterStopPhase.of(entry: nil, isTranscribing: false, notesSettled: nil), .writingNotes)
        XCTAssertEqual(AfterStopPhase.of(entry: nil, isTranscribing: false, notesSettled: true), .notesReady)
        XCTAssertTrue(AfterStopPhase.notesReady.isSettled)
        XCTAssertFalse(AfterStopPhase.transcribing.isSettled)
    }

    func testAnInterruptedRowSaysItWillCarryOn() {
        let status = WaitingSectionText.untranscribed(.interrupted)
        XCTAssertFalse(status.needsAttention)
        XCTAssertTrue(status.label.contains("picks up where it left off"), status.label)
        XCTAssertTrue(WaitingSectionText.explanation(for: .interrupted).contains("saved on this phone"))
    }

    /// An entry written by this build with a reason an older build does not know still decodes.
    func testAnInterruptedEntryRoundTripsThroughTheOutbox() async throws {
        let queue = makeQueue()
        let id = UUID()
        try await queue.enqueueAwaitingTranscription(payload(id))
        await queue.markTranscriptionFailed(id, reason: .interrupted)
        let read = await entry(queue, id)
        XCTAssertEqual(read?.transcriptionFailure, .interrupted)
    }
}

// MARK: - Small boxes

private actor CheckpointBox {
    var value: TranscriptCheckpoint?
    func set(_ checkpoint: TranscriptCheckpoint) { value = checkpoint }
}

private actor FractionBox {
    var values: [Double] = []
    func add(_ value: Double) { values.append(value) }
}

private actor StatusBox {
    var values: [TranscriptionRunStatus] = []
    func add(_ value: TranscriptionRunStatus) { values.append(value) }
}

private actor ConditionsScript {
    private var readings: [DeviceConditions]
    init(_ readings: [DeviceConditions]) { self.readings = readings }
    func next() -> DeviceConditions {
        readings.count > 1 ? readings.removeFirst() : (readings.first ?? DeviceConditions())
    }
}
