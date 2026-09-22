import XCTest
@testable import MurmurKit

/// A pipeline that fails wherever it is told to, and counts what it was asked to do.
///
/// The whole point of `TranscriptionPipeline` being a protocol: the bug under test is "the model
/// download timed out and the lecture disappeared", and a test double is the only way to make a
/// 600 MB download fail on demand.
private actor StubPipeline: TranscriptionPipeline {

    enum FailAt: Sendable { case nothing, prepare, decode, transcribe }

    /// Immutable and `Sendable`, so they are readable from the `nonisolated` `decode` below
    /// without any ceremony — which is the only reason this double can be an actor at all.
    private let failAt: FailAt
    private let sampleCount: Int

    private(set) var prepareCalls = 0
    private(set) var transcribeCalls = 0
    private(set) var releaseCalls = 0

    init(failAt: FailAt = .nothing, sampleCount: Int = 16_000) {
        self.failAt = failAt
        self.sampleCount = sampleCount
    }

    func prepare() async throws {
        prepareCalls += 1
        if failAt == .prepare {
            throw TranscriptionError.engineFailed("the request timed out")
        }
    }

    /// `nonisolated`, because the protocol's `decode` is synchronous — the real one is an
    /// `AVAudioFile` read and has no business hopping to an actor.
    nonisolated func decode(_ audio: URL) throws -> [Float] {
        if failAt == .decode {
            throw TranscriptionError.engineFailed(
                "recording is 48000.0 Hz / 2 ch, expected 16000.0 Hz mono"
            )
        }
        return [Float](repeating: 0, count: sampleCount)
    }

    func transcribe(
        _ samples: [Float], progress: @escaping @Sendable (Double) -> Void
    ) async throws -> TranscriptPayload {
        transcribeCalls += 1
        if failAt == .transcribe {
            throw TranscriptionError.engineFailed("the Neural Engine is busy")
        }
        progress(1)
        return TranscriptPayload(
            fullText: "Thermodynamics, lecture four.",
            segments: [TranscriptSegment(text: "Thermodynamics, lecture four.", startMs: 0, endMs: 1_000)],
            engine: "parakeet-tdt-v3"
        )
    }

    func finishedPass() async { releaseCalls += 1 }
}

/// A sync client that records what it was actually sent.
///
/// The assertion that matters here is not "the queue emptied" but "what went over the wire" — a
/// drain that uploaded a placeholder transcript would empty the queue just as well.
private actor RecordingClient: CaptureSyncing {
    private(set) var sent: [CapturePayload] = []
    private var shouldFail = false

    func failEverything() { shouldFail = true }

    func sync(_ payload: CapturePayload) async throws -> SyncOutcome {
        if shouldFail { throw APIError.server(503) }
        sent.append(payload)
        return SyncOutcome(id: "cap_\(sent.count)", created: true)
    }

    func updateCapture(id: String, _ update: CaptureUpdate) async throws -> CaptureEdited {
        CaptureEdited(id: id, title: "Lecture", folderId: nil)
    }
}

/// Losing a lecture between Stop and a transcript — the bug, and everything that had to change so
/// that it cannot happen again.
///
/// **What actually happened.** A user's phone had five `.caf` recordings in
/// `Documents/Recordings/` and a completely empty `Documents/SyncQueue/`. No model had ever been
/// compiled onto the device, so `prepare()` threw on every recording; the old ordering wrote its
/// first durable record *after* transcription, so each failure left audio no screen in the app
/// could see. Five lectures, five days, and nothing on screen said anything was wrong.
///
/// Every test below is about one half of the repair: the entry exists before anything that can
/// throw, and the audio that was already stranded gets adopted.
final class UnfinishedRecordingTests: XCTestCase {

    private var queueDirectory: URL!
    private var audioDirectory: URL!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("murmur-unfinished-\(UUID().uuidString)")
        queueDirectory = root.appendingPathComponent("SyncQueue")
        audioDirectory = root.appendingPathComponent("Recordings")
        try FileManager.default.createDirectory(at: queueDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: queueDirectory.deletingLastPathComponent())
    }

    // MARK: - Helpers

    private func makeQueue(_ client: RecordingClient = RecordingClient()) -> SyncQueue {
        SyncQueue(directory: queueDirectory, client: client)
    }

    private func writeAudio(for id: UUID, extension ext: String = "caf") throws -> URL {
        let url = audioDirectory.appendingPathComponent("\(id.uuidString.lowercased()).\(ext)")
        try Data("audio".utf8).write(to: url)
        return url
    }

    private func payload(_ id: UUID = UUID(), title: String = "Thermodynamics") -> CapturePayload {
        CapturePayload(
            clientId: id, type: .lecture, title: title,
            startedAt: Date(timeIntervalSince1970: 1_000), durationSeconds: 5_400,
            transcript: .notYetTranscribed,
            bookmarks: [CaptureBookmark(atMs: 12_000, label: "entropy")]
        )
    }

    // MARK: - The bug

    /// **The test that fails against the code that lost the lecture.**
    ///
    /// `prepare()` throwing is precisely what happened on the user's phone: the speech model was
    /// never on the device and the fetch timed out. Under the old ordering nothing was written to
    /// the outbox until after transcription, so this assertion found an empty queue — a recording
    /// that existed on disk and in no screen. It must now find a visible, named, retryable item.
    func testAModelDownloadThatTimesOutLeavesTheLectureVisible() async throws {
        let queue = makeQueue()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: StubPipeline(failAt: .prepare),
            recordingsDirectory: audioDirectory
        )
        let id = UUID()
        let audio = try writeAudio(for: id)

        do {
            try await finisher.finish(
                payload(id), filing: .folder("fld_physics"), audio: audio, progress: { _ in }
            )
            XCTFail("a model that will not load must surface as an error")
        } catch {
            // The message is the user's, not FluidAudio's: it names the model and says the
            // recording is safe, which is the only actionable sentence available here.
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("speech model"), message)
            XCTAssertTrue(message.contains("saved here"), message)
        }

        let waiting = await queue.unsent()
        XCTAssertEqual(waiting.count, 1, "the lecture must be in the outbox despite the failure")
        XCTAssertEqual(waiting.first?.payload.clientId, id)
        XCTAssertEqual(waiting.first?.payload.title, "Thermodynamics")
        XCTAssertEqual(waiting.first?.filing, .folder("fld_physics"))
        XCTAssertEqual(waiting.first?.needsTranscription, true)
        XCTAssertEqual(waiting.first?.transcriptionFailure, .speechModelUnavailable)
    }

    /// The same guarantee one step later. A file the decoder refuses is a different failure with
    /// the same consequence, and it used to have the same one: nothing written down.
    func testAnAudioFileThatWillNotDecodeLeavesTheLectureVisible() async throws {
        let queue = makeQueue()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: StubPipeline(failAt: .decode),
            recordingsDirectory: audioDirectory
        )
        let id = UUID()
        let audio = try writeAudio(for: id)

        _ = try? await finisher.finish(payload(id), filing: .unchanged, audio: audio, progress: { _ in })

        let waiting = await queue.unsent()
        XCTAssertEqual(waiting.count, 1)
        XCTAssertEqual(waiting.first?.transcriptionFailure, .audioUnreadable)
    }

    /// And one step later again: the pass itself throwing, or being cancelled.
    func testATranscriptionThatThrowsLeavesTheLectureVisible() async throws {
        let queue = makeQueue()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: StubPipeline(failAt: .transcribe),
            recordingsDirectory: audioDirectory
        )
        let id = UUID()
        let audio = try writeAudio(for: id)

        _ = try? await finisher.finish(payload(id), filing: .unchanged, audio: audio, progress: { _ in })

        let waiting = await queue.unsent()
        XCTAssertEqual(waiting.count, 1)
        XCTAssertEqual(waiting.first?.transcriptionFailure, .transcriptionFailed)
    }

    /// **The case with no `catch`.** The app being killed mid-transcription leaves no error to
    /// handle and no code running, so the only thing that can save the lecture is the entry
    /// having been written before the pass started. Modelled as the entry existing with no
    /// failure recorded — which is exactly what a killed process leaves behind — and read back
    /// through a *new* queue instance, which is the relaunch.
    func testBeingKilledMidTranscriptionLeavesTheSameRecoverableState() async throws {
        let first = makeQueue()
        let id = UUID()
        try await first.enqueueAwaitingTranscription(payload(id), filing: .folder("fld_physics"))

        let second = makeQueue()
        let waiting = await second.unsent()
        XCTAssertEqual(waiting.count, 1)
        XCTAssertEqual(waiting.first?.needsTranscription, true)
        // No reason recorded, because nothing failed — the process simply stopped existing.
        XCTAssertNil(waiting.first?.transcriptionFailure)
        XCTAssertEqual(waiting.first?.filing, .folder("fld_physics"))
    }

    // MARK: - What must never be uploaded

    /// The placeholder transcript must not reach the server. If it did, the lecture would appear
    /// in the library as an empty capture, and the real transcript arriving later would be an
    /// edit to a row the user had already watched fail.
    func testAnUntranscribedRecordingIsNeverSentToTheServer() async throws {
        let client = RecordingClient()
        let queue = makeQueue(client)
        try await queue.enqueueAwaitingTranscription(payload())

        let report = await queue.drain()

        let sent = await client.sent
        XCTAssertTrue(sent.isEmpty, "a placeholder transcript must never be uploaded")
        XCTAssertEqual(report.synced, 0)
        XCTAssertEqual(report.deferred, 1)
        let stillThere = await queue.pending()
        XCTAssertEqual(stillThere.count, 1, "and it must still be there afterwards")
    }

    /// The discrimination for the test above: an entry that *has* a transcript is sent, by the
    /// same drain, through the same client. Without this, deleting `drain()` entirely would pass.
    func testATranscribedRecordingIsStillSentNormally() async throws {
        let client = RecordingClient()
        let queue = makeQueue(client)
        try await queue.enqueue(CapturePayload(
            clientId: UUID(), type: .lecture, title: "Thermodynamics",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 60,
            transcript: TranscriptPayload(fullText: "Hello.", segments: [], engine: "parakeet-tdt-v3")
        ))

        let report = await queue.drain()

        XCTAssertEqual(report.synced, 1)
        let sent = await client.sent
        XCTAssertEqual(sent.count, 1)
    }

    /// Parked and untranscribed is still untranscribed. The flag has to be checked ahead of the
    /// park state, or an un-park would make an entry with no transcript sendable.
    func testUnparkingAnUntranscribedRecordingDoesNotMakeItSendable() async throws {
        let client = RecordingClient()
        let queue = makeQueue(client)
        let id = UUID()
        try await queue.enqueueAwaitingTranscription(payload(id))
        await queue.markTranscriptionFailed(id, reason: .speechModelUnavailable)

        await queue.retryParked()
        _ = await queue.drain()

        let sent = await client.sent
        XCTAssertTrue(sent.isEmpty)
    }

    // MARK: - Resuming, rather than starting again

    /// A resume fills in the one missing field and changes nothing else. Everything decided before
    /// or during the recording — its identity, its name, its folder, its bookmarks, its measured
    /// duration — survives, which is the difference between resuming and starting again.
    func testResumingFillsInTheTranscriptAndKeepsEverythingElse() async throws {
        let client = RecordingClient()
        let queue = makeQueue(client)
        let finisher = CaptureFinisher(
            queue: queue, pipeline: StubPipeline(), recordingsDirectory: audioDirectory
        )
        let id = UUID()
        _ = try writeAudio(for: id)
        try await queue.enqueueAwaitingTranscription(
            payload(id, title: "Thermodynamics"), filing: .folder("fld_physics")
        )

        try await finisher.resumeUnfinished { _, _ in }

        let entries = await queue.pending()
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.needsTranscription, false)
        XCTAssertNil(entry.transcriptionFailure)
        XCTAssertFalse(entry.isParked)
        XCTAssertEqual(entry.payload.transcript.fullText, "Thermodynamics, lecture four.")
        XCTAssertEqual(entry.payload.clientId, id, "the id must survive, or a resend duplicates")
        XCTAssertEqual(entry.payload.title, "Thermodynamics")
        XCTAssertEqual(entry.filing, .folder("fld_physics"))
        XCTAssertEqual(entry.payload.bookmarks.first?.label, "entropy")
        // Measured by the session, not recomputed from a sample count.
        XCTAssertEqual(entry.payload.durationSeconds, 5_400)
    }

    /// **A recording that was transcribed and failed to upload must never be transcribed again.**
    /// Re-running ninety minutes of inference to retry a network request is the expensive way to
    /// get the answer already on disk.
    func testRetryingAFailedUploadDoesNotReTranscribeAnything() async throws {
        let client = RecordingClient()
        await client.failEverything()
        let queue = makeQueue(client)
        let pipeline = StubPipeline()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: pipeline, recordingsDirectory: audioDirectory
        )
        let id = UUID()
        _ = try writeAudio(for: id)
        try await queue.enqueue(CapturePayload(
            clientId: id, type: .lecture, title: "Thermodynamics",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 60,
            transcript: TranscriptPayload(fullText: "Already done.", segments: [], engine: "parakeet-tdt-v3")
        ))

        _ = await queue.drain()
        try await finisher.resumeUnfinished { _, _ in }

        let transcribeCalls = await pipeline.transcribeCalls
        let prepareCalls = await pipeline.prepareCalls
        let remaining = await queue.pending()
        XCTAssertEqual(transcribeCalls, 0)
        XCTAssertEqual(prepareCalls, 0, "the model must not even be loaded")
        XCTAssertEqual(remaining.first?.payload.transcript.fullText, "Already done.")
    }

    /// One unreadable lecture must not strand the others behind it — the same rule
    /// `ChunkedTranscriber` applies to chunks, applied to recordings.
    func testOneFailedRecordingDoesNotStopTheRest() async throws {
        let queue = makeQueue()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: StubPipeline(), recordingsDirectory: audioDirectory
        )
        let missing = UUID()
        let present = UUID()
        _ = try writeAudio(for: present)
        try await queue.enqueueAwaitingTranscription(payload(missing))
        try await queue.enqueueAwaitingTranscription(payload(present))

        try await finisher.resumeUnfinished { _, _ in }

        let entries = await queue.pending()
        let byId = Dictionary(uniqueKeysWithValues: entries.map { ($0.payload.clientId, $0) })
        XCTAssertEqual(byId[present]?.needsTranscription, false)
        XCTAssertEqual(byId[missing]?.transcriptionFailure, .audioMissing)
        XCTAssertEqual(byId[missing]?.needsTranscription, true, "the record of the lecture stays")
    }

    /// **The retry loop that must not happen.** With no model on the phone, every recording fails
    /// for the same reason — so attempting all five is five network timeouts, several minutes and
    /// a flat battery for an outcome one attempt already reached.
    func testAMissingModelIsAttemptedOnceForTheWholePhone() async throws {
        let queue = makeQueue()
        let pipeline = StubPipeline(failAt: .prepare)
        let finisher = CaptureFinisher(
            queue: queue, pipeline: pipeline, recordingsDirectory: audioDirectory
        )
        for _ in 0..<5 {
            let id = UUID()
            _ = try writeAudio(for: id)
            try await queue.enqueueAwaitingTranscription(payload(id))
        }

        _ = try? await finisher.resumeUnfinished { _, _ in }

        let prepareCalls = await pipeline.prepareCalls
        XCTAssertEqual(prepareCalls, 1, "one attempt, not one per lecture")
        let entries = await queue.pending()
        XCTAssertEqual(entries.count, 5)
        XCTAssertTrue(
            entries.allSatisfy { $0.transcriptionFailure == .speechModelUnavailable },
            "every card must say the same true thing"
        )
    }

    // MARK: - Orphans

    /// The five files on the user's phone. Audio with no outbox entry, reachable by nothing.
    func testAnOrphanedRecordingIsAdopted() async throws {
        let queue = makeQueue()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: StubPipeline(), recordingsDirectory: audioDirectory
        )
        let stranded = UUID()
        _ = try writeAudio(for: stranded)

        let adopted = await finisher.adoptOrphans()

        XCTAssertEqual(adopted, [stranded])
        let waiting = await queue.unsent()
        XCTAssertEqual(waiting.count, 1)
        XCTAssertEqual(waiting.first?.payload.clientId, stranded)
        XCTAssertEqual(waiting.first?.needsTranscription, true)
        // Unfiled, because whatever folder was chosen died with the process that knew it.
        XCTAssertEqual(waiting.first?.filing, .unchanged)
        XCTAssertFalse(waiting.first?.payload.title.isEmpty ?? true)
    }

    /// Adopting twice must not produce two lectures. The second pass sees the entry the first one
    /// wrote and leaves it alone — which is what makes it safe to run on every refresh.
    func testAdoptingTwiceAdoptsOnce() async throws {
        let queue = makeQueue()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: StubPipeline(), recordingsDirectory: audioDirectory
        )
        _ = try writeAudio(for: UUID())

        _ = await finisher.adoptOrphans()
        let second = await finisher.adoptOrphans()

        XCTAssertTrue(second.isEmpty)
        let entries = await queue.pending()
        XCTAssertEqual(entries.count, 1)
    }

    /// **The new bug adoption could have introduced.** Audio for a lecture being recorded right
    /// now is on disk from its first second and has no queue entry until Stop, so by the file
    /// alone it is indistinguishable from an orphan. Adopting it would enqueue a recording that is
    /// still being made.
    func testTheRecordingInProgressIsNotAdopted() async throws {
        let queue = makeQueue()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: StubPipeline(), recordingsDirectory: audioDirectory
        )
        let live = UUID()
        _ = try writeAudio(for: live)

        let adopted = await finisher.adoptOrphans(excluding: [live])

        XCTAssertTrue(adopted.isEmpty)
        let entries = await queue.pending()
        XCTAssertTrue(entries.isEmpty)
    }

    /// A recording the user discarded mid-lecture has no audio — `discard()` deletes it — so there
    /// is nothing for adoption to find. The guarantee the discard button makes survives this work
    /// by there being nothing to exclude rather than by excluding it.
    func testADiscardedRecordingIsNotAdopted() async throws {
        let queue = makeQueue()
        let finisher = CaptureFinisher(
            queue: queue, pipeline: StubPipeline(), recordingsDirectory: audioDirectory
        )
        let discarded = UUID()
        _ = try writeAudio(for: discarded)
        RecordingFile.removeAll(for: discarded, in: audioDirectory)

        let adopted = await finisher.adoptOrphans()
        XCTAssertTrue(adopted.isEmpty)
    }

    // MARK: - Telling an orphan from a live recording, in the abstract

    func testAFileWithAQueueEntryIsNotAnOrphan() {
        let id = UUID()
        XCTAssertTrue(OrphanedRecordings.identify(
            fileNames: ["\(id.uuidString.lowercased()).caf"], queued: [id], busy: []
        ).isEmpty)
    }

    func testAFileBeingTranscribedRightNowIsNotAnOrphan() {
        let id = UUID()
        XCTAssertTrue(OrphanedRecordings.identify(
            fileNames: ["\(id.uuidString.lowercased()).caf"], queued: [], busy: [id]
        ).isEmpty)
    }

    /// The discrimination for the three tests above: with none of the exclusions applying, the
    /// same file *is* an orphan. Without this, a function that always returned `[]` would pass.
    func testAFileWithNothingKnownAboutItIsAnOrphan() {
        let id = UUID()
        XCTAssertEqual(OrphanedRecordings.identify(
            fileNames: ["\(id.uuidString.lowercased()).caf"], queued: [], busy: []
        ), [id])
    }

    /// A phone updated from the `.m4a` build can hold both names for one recording. That is one
    /// lecture, and adopting it twice would put it in the library twice.
    func testBothExtensionsForOneRecordingAdoptOnce() {
        let id = UUID()
        XCTAssertEqual(OrphanedRecordings.identify(
            fileNames: [
                "\(id.uuidString.lowercased()).caf",
                "\(id.uuidString.lowercased()).m4a",
            ],
            queued: [], busy: []
        ), [id])
    }

    /// Anything that is not one of this app's recordings is left alone. A false positive here is a
    /// lecture-shaped row in the library with no lecture behind it.
    func testNonRecordingsAreIgnored() {
        let id = UUID().uuidString.lowercased()
        XCTAssertTrue(OrphanedRecordings.identify(
            fileNames: [".DS_Store", "\(id).json", "\(id).caf.tmp", "notes.txt", "config.json"],
            queued: [], busy: []
        ).isEmpty)
    }

    func testTheNamingRuleReadsBackwardsExactly() {
        let id = UUID()
        XCTAssertEqual(
            RecordingFile.clientId(forFileName: RecordingFile.name(for: id)), id
        )
        XCTAssertNil(RecordingFile.clientId(forFileName: "\(id.uuidString.lowercased()).wav"))
        XCTAssertNil(RecordingFile.clientId(forFileName: "not-a-uuid.caf"))
    }

    // MARK: - Upgrading a phone that already has an outbox

    /// Every entry written by a build that predates this one holds a real transcript and is ready
    /// to send. Defaulting the flag the other way would refuse to upload every lecture already
    /// waiting on a user's phone.
    func testAQueueEntryWrittenBeforeAnyOfThisStillSends() async throws {
        let id = UUID()
        let json = """
        {"payload":{"clientId":"\(id.uuidString.lowercased())","type":"lecture","title":"Old",\
        "startedAt":"1970-01-01T00:00:00.000Z","durationSeconds":60,"source":"ios",\
        "transcript":{"fullText":"Hello.","segments":[],"engine":"parakeet-tdt-v3","language":"en"},\
        "bookmarks":[]},"failureCount":0,"isParked":false}
        """
        try Data(json.utf8).write(
            to: queueDirectory.appendingPathComponent("\(id.uuidString.lowercased()).json")
        )

        let client = RecordingClient()
        let queue = makeQueue(client)
        let entries = await queue.pending()
        let entry = try XCTUnwrap(entries.first)
        XCTAssertFalse(entry.needsTranscription)
        XCTAssertNil(entry.transcriptionFailure)

        let report = await queue.drain()
        let sent = await client.sent
        XCTAssertEqual(report.synced, 1)
        XCTAssertEqual(sent.count, 1)
    }

    // MARK: - What the user reads

    func testTheSectionStopsCallingItAnUploadOnceSomethingNeedsTranscribing() {
        let ready = QueuedCapture(payload: payload())
        let unfinished = QueuedCapture(payload: payload(), needsTranscription: true)

        XCTAssertEqual(WaitingSectionText.heading([ready]), "WAITING TO UPLOAD")
        XCTAssertEqual(WaitingSectionText.heading([ready, unfinished]), "ON THIS PHONE")
    }

    /// The old footnote promised these "join the library once they reach the server", which is a
    /// sentence about the network over a recording that has not started its journey.
    func testTheFootnoteDoesNotPromiseAnUploadThatIsNotHappening() {
        let unfinished = QueuedCapture(payload: payload(), needsTranscription: true)
        let note = WaitingSectionText.footnote([unfinished])
        XCTAssertTrue(note.contains("transcribing"), note)

        let ready = QueuedCapture(payload: payload())
        XCTAssertEqual(
            WaitingSectionText.footnote([ready]),
            "These are saved on this phone. They join the library once they reach the server."
        )
    }

    /// When the model is what is in the way, the footnote has to say so — otherwise the user is
    /// pressing a button whose failure they cannot explain.
    func testTheFootnoteNamesTheSpeechModelWhenThatIsTheProblem() {
        let blocked = QueuedCapture(
            payload: payload(), needsTranscription: true,
            transcriptionFailure: .speechModelUnavailable
        )
        let note = WaitingSectionText.footnote([blocked])
        XCTAssertTrue(note.contains("speech model"), note)
        XCTAssertTrue(note.contains("Settings"), note)
    }

    /// The one button, and the order of precedence behind it. Offering "Finish transcribing" with
    /// no model on the phone is a button that can only fail — which is what the user has been
    /// living with.
    func testTheButtonOffersTheModelBeforeTheTranscript() {
        let unfinished = QueuedCapture(payload: payload(), needsTranscription: true)
        let parked = QueuedCapture(payload: payload(), isParked: true)
        let ready = QueuedCapture(payload: payload())

        XCTAssertEqual(
            WaitingSectionText.action([unfinished], isSpeechModelReady: false), .getSpeechModel
        )
        XCTAssertEqual(
            WaitingSectionText.action([unfinished], isSpeechModelReady: true), .finishTranscribing
        )
        XCTAssertEqual(
            WaitingSectionText.action([parked], isSpeechModelReady: true), .retryUpload
        )
        XCTAssertNil(WaitingSectionText.action([ready], isSpeechModelReady: true))
    }

    /// "Finish", not "Retry", and the word is the promise: the recording already exists as a named
    /// entry and only its transcript is missing.
    func testTheTranscribeButtonSaysItFinishesRatherThanRestarts() {
        XCTAssertEqual(WaitingSectionText.Action.finishTranscribing.title, "Finish transcribing")
        XCTAssertEqual(WaitingSectionText.Action.getSpeechModel.title, "Get the speech model")
    }

    /// A card must not say "Waiting to upload" in calm grey over a lecture that is not going
    /// anywhere.
    func testACardSaysWhichStepItIsStuckAtAndAsksForAttention() {
        let killed = QueuedCapture(payload: payload(), needsTranscription: true)
        XCTAssertEqual(WaitingSectionText.status(for: killed).label, "Not transcribed yet")
        XCTAssertTrue(WaitingSectionText.status(for: killed).needsAttention)

        let blocked = QueuedCapture(
            payload: payload(), needsTranscription: true,
            transcriptionFailure: .speechModelUnavailable
        )
        XCTAssertTrue(
            WaitingSectionText.status(for: blocked).label.contains("speech model"),
            WaitingSectionText.status(for: blocked).label
        )

        // The discrimination: the ordinary case is unchanged and is *not* an attention state.
        let ready = QueuedCapture(payload: payload())
        XCTAssertEqual(WaitingSectionText.status(for: ready).label, "Waiting to upload")
        XCTAssertFalse(WaitingSectionText.status(for: ready).needsAttention)
    }

    /// The discard confirmation must not offer to delete a transcript that was never made. The one
    /// irreversible dialog in the app is the wrong place to be approximately right.
    func testTheDiscardWarningDoesNotPromiseToDeleteATranscriptThatDoesNotExist() {
        let unfinished = QueuedCapture(payload: payload(), needsTranscription: true)
        let message = WaitingSectionText.discardMessage(for: unfinished)
        XCTAssertFalse(message.contains("Its transcript"), message)
        XCTAssertTrue(message.contains("never transcribed"), message)
        XCTAssertTrue(message.contains("Nothing brings it back"), message)

        // Unchanged for the case it was written for.
        let ready = QueuedCapture(payload: payload())
        XCTAssertTrue(
            WaitingSectionText.discardMessage(for: ready).contains("Its transcript and its audio")
        )
    }

    // MARK: - The model, as something the user can see

    func testAModelDirectoryWithNoCompiledModelInItDoesNotCount() throws {
        let root = queueDirectory.deletingLastPathComponent().appendingPathComponent("Support")
        let partial = root.appendingPathComponent("huggingface")
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        // Exactly what was on the user's phone: the metadata arrived and the weights did not.
        try Data("{}".utf8).write(to: partial.appendingPathComponent("config.json"))
        try Data("{}".utf8).write(to: partial.appendingPathComponent("tokenizer.json"))

        XCTAssertFalse(SpeechModelFiles.isDownloaded(in: root))

        // The discrimination: a compiled model in the same place does count.
        try FileManager.default.createDirectory(
            at: partial.appendingPathComponent("Encoder.mlmodelc"), withIntermediateDirectories: true
        )
        XCTAssertTrue(SpeechModelFiles.isDownloaded(in: root))
    }

    func testAMissingModelSaysSoAndOffersADownload() {
        XCTAssertEqual(SpeechModelText.status(.missing), "Not downloaded")
        XCTAssertEqual(SpeechModelText.actionTitle(.missing), "Download the speech model")
        // Two promises, in this order: nothing is lost, and this is what is blocking.
        let note = SpeechModelText.footnote(.missing)
        XCTAssertTrue(note.contains("Recordings are safe"), note)
        XCTAssertTrue(note.contains("can be transcribed until this is downloaded"), note)
    }

    /// A second tap on a running 600 MB download is how you get two of them.
    func testThereIsNoButtonWhileADownloadIsRunning() {
        let state = SpeechModelState.downloading(
            ModelLoadProgress(fraction: 0.42, phase: .downloading(completedFiles: 3, totalFiles: 12))
        )
        XCTAssertNil(SpeechModelText.actionTitle(state))
        XCTAssertEqual(SpeechModelText.status(state), "42%")
    }

    /// "Not looked yet" and "looked, and it is not here" are different answers, and only one of
    /// them should send a user into a 600 MB download.
    func testNotHavingLookedIsNotTheSameAsNotHavingIt() {
        XCTAssertNotEqual(SpeechModelText.status(.unknown), SpeechModelText.status(.missing))
        XCTAssertNil(SpeechModelText.actionTitle(.unknown))
        XCTAssertFalse(SpeechModelState.unknown.canTranscribe)
        XCTAssertTrue(SpeechModelState.ready.canTranscribe)
    }

    func testAFailedDownloadSaysNothingWasLost() {
        let note = SpeechModelText.footnote(.failed("The request timed out."))
        XCTAssertTrue(note.contains("Nothing was lost"), note)
        XCTAssertEqual(SpeechModelText.actionTitle(.failed("x")), "Try the download again")
    }
}
