import XCTest
@testable import MurmurKit

private struct PlanStubPipeline: TranscriptionPipeline {
    func prepare() async throws {}
    func decode(_ audio: URL) throws -> [Float] { [Float](repeating: 0, count: 16_000) }
    func transcribe(
        _ samples: [Float], progress: @escaping @Sendable (Double) -> Void
    ) async throws -> TranscriptPayload {
        TranscriptPayload(fullText: "Lecture.", segments: [], engine: "stub")
    }
    func finishedPass() async {}
}

/// Never answers, so an inline pass is held at `prepare` and the test can look at the outbox
/// between the durable write and the transcript.
private struct NoNetworkClient: CaptureSyncing {
    func sync(_ payload: CapturePayload) async throws -> SyncOutcome { throw APIError.server(503) }
    func updateCapture(id: String, _ update: CaptureUpdate) async throws -> CaptureEdited {
        throw APIError.server(503)
    }
}

/// The folder (and name) chosen during a recording, kept on disk by recording id.
///
/// The bug: a folder picked while recording lived only in `LibraryView` state. If the scene or the
/// process went before Stop, a Lock Screen stop or orphan recovery saved the lecture under the old
/// plan or with no folder at all.
final class RecordingPlanStoreTests: XCTestCase {

    private var root: URL!
    private var queueDirectory: URL!
    private var audioDirectory: URL!
    private var plansDirectory: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("murmur-plans-\(UUID().uuidString)")
        queueDirectory = root.appendingPathComponent("SyncQueue")
        audioDirectory = root.appendingPathComponent("Recordings")
        plansDirectory = root.appendingPathComponent("RecordingPlans")
        try FileManager.default.createDirectory(at: queueDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for dir in [plansDirectory!, audioDirectory!] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        }
        try? FileManager.default.removeItem(at: root)
    }

    private func makeReadOnly(_ dir: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    }

    private func makeWritable(_ dir: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    }

    private func writeAudio(for id: UUID) throws -> URL {
        let url = audioDirectory.appendingPathComponent("\(id.uuidString.lowercased()).caf")
        try Data("audio".utf8).write(to: url)
        return url
    }

    // MARK: - The store

    func testTheLatestPlanSurvivesANewStoreInstance() throws {
        let id = UUID()
        let first = RecordingPlanStore(directory: plansDirectory)
        try first.save(CapturePlan(title: "Physics — 17 Sep", filing: .unchanged), for: id)
        try first.save(CapturePlan(title: "Optics", filing: .folder("folder-b")), for: id)

        // A new process: nothing in memory.
        let relaunched = RecordingPlanStore(directory: plansDirectory)
        XCTAssertEqual(relaunched.plan(for: id), CapturePlan(title: "Optics", filing: .folder("folder-b")))
        XCTAssertNil(relaunched.plan(for: UUID()))
    }

    func testRemovingForgetsThePlan() throws {
        let id = UUID()
        let store = RecordingPlanStore(directory: plansDirectory)
        try store.save(CapturePlan(title: "Optics", filing: .folder("f")), for: id)
        store.remove(for: id)
        XCTAssertNil(store.plan(for: id))
    }

    /// A recording started before this build has nothing stored; it still stops under the plan
    /// the caller remembers, or the suggested name.
    func testAStoredPlanWinsAndOtherwiseTheFallbackIsUsed() throws {
        let id = UUID()
        let store = RecordingPlanStore(directory: plansDirectory)
        let remembered = CapturePlan(title: "Old plan", filing: .folder("folder-a"))
        XCTAssertEqual(store.plan(for: id, otherwise: remembered), remembered)

        let latest = CapturePlan(title: "Old plan", filing: .folder("folder-b"))
        try store.save(latest, for: id)
        XCTAssertEqual(store.plan(for: id, otherwise: remembered), latest)
    }

    /// The review's case: the first plan was written, the update failed. The older plan on disk
    /// must not override the newer choice, and the failure is reported to the caller.
    func testAFailedUpdateNeverLetsTheOlderPlanWin() throws {
        let id = UUID()
        let store = RecordingPlanStore(directory: plansDirectory)
        let older = CapturePlan(title: "Optics", filing: .folder("folder-a"))
        let newer = CapturePlan(title: "Optics", filing: .folder("folder-b"))
        try store.save(older, for: id)

        try makeReadOnly(plansDirectory)
        XCTAssertThrowsError(try store.save(newer, for: id))
        XCTAssertEqual(store.plan(for: id), newer)
        XCTAssertEqual(store.plan(for: id, otherwise: older), newer)
    }

    // MARK: - Pruning

    /// A plan with no audio beside it (the recording never started, or was discarded) creates
    /// nothing and is removed. A plan for audio still waiting, or for the live recording, stays.
    func testPlanOnlyRecordsArePrunedOnAdoption() async throws {
        let planOnly = UUID()
        let live = UUID()
        let queued = UUID()
        _ = try writeAudio(for: live)
        _ = try writeAudio(for: queued)
        let plans = RecordingPlanStore(directory: plansDirectory)
        try plans.save(CapturePlan(title: "Never recorded"), for: planOnly)
        try plans.save(CapturePlan(title: "Live", filing: .folder("f")), for: live)
        try plans.save(CapturePlan(title: "Queued"), for: queued)

        let queue = SyncQueue(directory: queueDirectory, client: NoNetworkClient())
        try await queue.enqueueAwaitingTranscription(CapturePayload(
            clientId: queued, type: .lecture, title: "Queued",
            startedAt: Date(timeIntervalSince1970: 1_000), durationSeconds: 60,
            transcript: .notYetTranscribed
        ))
        let finisher = CaptureFinisher(
            queue: queue, pipeline: PlanStubPipeline(), recordingsDirectory: audioDirectory,
            plans: plans
        )
        let adopted = await finisher.adoptOrphans(excluding: [live])

        XCTAssertTrue(adopted.isEmpty)
        let reread = RecordingPlanStore(directory: plansDirectory)
        XCTAssertNil(reread.plan(for: planOnly))
        XCTAssertNil(reread.plan(for: queued))
        XCTAssertEqual(reread.plan(for: live), CapturePlan(title: "Live", filing: .folder("f")))
    }

    // MARK: - Discard

    /// The review's case: the unlink after a discard failed (or the app died first), so the audio
    /// survived, and the next adoption brought the discarded recording back.
    func testADiscardedRecordingWhoseAudioSurvivedIsNeverAdopted() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let discards = DiscardedRecordings(directory: root.appendingPathComponent("Discarded"))
        try discards.mark(id)

        // The unlink fails: the recordings directory cannot be written.
        try makeReadOnly(audioDirectory)
        let queue = SyncQueue(directory: queueDirectory, client: NoNetworkClient())
        let finisher = CaptureFinisher(
            queue: queue, pipeline: PlanStubPipeline(), recordingsDirectory: audioDirectory,
            discards: discards
        )
        var adopted = await finisher.adoptOrphans()
        XCTAssertTrue(adopted.isEmpty)
        var pending = await queue.pending()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertTrue(discards.isMarked(id), "the marker stays until the audio is really gone")

        // A later pass, once the file can be removed, finishes the discard and drops the marker.
        try makeWritable(audioDirectory)
        adopted = await finisher.adoptOrphans()
        XCTAssertTrue(adopted.isEmpty)
        pending = await queue.pending()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertFalse(discards.isMarked(id))
    }

    func testFinishingADiscardRemovesTheAudioAndTheMarker() throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let discards = DiscardedRecordings(directory: root.appendingPathComponent("Discarded"))
        try discards.mark(id)
        XCTAssertTrue(DiscardedRecordings(directory: discards.directory).isMarked(id))

        XCTAssertTrue(discards.finish(id, recordingsDirectory: audioDirectory))
        XCTAssertNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertFalse(discards.isMarked(id))
    }

    // MARK: - Orphan recovery

    /// The process died after the student switched folders. Recovery must file the lecture where
    /// they last asked, under the name they gave it.
    func testAnOrphanIsAdoptedUnderItsStoredPlan() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let plans = RecordingPlanStore(directory: plansDirectory)
        try plans.save(CapturePlan(title: "Optics, week 3", filing: .folder("folder-b")), for: id)

        let queue = SyncQueue(directory: queueDirectory, client: NoNetworkClient())
        let finisher = CaptureFinisher(
            queue: queue, pipeline: PlanStubPipeline(), recordingsDirectory: audioDirectory,
            plans: plans
        )
        let adopted = await finisher.adoptOrphans()

        XCTAssertEqual(adopted, [id])
        let entry = await queue.pending().first
        XCTAssertEqual(entry?.payload.title, "Optics, week 3")
        XCTAssertEqual(entry?.filing, .folder("folder-b"))
        // The outbox holds it now, in the same file as the recording's identity.
        XCTAssertNil(plans.plan(for: id))
    }

    func testAnOrphanWithNoStoredPlanIsStillAdopted() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let queue = SyncQueue(directory: queueDirectory, client: NoNetworkClient())
        let finisher = CaptureFinisher(
            queue: queue, pipeline: PlanStubPipeline(), recordingsDirectory: audioDirectory,
            plans: RecordingPlanStore(directory: plansDirectory)
        )
        let adopted = await finisher.adoptOrphans()
        XCTAssertEqual(adopted, [id])
        let entry = await queue.pending().first
        XCTAssertEqual(entry?.filing, .unchanged)
        XCTAssertFalse(entry?.payload.title.isEmpty ?? true)
    }

    // MARK: - Stop

    /// Once Stop has written the outbox entry, the stored plan has done its job and goes.
    func testFinishRemovesTheStoredPlanAfterTheDurableWrite() async throws {
        let id = UUID()
        let audio = try writeAudio(for: id)
        let plans = RecordingPlanStore(directory: plansDirectory)
        let plan = CapturePlan(title: "Optics", filing: .folder("folder-b"))
        try plans.save(plan, for: id)

        let queue = SyncQueue(directory: queueDirectory, client: NoNetworkClient())
        let finisher = CaptureFinisher(
            queue: queue, pipeline: PlanStubPipeline(), recordingsDirectory: audioDirectory,
            plans: plans
        )
        let payload = CapturePayload(
            clientId: id, type: .lecture, title: plan.title,
            startedAt: Date(timeIntervalSince1970: 1_000), durationSeconds: 60,
            transcript: .notYetTranscribed
        )
        _ = try await finisher.finish(payload, filing: plan.filing, audio: audio, progress: { _ in })

        XCTAssertNil(plans.plan(for: id))
        let entry = await queue.pending().first
        XCTAssertEqual(entry?.filing, .folder("folder-b"))
    }
}
