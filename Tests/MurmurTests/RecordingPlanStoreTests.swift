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
        try? FileManager.default.removeItem(at: root)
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
        first.save(CapturePlan(title: "Physics — 17 Sep", filing: .unchanged), for: id)
        first.save(CapturePlan(title: "Optics", filing: .folder("folder-b")), for: id)

        // A new process: nothing in memory.
        let relaunched = RecordingPlanStore(directory: plansDirectory)
        XCTAssertEqual(relaunched.plan(for: id), CapturePlan(title: "Optics", filing: .folder("folder-b")))
        XCTAssertNil(relaunched.plan(for: UUID()))
    }

    func testRemovingForgetsThePlan() {
        let id = UUID()
        let store = RecordingPlanStore(directory: plansDirectory)
        store.save(CapturePlan(title: "Optics", filing: .folder("f")), for: id)
        store.remove(for: id)
        XCTAssertNil(store.plan(for: id))
    }

    /// A recording started before this build has nothing stored; it still stops under the plan
    /// the caller remembers, or the suggested name.
    func testAStoredPlanWinsAndOtherwiseTheFallbackIsUsed() {
        let id = UUID()
        let store = RecordingPlanStore(directory: plansDirectory)
        let remembered = CapturePlan(title: "Old plan", filing: .folder("folder-a"))
        XCTAssertEqual(store.plan(for: id, otherwise: remembered), remembered)

        let latest = CapturePlan(title: "Old plan", filing: .folder("folder-b"))
        store.save(latest, for: id)
        XCTAssertEqual(store.plan(for: id, otherwise: remembered), latest)
    }

    // MARK: - Orphan recovery

    /// The process died after the student switched folders. Recovery must file the lecture where
    /// they last asked, under the name they gave it.
    func testAnOrphanIsAdoptedUnderItsStoredPlan() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let plans = RecordingPlanStore(directory: plansDirectory)
        plans.save(CapturePlan(title: "Optics, week 3", filing: .folder("folder-b")), for: id)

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
        plans.save(plan, for: id)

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
