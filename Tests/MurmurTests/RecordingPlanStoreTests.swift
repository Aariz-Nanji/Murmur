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
/// Counts what reaches the server, and can hold an upload in flight until the test releases it
/// with a 503.
private final class RecordingClient: CaptureSyncing, @unchecked Sendable {
    private let lock = NSLock()
    private var sent = 0
    private var held: CheckedContinuation<Void, Never>?
    private var onHeld: CheckedContinuation<Void, Never>?
    private let holds: Bool

    init(holdingUploads: Bool = false) { holds = holdingUploads }

    var uploads: Int { lock.withLock { sent } }

    func sync(_ payload: CapturePayload) async throws -> SyncOutcome {
        lock.withLock { sent += 1 }
        if holds {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    held = continuation
                    defer { onHeld = nil }
                    return onHeld
                }
                waiter?.resume()
            }
        }
        throw APIError.server(503)
    }

    func updateCapture(id: String, _ update: CaptureUpdate) async throws -> CaptureEdited {
        throw APIError.server(503)
    }

    /// Returns once an upload is in flight and held.
    func waitUntilHeld() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let already = lock.withLock { () -> Bool in
                if held != nil { return true }
                onHeld = continuation
                return false
            }
            if already { continuation.resume() }
        }
    }

    /// Let the held upload fail with its 503.
    func release() {
        lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { held = nil }
            return held
        }?.resume()
    }
}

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
        for dir in [plansDirectory!, audioDirectory!, queueDirectory!] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                chflags(dir.appendingPathComponent(name).path, 0)
            }
        }
        try? FileManager.default.removeItem(at: root)
    }

    private func setMode(_ mode: Int, _ dir: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: dir.path)
    }

    /// Listed and read, but nothing in it can be created, replaced or removed.
    private func makeReadOnly(_ dir: URL) throws { try setMode(0o555, dir) }

    /// Files in it can be reached by name, but it cannot be listed.
    private func makeUnlistable(_ dir: URL) throws { try setMode(0o300, dir) }

    /// Nothing in it can be looked at or touched; the files are still there.
    private func makeInaccessible(_ dir: URL) throws { try setMode(0o000, dir) }

    private func makeWritable(_ dir: URL) throws { try setMode(0o755, dir) }

    /// The file cannot be removed, replaced or written, whatever its directory allows.
    private func makeImmutable(_ url: URL) { XCTAssertEqual(chflags(url.path, UInt32(UF_IMMUTABLE)), 0) }
    private func makeMutable(_ url: URL) { XCTAssertEqual(chflags(url.path, 0), 0) }

    private func planURL(for id: UUID) -> URL {
        plansDirectory.appendingPathComponent("\(id.uuidString.lowercased()).plan.json")
    }

    private func markerURL(for id: UUID) -> URL {
        audioDirectory.appendingPathComponent("\(id.uuidString.lowercased()).discarded")
    }

    private func isMarked(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: markerURL(for: id).path)
    }

    private var discards: DiscardedRecordings { DiscardedRecordings(recordingsDirectory: audioDirectory) }

    private func makeQueue(client: any CaptureSyncing = NoNetworkClient()) -> SyncQueue {
        SyncQueue(directory: queueDirectory, client: client, discards: discards)
    }

    private func entryURL(for id: UUID) -> URL {
        queueDirectory.appendingPathComponent("\(id.uuidString.lowercased()).json")
    }

    /// An entry that is transcribed and ready to upload.
    private func enqueueReadyToSend(_ id: UUID, in queue: SyncQueue) async throws {
        try await queue.enqueue(CapturePayload(
            clientId: id, type: .lecture, title: "Ready",
            startedAt: Date(timeIntervalSince1970: 1_000), durationSeconds: 60,
            transcript: TranscriptPayload(fullText: "Lecture.", segments: [], engine: "stub")
        ))
    }

    private func makeFinisher(
        _ queue: SyncQueue, plans: RecordingPlanStore? = nil,
        adopting adoption: CaptureFinisher.Adoption = .lecture
    ) -> CaptureFinisher {
        CaptureFinisher(
            queue: queue, pipeline: PlanStubPipeline(), recordingsDirectory: audioDirectory,
            adopting: adoption, plans: plans
        )
    }

    private func enqueue(_ id: UUID, in queue: SyncQueue) async throws {
        try await queue.enqueueAwaitingTranscription(CapturePayload(
            clientId: id, type: .lecture, title: "Waiting",
            startedAt: Date(timeIntervalSince1970: 1_000), durationSeconds: 60,
            transcript: .notYetTranscribed
        ))
    }

    private func queuedIds(_ queue: SyncQueue) async -> [UUID] {
        await queue.pending().map(\.payload.clientId)
    }

    /// Two ids whose audio files sort in this order, so adoption reaches `first` first.
    private func orderedIds() -> (first: UUID, second: UUID) {
        let pair = [UUID(), UUID()].sorted { $0.uuidString.lowercased() < $1.uuidString.lowercased() }
        return (pair[0], pair[1])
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

    // MARK: - The plan store when the disk refuses

    /// Review finding 4: the first plan was written, the update could be neither written nor
    /// unlinked (the directory refuses both). After a restart the superseded plan was still read.
    /// It is emptied in place instead, so a later process finds no plan.
    func testASupersededPlanDoesNotSurviveARestartWhenWriteAndUnlinkFail() throws {
        let id = UUID()
        let store = RecordingPlanStore(directory: plansDirectory)
        try store.save(CapturePlan(title: "Optics", filing: .folder("folder-a")), for: id)

        try makeReadOnly(plansDirectory)
        XCTAssertThrowsError(
            try store.save(CapturePlan(title: "Optics", filing: .folder("folder-b")), for: id)
        ) { error in
            XCTAssertEqual((error as? RecordingPlanStore.SaveFailure)?.olderPlanRemains, false)
        }
        XCTAssertNil(RecordingPlanStore(directory: plansDirectory).plan(for: id))
        XCTAssertEqual(store.plan(for: id)?.filing, .folder("folder-b"), "this process keeps the newest")
    }

    /// The one case no store can close: the file can be neither replaced, removed nor emptied.
    /// The save says so, and this process still files under the newest choice.
    func testAnOlderPlanThatCannotBeChangedAtAllIsReported() throws {
        let id = UUID()
        let store = RecordingPlanStore(directory: plansDirectory)
        try store.save(CapturePlan(title: "Optics", filing: .folder("folder-a")), for: id)
        makeImmutable(planURL(for: id))
        defer { makeMutable(planURL(for: id)) }

        XCTAssertThrowsError(
            try store.save(CapturePlan(title: "Optics", filing: .folder("folder-b")), for: id)
        ) { error in
            XCTAssertEqual((error as? RecordingPlanStore.SaveFailure)?.olderPlanRemains, true)
        }
        XCTAssertEqual(store.plan(for: id)?.filing, .folder("folder-b"))
        XCTAssertFalse(store.remove(for: id), "a removal that did not happen is reported")
    }

    /// Cannot write at all (no plan on disk yet): the save throws, nothing is left behind.
    func testAFirstSaveThatCannotBeWrittenLeavesNoPlanOnDisk() throws {
        let id = UUID()
        try FileManager.default.createDirectory(at: plansDirectory, withIntermediateDirectories: true)
        try makeReadOnly(plansDirectory)
        let store = RecordingPlanStore(directory: plansDirectory)
        XCTAssertThrowsError(try store.save(CapturePlan(title: "Optics"), for: id))
        XCTAssertEqual(store.plan(for: id), CapturePlan(title: "Optics"))
        XCTAssertNil(RecordingPlanStore(directory: plansDirectory).plan(for: id))
    }

    /// A removal the directory refuses still leaves nothing a later process can read.
    func testARemovalTheDirectoryRefusesStillInvalidatesThePlan() throws {
        let id = UUID()
        let store = RecordingPlanStore(directory: plansDirectory)
        try store.save(CapturePlan(title: "Optics", filing: .folder("f")), for: id)
        try makeReadOnly(plansDirectory)
        XCTAssertTrue(store.remove(for: id))
        XCTAssertNil(store.plan(for: id))
        XCTAssertNil(RecordingPlanStore(directory: plansDirectory).plan(for: id))
    }

    /// Cannot read, half a file, an empty file: each reads as no plan, never as an error and never
    /// as some other plan.
    func testAPlanThatCannotBeReadOrDecodedIsNoPlan() throws {
        let unreadable = UUID(), torn = UUID(), empty = UUID()
        let store = RecordingPlanStore(directory: plansDirectory)
        for id in [unreadable, torn, empty] {
            try store.save(CapturePlan(title: "Optics", filing: .folder("f")), for: id)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: planURL(for: unreadable).path)
        let whole = try Data(contentsOf: planURL(for: torn))
        try whole.prefix(whole.count / 2).write(to: planURL(for: torn))
        try Data().write(to: planURL(for: empty))

        let relaunched = RecordingPlanStore(directory: plansDirectory)
        XCTAssertNil(relaunched.plan(for: unreadable))
        XCTAssertNil(relaunched.plan(for: torn))
        XCTAssertNil(relaunched.plan(for: empty))
    }

    /// A recording whose plan cannot be read is still adopted, under the suggested name. Losing
    /// the folder choice is the price of not losing the recording.
    func testAnOrphanWhosePlanCannotBeReadIsStillAdopted() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        try RecordingPlanStore(directory: plansDirectory)
            .save(CapturePlan(title: "Optics", filing: .folder("f")), for: id)
        try Data("{".utf8).write(to: planURL(for: id))

        let queue = makeQueue()
        let adopted = await makeFinisher(queue, plans: RecordingPlanStore(directory: plansDirectory))
            .adoptOrphans()
        XCTAssertEqual(adopted, [id])
        let entry = await queue.pending().first
        XCTAssertEqual(entry?.filing, .unchanged)
        XCTAssertFalse(entry?.payload.title.isEmpty ?? true)
    }

    // MARK: - Pruning

    /// A plan an earlier process left for a recording with no audio creates nothing and is
    /// removed. A plan for audio that is still there stays.
    func testPlansLeftForRecordingsWithNoAudioArePruned() async throws {
        let planOnly = UUID()
        let live = UUID()
        _ = try writeAudio(for: live)
        let earlier = RecordingPlanStore(directory: plansDirectory)
        try earlier.save(CapturePlan(title: "Never recorded"), for: planOnly)
        try earlier.save(CapturePlan(title: "Live", filing: .folder("f")), for: live)

        // A new process.
        let adopted = await makeFinisher(makeQueue(), plans: RecordingPlanStore(directory: plansDirectory))
            .adoptOrphans(excluding: [live])

        XCTAssertTrue(adopted.isEmpty)
        let reread = RecordingPlanStore(directory: plansDirectory)
        XCTAssertNil(reread.plan(for: planOnly))
        XCTAssertFalse(FileManager.default.fileExists(atPath: planURL(for: planOnly).path))
        XCTAssertEqual(reread.plan(for: live), CapturePlan(title: "Live", filing: .folder("f")))
    }

    /// Review finding 3, first half: the audio listing was taken before an await, so a plan saved
    /// meanwhile (for a recording that started after the listing) was pruned as having no audio.
    /// A plan this process saved is never pruned, whatever any listing says.
    func testAPlanThisProcessSavedIsNeverPruned() async throws {
        let id = UUID()
        let plans = RecordingPlanStore(directory: plansDirectory)
        try plans.save(CapturePlan(title: "Just started", filing: .folder("f")), for: id)

        _ = await makeFinisher(makeQueue(), plans: plans).adoptOrphans()

        XCTAssertEqual(
            RecordingPlanStore(directory: plansDirectory).plan(for: id),
            CapturePlan(title: "Just started", filing: .folder("f"))
        )
    }

    /// Review finding 3, second half: an unreadable recordings directory was read as "no audio",
    /// and every plan was pruned. Not being able to look is not absence.
    func testAnUnreadableRecordingsDirectoryPrunesNothing() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        try RecordingPlanStore(directory: plansDirectory)
            .save(CapturePlan(title: "Optics", filing: .folder("f")), for: id)
        let relaunched = RecordingPlanStore(directory: plansDirectory)
        let finisher = makeFinisher(makeQueue(), plans: relaunched)

        for refuse in [makeUnlistable, makeInaccessible] {
            try refuse(audioDirectory)
            let adopted = await finisher.adoptOrphans()
            try makeWritable(audioDirectory)
            XCTAssertTrue(adopted.isEmpty)
            XCTAssertEqual(
                RecordingPlanStore(directory: plansDirectory).plan(for: id),
                CapturePlan(title: "Optics", filing: .folder("f"))
            )
        }
        // The check itself, with the directory inaccessible: no audio is not confirmed.
        try makeInaccessible(audioDirectory)
        relaunched.prune(whereAudioIsConfirmedAbsent: { id in
            RecordingFile.possibleURLs(for: id, in: self.audioDirectory)
                .allSatisfy(ConfirmedAbsence.isConfirmed(of:))
        })
        try makeWritable(audioDirectory)
        XCTAssertNotNil(RecordingPlanStore(directory: plansDirectory).plan(for: id))

        // Once it can be read again the recording is adopted under its plan: nothing was lost.
        let queue = makeQueue()
        let adopted = await makeFinisher(queue, plans: relaunched).adoptOrphans()
        XCTAssertEqual(adopted, [id])
        let entry = await queue.pending().first
        XCTAssertEqual(entry?.filing, .folder("f"))
    }

    /// Plans that cannot be listed, or cannot be removed, are left alone without harm.
    func testPruningThatCannotListOrRemoveLeavesPlansAlone() throws {
        let id = UUID()
        try RecordingPlanStore(directory: plansDirectory).save(CapturePlan(title: "Optics"), for: id)
        let relaunched = RecordingPlanStore(directory: plansDirectory)

        try makeUnlistable(plansDirectory)
        relaunched.prune(whereAudioIsConfirmedAbsent: { _ in true })
        try makeReadOnly(plansDirectory)
        relaunched.prune(whereAudioIsConfirmedAbsent: { _ in true })
        try makeWritable(plansDirectory)
        XCTAssertEqual(relaunched.plan(for: id), CapturePlan(title: "Optics"))

        relaunched.prune(whereAudioIsConfirmedAbsent: { _ in false })
        XCTAssertEqual(relaunched.plan(for: id), CapturePlan(title: "Optics"))
        relaunched.prune(whereAudioIsConfirmedAbsent: { _ in true })
        XCTAssertNil(relaunched.plan(for: id))
    }

    // MARK: - Discard markers

    func testFinishingADiscardRemovesTheAudioAndTheMarker() throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        try discards.mark(id)
        XCTAssertTrue(isMarked(id))
        XCTAssertEqual(DiscardedRecordings.marked(in: try FileManager.default.contentsOfDirectory(atPath: audioDirectory.path)), [id])
        XCTAssertNil(RecordingFile.clientId(forFileName: markerURL(for: id).lastPathComponent),
                     "a marker is never mistaken for audio")

        XCTAssertEqual(discards.finish(id), .complete)
        XCTAssertNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertFalse(isMarked(id))
        XCTAssertEqual(discards.finish(id), .complete, "repeating a finished discard is harmless")
    }

    /// Cannot write the marker: the discard is refused, and the audio is untouched.
    func testAMarkerThatCannotBeWrittenRefusesTheDiscard() throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        try makeReadOnly(audioDirectory)
        XCTAssertThrowsError(try discards.mark(id))
        try makeWritable(audioDirectory)
        XCTAssertFalse(isMarked(id))
        XCTAssertNotNil(RecordingFile.existingURL(for: id, in: audioDirectory))
    }

    /// The unlink after a discard failed (or the app died first), so the audio survived, and the
    /// next adoption brought the discarded recording back.
    func testADiscardedRecordingWhoseAudioSurvivedIsNeverAdopted() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        try discards.mark(id)

        // The unlink fails: the recordings directory cannot be written.
        try makeReadOnly(audioDirectory)
        XCTAssertEqual(discards.finish(id), .audioRemains)
        let queue = makeQueue()
        let finisher = makeFinisher(queue)
        var adopted = await finisher.adoptOrphans()
        XCTAssertTrue(adopted.isEmpty)
        var pending = await queue.pending()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertTrue(isMarked(id), "the marker stays until the audio is really gone")

        // A later pass, once the file can be removed, finishes the discard and drops the marker.
        try makeWritable(audioDirectory)
        adopted = await finisher.adoptOrphans()
        XCTAssertTrue(adopted.isEmpty)
        pending = await queue.pending()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertFalse(isMarked(id))
    }

    /// Review finding 1: markers that could not be listed were read as "no markers", and the
    /// discarded recording was adopted. The markers are now in the same listing as the audio:
    /// when it cannot be read, nothing is adopted and nothing is deleted; when it can, a
    /// recording that is not discarded is adopted (not lost) and the discarded one is not.
    func testWhenTheMarkersCannotBeListedNothingIsAdoptedOrDeleted() async throws {
        let discarded = UUID(), orphan = UUID()
        _ = try writeAudio(for: discarded)
        _ = try writeAudio(for: orphan)
        try discards.mark(discarded)
        let queue = makeQueue()
        let finisher = makeFinisher(queue)

        for refuse in [makeUnlistable, makeInaccessible] {
            try refuse(audioDirectory)
            let adopted = await finisher.adoptOrphans()
            try makeWritable(audioDirectory)
            XCTAssertTrue(adopted.isEmpty)
            let ids = await queuedIds(queue)
            XCTAssertTrue(ids.isEmpty)
            XCTAssertTrue(isMarked(discarded))
            XCTAssertNotNil(RecordingFile.existingURL(for: orphan, in: audioDirectory))
        }

        let adopted = await finisher.adoptOrphans()
        XCTAssertEqual(adopted, [orphan])
        XCTAssertNil(RecordingFile.existingURL(for: discarded, in: audioDirectory))
        XCTAssertFalse(isMarked(discarded))
    }

    /// Review finding 2: audio that could not be looked at was read as gone, and its marker was
    /// cleared while the file still existed.
    func testAMarkerIsKeptWhileItsAudioCannotBeReached() throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        try discards.mark(id)

        try makeInaccessible(audioDirectory)
        let outcome = discards.finish(id)
        try makeWritable(audioDirectory)

        XCTAssertEqual(outcome, .audioRemains)
        XCTAssertNotNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertTrue(isMarked(id), "marker cleared while the audio still exists")
    }

    /// An audio file that cannot be deleted in a directory that otherwise works.
    func testAMarkerIsKeptWhileItsAudioCannotBeDeleted() async throws {
        let id = UUID()
        let audio = try writeAudio(for: id)
        try discards.mark(id)
        makeImmutable(audio)

        XCTAssertEqual(discards.finish(id), .audioRemains)
        XCTAssertTrue(isMarked(id))
        let adopted = await makeFinisher(makeQueue()).adoptOrphans()
        XCTAssertTrue(adopted.isEmpty)
        XCTAssertTrue(isMarked(id))

        makeMutable(audio)
        XCTAssertEqual(discards.finish(id), .complete)
    }

    /// Review finding 2, second half: a marker that could not be removed was reported as a
    /// completed discard. It is reported as what it is, never adopts anything, and is retried.
    func testAMarkerThatCannotBeRemovedIsReportedAndRetried() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        try discards.mark(id)
        makeImmutable(markerURL(for: id))

        XCTAssertEqual(discards.finish(id), .markerRemains)
        XCTAssertNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertTrue(isMarked(id))

        makeMutable(markerURL(for: id))
        let queue = makeQueue()
        let adopted = await makeFinisher(queue).adoptOrphans()
        XCTAssertTrue(adopted.isEmpty)
        XCTAssertFalse(isMarked(id), "a marker left with no audio is cleared on the next pass")
    }

    /// Killed between the marker and anything else, and between the audio and the marker.
    func testAnInterruptedLiveDiscardIsFinishedOnTheNextPass() async throws {
        let markedOnly = UUID(), audioAlreadyGone = UUID()
        _ = try writeAudio(for: markedOnly)
        try discards.mark(markedOnly)
        try discards.mark(audioAlreadyGone)
        let plans = RecordingPlanStore(directory: plansDirectory)
        try RecordingPlanStore(directory: plansDirectory)
            .save(CapturePlan(title: "Discarded", filing: .folder("f")), for: markedOnly)

        let queue = makeQueue()
        let adopted = await makeFinisher(queue, plans: plans).adoptOrphans()

        XCTAssertTrue(adopted.isEmpty)
        let ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)
        XCTAssertNil(RecordingFile.existingURL(for: markedOnly, in: audioDirectory))
        XCTAssertFalse(isMarked(markedOnly))
        XCTAssertFalse(isMarked(audioAlreadyGone))
        XCTAssertNil(RecordingPlanStore(directory: plansDirectory).plan(for: markedOnly))
    }

    /// A marker that appears between the first listing and the act: the second orphan is
    /// discarded while the first is being adopted. Each is decided from a listing taken
    /// immediately before its own entry is written.
    func testARecordingMarkedWhileAnotherIsBeingAdoptedIsNotAdopted() async throws {
        let (first, second) = orderedIds()
        _ = try writeAudio(for: first)
        _ = try writeAudio(for: second)
        let discards = self.discards
        let adoption = CaptureFinisher.Adoption(type: .lecture, source: .ios) { _ in
            try? discards.mark(second)
            return "Recovered"
        }
        let queue = makeQueue()
        let finisher = makeFinisher(queue, adopting: adoption)

        let adopted = await finisher.adoptOrphans()
        XCTAssertEqual(adopted, [first])
        let ids = await queuedIds(queue)
        XCTAssertEqual(ids, [first])

        _ = await finisher.adoptOrphans()
        XCTAssertNil(RecordingFile.existingURL(for: second, in: audioDirectory))
    }

    /// Audio that disappears between the first listing and the act gets no entry.
    func testAudioThatDisappearsWhileAnotherIsBeingAdoptedGetsNoEntry() async throws {
        let (first, second) = orderedIds()
        _ = try writeAudio(for: first)
        let secondAudio = try writeAudio(for: second)
        let adoption = CaptureFinisher.Adoption(type: .lecture, source: .ios) { _ in
            try? FileManager.default.removeItem(at: secondAudio)
            return "Recovered"
        }
        let queue = makeQueue()
        let adopted = await makeFinisher(queue, adopting: adoption).adoptOrphans()
        XCTAssertEqual(adopted, [first])
        let ids = await queuedIds(queue)
        XCTAssertEqual(ids, [first])
    }

    // MARK: - Discarding a recording that is waiting in the outbox

    func testDiscardingAWaitingRecordingRemovesItsEntryAudioAndMarker() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let queue = makeQueue()
        try await enqueue(id, in: queue)
        let finisher = makeFinisher(queue)

        try await finisher.discardWaiting(id)

        var ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)
        XCTAssertNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertFalse(isMarked(id))
        let adopted = await finisher.adoptOrphans()
        XCTAssertTrue(adopted.isEmpty)
        ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)
    }

    /// The same class of bug as the live discard: the entry went, the audio would not, and the
    /// next adoption brought the discarded recording back.
    func testAWaitingDiscardWhoseAudioWillNotGoNeverComesBack() async throws {
        let id = UUID()
        let audio = try writeAudio(for: id)
        let queue = makeQueue()
        try await enqueue(id, in: queue)
        let finisher = makeFinisher(queue)
        makeImmutable(audio)

        try await finisher.discardWaiting(id)
        var ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)
        XCTAssertTrue(isMarked(id))

        var adopted = await finisher.adoptOrphans()
        XCTAssertTrue(adopted.isEmpty, "a discarded waiting recording was adopted again")
        ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)

        makeMutable(audio)
        adopted = await finisher.adoptOrphans()
        XCTAssertTrue(adopted.isEmpty)
        XCTAssertNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertFalse(isMarked(id))
    }

    /// Cannot write the marker: nothing is removed, the recording stays in the outbox.
    func testAWaitingDiscardThatCannotBeMarkedRemovesNothing() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let queue = makeQueue()
        try await enqueue(id, in: queue)
        let finisher = makeFinisher(queue)

        try makeReadOnly(audioDirectory)
        do {
            try await finisher.discardWaiting(id)
            XCTFail("the discard went ahead without its marker")
        } catch {}
        try makeWritable(audioDirectory)

        let ids = await queuedIds(queue)
        XCTAssertEqual(ids, [id])
        XCTAssertNotNil(RecordingFile.existingURL(for: id, in: audioDirectory))
    }

    /// Killed between the marker and the entry's removal: the marker is the commit, so the next
    /// pass (adoption, or the step before a drain) finishes the discard rather than sending it.
    func testAWaitingDiscardKilledAfterItsMarkerIsFinishedBeforeAnythingIsSent() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let queue = makeQueue()
        try await enqueue(id, in: queue)
        try discards.mark(id)

        await makeFinisher(queue).completeDiscards()

        let ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)
        XCTAssertNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertFalse(isMarked(id))
    }

    /// An outbox entry that cannot be removed keeps the marker (and the audio) for the next pass:
    /// the marker never goes while something of the recording could still come back.
    func testTheMarkerStaysWhileTheOutboxEntryCannotBeRemoved() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let queue = makeQueue()
        try await enqueue(id, in: queue)
        let finisher = makeFinisher(queue)

        try makeReadOnly(queueDirectory)
        try await finisher.discardWaiting(id)
        XCTAssertTrue(isMarked(id))
        var ids = await queuedIds(queue)
        XCTAssertEqual(ids, [id])

        try makeWritable(queueDirectory)
        await finisher.completeDiscards()
        ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)
        XCTAssertNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertFalse(isMarked(id))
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

    // MARK: - The marker and the upload queue (second review)

    /// Reproduction 1: the marker was committed, the entry could not be unlinked, and a fresh
    /// drain uploaded the discarded recording.
    func testADrainNeverSendsAMarkedRecordingWhoseEntryCouldNotBeRemoved() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let client = RecordingClient()
        let queue = makeQueue(client: client)
        try await enqueueReadyToSend(id, in: queue)

        try makeReadOnly(queueDirectory)
        let outcome = try await queue.discard(id)
        XCTAssertEqual(outcome, .entryRemains)
        XCTAssertTrue(isMarked(id))
        XCTAssertNotNil(RecordingFile.existingURL(for: id, in: audioDirectory), "audio waits for the entry")

        _ = await queue.drain()
        XCTAssertEqual(client.uploads, 0, "a discarded recording was uploaded")
        try makeWritable(queueDirectory)
        _ = await makeQueue(client: client).drain()  // a fresh queue, as after a relaunch
        XCTAssertEqual(client.uploads, 0, "a discarded recording was uploaded")

        await queue.completeDiscards()
        let ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)
        XCTAssertNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertFalse(isMarked(id))
    }

    /// Reproduction 2: the recording was discarded while its upload was in flight (entry, audio
    /// and marker all gone), and the failed upload then wrote its entry back.
    func testAFailedUploadNeverRecreatesAnEntryDiscardedWhileItWasInFlight() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let client = RecordingClient(holdingUploads: true)
        let queue = makeQueue(client: client)
        try await enqueueReadyToSend(id, in: queue)

        let drain = Task { await queue.drain() }
        await client.waitUntilHeld()
        let outcome = try await queue.discard(id)
        XCTAssertEqual(outcome, .complete)
        var ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)

        client.release()
        _ = await drain.value
        ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty, "the failed upload wrote a discarded recording back")
        XCTAssertFalse(FileManager.default.fileExists(atPath: entryURL(for: id).path))
        let adopted = await makeFinisher(queue).adoptOrphans()
        XCTAssertTrue(adopted.isEmpty)
    }

    /// The same boundary without markers (the Mac, and the base behaviour): a removed entry is
    /// not written back by the upload that was in flight.
    func testAFailedUploadNeverRecreatesARemovedEntryWithoutMarkers() async throws {
        let id = UUID()
        let client = RecordingClient(holdingUploads: true)
        let queue = SyncQueue(directory: queueDirectory, client: client)
        try await enqueueReadyToSend(id, in: queue)
        let drain = Task { await queue.drain() }
        await client.waitUntilHeld()
        await queue.remove(id)
        client.release()
        _ = await drain.value
        let ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)
    }

    /// A failed upload of a recording that was not discarded still records its attempt.
    func testAFailedUploadStillRecordsItsAttemptOnAnEntryThatIsThere() async throws {
        let id = UUID()
        let client = RecordingClient()
        let queue = makeQueue(client: client)
        try await enqueueReadyToSend(id, in: queue)
        _ = await queue.drain()
        XCTAssertEqual(client.uploads, 1)
        let entry = await queue.pending().first
        XCTAssertEqual(entry?.failureCount, 1)
    }

    /// Reproduction 3: an entry that could be neither removed nor read was taken for absent, so
    /// the audio and the marker went while the entry was still on disk.
    func testAnEntryThatCannotBeReadOrRemovedKeepsTheMarker() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let queue = makeQueue()
        try await enqueueReadyToSend(id, in: queue)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: entryURL(for: id).path)
        try makeReadOnly(queueDirectory)
        var ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty, "fixture: the entry does not decode, so pending() cannot see it")

        let outcome = try await queue.discard(id)
        XCTAssertEqual(outcome, .entryRemains)
        XCTAssertTrue(isMarked(id))
        XCTAssertNotNil(RecordingFile.existingURL(for: id, in: audioDirectory))

        try makeWritable(queueDirectory)
        await queue.completeDiscards()
        XCTAssertFalse(FileManager.default.fileExists(atPath: entryURL(for: id).path))
        XCTAssertNil(RecordingFile.existingURL(for: id, in: audioDirectory))
        XCTAssertFalse(isMarked(id))
        ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)
    }

    /// Reproduction 3, adoption side: an entry that exists but cannot be read is still an entry.
    /// Adoption must not overwrite it with an invented one.
    func testAdoptionNeverOverwritesAnEntryItCannotRead() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        let queue = makeQueue()
        try await enqueueReadyToSend(id, in: queue)
        let original = try Data(contentsOf: entryURL(for: id))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: entryURL(for: id).path)

        let adopted = await makeFinisher(queue).adoptOrphans()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: entryURL(for: id).path)

        XCTAssertTrue(adopted.isEmpty)
        XCTAssertEqual(try Data(contentsOf: entryURL(for: id)), original)
        let entry = await queue.pending().first
        XCTAssertEqual(entry?.payload.title, "Ready")
    }

    /// The enqueue boundary: no entry is ever written for a marked recording, by either enqueue
    /// or by adoption, and an unmarked one is written as before.
    func testNoEntryIsWrittenForAMarkedRecording() async throws {
        let id = UUID()
        let audio = try writeAudio(for: id)
        try discards.mark(id)
        let queue = makeQueue()
        let payload = CapturePayload(
            clientId: id, type: .lecture, title: "Discarded",
            startedAt: Date(timeIntervalSince1970: 1_000), durationSeconds: 60,
            transcript: .notYetTranscribed
        )
        do { try await queue.enqueueAwaitingTranscription(payload); XCTFail("written") }
        catch { XCTAssertTrue(error is SyncQueue.DiscardedRecordingError) }
        do { try await queue.enqueue(payload); XCTFail("written") }
        catch { XCTAssertTrue(error is SyncQueue.DiscardedRecordingError) }
        let adoptedMarked = try await queue.adopt(payload, filing: .unchanged, audio: audio)
        XCTAssertFalse(adoptedMarked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: entryURL(for: id).path))

        // Adoption also needs the audio to be there at the moment of the write.
        let gone = UUID()
        let gonePayload = CapturePayload(
            clientId: gone, type: .lecture, title: "Gone",
            startedAt: Date(timeIntervalSince1970: 1_000), durationSeconds: 60,
            transcript: .notYetTranscribed
        )
        let adoptedGone = try await queue.adopt(
            gonePayload, filing: .unchanged,
            audio: RecordingFile.url(for: gone, in: audioDirectory)
        )
        XCTAssertFalse(adoptedGone)
        let ids = await queuedIds(queue)
        XCTAssertTrue(ids.isEmpty)
    }

    /// Finding 4 of the second review: `mark` threw after an fsync failure even when the marker
    /// could not be taken back, so the caller was told "not discarded" about a recording the
    /// next pass would delete. It returns exactly when the marker stands.
    func testMarkReturnsExactlyWhenTheMarkerStands() throws {
        let takenBack = UUID(), stuck = UUID()
        XCTAssertThrowsError(
            try discards.mark(takenBack, sync: { _ in errno = EIO; return -1 }, takeBack: ConfirmedAbsence.unlink)
        )
        XCTAssertEqual(discards.state(of: takenBack), .unmarked)

        XCTAssertNoThrow(
            try discards.mark(stuck, sync: { _ in errno = EIO; return -1 }, takeBack: { _ in false })
        )
        XCTAssertEqual(discards.state(of: stuck), .marked)
    }

    /// The marker's three answers: there, confirmed not there, could not look.
    func testAMarkerThatCannotBeLookedAtIsNotReadAsAbsent() async throws {
        let id = UUID()
        _ = try writeAudio(for: id)
        try discards.mark(id)
        XCTAssertEqual(discards.state(of: id), .marked)
        XCTAssertEqual(discards.state(of: UUID()), .unmarked)
        try makeInaccessible(audioDirectory)
        XCTAssertEqual(discards.state(of: id), .unknown)
        XCTAssertNil(discards.markedNow())

        // Could not look: a drain defers rather than sends.
        let client = RecordingClient()
        let queue = makeQueue(client: client)
        try await enqueueReadyToSend(UUID(), in: queue)
        _ = await queue.drain()
        try makeWritable(audioDirectory)
        XCTAssertEqual(client.uploads, 0)
        _ = await queue.drain()
        XCTAssertEqual(client.uploads, 1, "and sends once it can see there is no marker")
    }

    /// The live-adoption window is the base's: only audio that existed when adoption was entered
    /// is considered, so a recording that starts while adoption is suspended is not a candidate.
    func testARecordingThatStartsDuringAdoptionIsNotAdopted() async throws {
        let orphan = UUID(), startedMeanwhile = UUID()
        _ = try writeAudio(for: orphan)
        let audioDirectory = self.audioDirectory!
        let adoption = CaptureFinisher.Adoption(type: .lecture, source: .ios) { _ in
            let url = audioDirectory.appendingPathComponent("\(startedMeanwhile.uuidString.lowercased()).caf")
            try? Data("audio".utf8).write(to: url)
            return "Recovered"
        }
        let queue = makeQueue()
        let adopted = await makeFinisher(queue, adopting: adoption).adoptOrphans()
        XCTAssertEqual(adopted, [orphan])
    }
}
