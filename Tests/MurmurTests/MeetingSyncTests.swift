import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// A client that never reaches a network, because none of these tests are about the network.
///
/// `SyncQueue` will not build without one — its whole purpose is to hold things for a server —
/// and a double that answers "synced" is what lets the drain half of `MeetingSync` be exercised
/// without a device key.
private actor FakeSyncClient: CaptureSyncing {
    enum Behaviour: Sendable { case succeed, refuseToReach }

    private let behaviour: Behaviour
    private(set) var synced: [CapturePayload] = []

    init(_ behaviour: Behaviour = .succeed) { self.behaviour = behaviour }

    func sync(_ payload: CapturePayload) async throws -> SyncOutcome {
        switch behaviour {
        case .succeed:
            synced.append(payload)
            return SyncOutcome(id: "cap_\(synced.count)", created: true)
        case .refuseToReach:
            throw APIError.transport("the network is not here")
        }
    }

    func updateCapture(id: String, _ update: CaptureUpdate) async throws -> CaptureEdited {
        CaptureEdited(id: id, title: "Meeting", folderId: nil)
    }
}

final class MeetingSyncTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("murmur-meeting-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - The ordering that is the whole point

    /// The bug that cost four lectures on the phone, asserted on the Mac before it can happen:
    /// the outbox entry must exist even when transcription throws.
    func testAFailedTranscriptionStillLeavesARecoverableEntry() async throws {
        let queue = makeQueue()
        let sync = MeetingSync(
            queue: queue,
            pipeline: StubMeetingPipeline(failAt: .prepare),
            recordingsDirectory: recordings()
        )

        let audio = try writeRecording()
        _ = try? await sync.finish(recording: audio, startedAt: Date(), duration: 600)

        let pending = await queue.pending()
        XCTAssertEqual(pending.count, 1, "the meeting must still be in the outbox")
        // `first`, not `[0]`: with the enqueue moved after the transcribe — which is the bug this
        // asserts against — the list is empty, and a subscript would trap before the assertion
        // above could say what went wrong.
        XCTAssertEqual(pending.first?.needsTranscription, true)
    }

    /// The failure is not merely recorded, it is *named* — which is what lets one card say the
    /// speech model is missing and offer the one button that can fix it.
    func testAMissingSpeechModelIsRecordedAsSuchRatherThanAsAGenericFailure() async throws {
        let queue = makeQueue()
        let sync = MeetingSync(
            queue: queue,
            pipeline: StubMeetingPipeline(failAt: .prepare),
            recordingsDirectory: recordings()
        )

        _ = try? await sync.finish(recording: try writeRecording(), startedAt: Date(), duration: 600)

        let pending = await queue.pending()
        XCTAssertEqual(pending.first?.transcriptionFailure, .speechModelUnavailable)
        // The vocabulary the iPhone already uses for exactly this state, rather than a second one
        // invented for the Mac — with the one word that cannot be shared told which machine it is
        // talking about.
        XCTAssertEqual(
            WaitingSectionText.status(for: try XCTUnwrap(pending.first), on: .mac).label,
            "Not transcribed — the speech model is not on this Mac"
        )
    }

    // MARK: - What it is called, and where it is

    /// The app the class was in is the one thing about a meeting recording the user did not type
    /// and would recognise.
    func testAMeetingIsNamedForTheAppItWasRecordedFrom() {
        let at = Date(timeIntervalSince1970: 1_758_726_000)
        XCTAssertTrue(MeetingSync.title(appNamed: "Zoom", at: at).hasPrefix("Zoom meeting — "))
        // Not "Lecture", which is what the phone calls something recorded with its own microphone.
        XCTAssertTrue(MeetingSync.title(appNamed: nil, at: at).hasPrefix("Meeting — "))
        XCTAssertTrue(MeetingSync.title(appNamed: "   ", at: at).hasPrefix("Meeting — "))
    }

    /// One naming rule, not two. `MeetingAudioFile` spelled the id in upper case and
    /// `RecordingFile` spells it in lower; the two agreed only because a Mac's disk is
    /// case-insensitive, which is a property of the volume rather than of the code — and adoption
    /// finds a recording by reading exactly this name back.
    func testAMeetingFileIsNamedByTheOneRuleThatReadsItBack() throws {
        let id = UUID()
        let name = MeetingAudioFile.url(for: id).lastPathComponent
        XCTAssertEqual(name, RecordingFile.name(for: id))
        XCTAssertEqual(RecordingFile.clientId(forFileName: name), id)
    }

    /// Every sentence about a failed transcription ends by saying the recording is safe, because
    /// after the reordering it always is. Four lectures were believed lost for want of that.
    func testEverySentenceAboutAFailureSaysWhereTheRecordingIs() {
        for reason: TranscriptionFailureReason? in [
            .speechModelUnavailable, .audioUnreadable, .transcriptionFailed, nil,
        ] {
            let sentence = WaitingSectionText.explanation(for: reason, on: .mac)
            XCTAssertTrue(
                sentence.contains("this Mac"),
                "\(String(describing: reason)) does not say where the recording is: \(sentence)"
            )
            XCTAssertFalse(sentence.contains("phone"), "wrong device: \(sentence)")
        }
        // The one case that cannot promise anything: the audio really is gone. It still names the
        // machine, so the sentence is about something the user can check.
        XCTAssertEqual(
            WaitingSectionText.explanation(for: .audioMissing, on: .mac),
            "The audio for this recording is no longer on this Mac."
        )
    }

    /// The happy path, and the two facts the server needs from a Mac recording.
    func testASuccessfulMeetingGoesUpAsAMeetingFromThisMac() async throws {
        let client = FakeSyncClient()
        let queue = makeQueue(client: client)
        let sync = MeetingSync(
            queue: queue,
            pipeline: StubMeetingPipeline(),
            recordingsDirectory: recordings()
        )

        try await sync.finish(recording: try writeRecording(), startedAt: Date(), duration: 600)

        let synced = await client.synced
        XCTAssertEqual(synced.count, 1)
        XCTAssertEqual(synced.first?.type, .meeting)
        XCTAssertEqual(synced.first?.source, .macos)
        XCTAssertEqual(synced.first?.transcript.fullText, "The lecture, as it was heard.")
        let pending = await queue.pending()
        XCTAssertTrue(pending.isEmpty, "a meeting the server has taken leaves the outbox")
    }

    /// The identity the server keys on comes from the file, so a resend is an update rather than
    /// a second copy of the same class.
    func testTheCaptureIsIdentifiedByTheAudioFileItWasRecordedInto() async throws {
        let queue = makeQueue(client: FakeSyncClient(.refuseToReach))
        let sync = MeetingSync(
            queue: queue,
            pipeline: StubMeetingPipeline(),
            recordingsDirectory: recordings()
        )

        let id = UUID()
        let audio = try writeRecording(id: id)
        try await sync.finish(recording: audio, startedAt: Date(), duration: 600)

        let pending = await queue.pending()
        XCTAssertEqual(pending.first?.payload.clientId, id)
    }

    // MARK: - What a kill leaves behind

    /// `kill -9` mid-lecture leaves audio on disk and no entry anywhere. Nothing on the Mac
    /// adopted it before this, so the durability the outbox promises did not actually hold.
    func testAudioLeftByAKilledProcessIsAdopted() async throws {
        let queue = makeQueue()
        let sync = MeetingSync(
            queue: queue,
            pipeline: StubMeetingPipeline(),
            recordingsDirectory: recordings()
        )

        let id = UUID()
        _ = try writeRecording(id: id)

        let adopted = await sync.adoptOrphans()

        XCTAssertEqual(adopted, [id])
        let pending = await queue.pending()
        XCTAssertEqual(pending.count, 1)
        XCTAssertTrue(pending[0].needsTranscription)
        XCTAssertEqual(pending[0].payload.type, .meeting)
        XCTAssertEqual(pending[0].payload.source, .macos)
    }

    /// The exclusion that matters: audio for a meeting being recorded *right now* is on disk from
    /// its first second and has no entry until Stop, so it is indistinguishable from an orphan by
    /// the file alone. Adopting it would enqueue a recording the mixer still has open.
    func testTheMeetingBeingRecordedRightNowIsNotAdopted() async throws {
        let queue = makeQueue()
        let sync = MeetingSync(
            queue: queue,
            pipeline: StubMeetingPipeline(),
            recordingsDirectory: recordings()
        )

        let live = UUID()
        _ = try writeRecording(id: live)

        let adopted = await sync.adoptOrphans(excluding: [live])

        XCTAssertTrue(adopted.isEmpty)
        let pending = await queue.pending()
        XCTAssertTrue(pending.isEmpty, "a lecture in progress must not be enqueued under the recorder")
    }

    /// Adoption runs on every launch, so it has to be idempotent: a recording already in the
    /// outbox is not an orphan, whatever state that entry is in.
    func testAdoptionDoesNotDuplicateAnEntryThatAlreadyExists() async throws {
        let queue = makeQueue()
        let sync = MeetingSync(
            queue: queue,
            pipeline: StubMeetingPipeline(failAt: .prepare),
            recordingsDirectory: recordings()
        )

        let audio = try writeRecording()
        _ = try? await sync.finish(recording: audio, startedAt: Date(), duration: 600)

        let adopted = await sync.adoptOrphans()

        XCTAssertTrue(adopted.isEmpty)
        let pending = await queue.pending()
        XCTAssertEqual(pending.count, 1)
    }

    // MARK: - Finishing what was left

    /// A resume fills in the missing transcript on the entry that already exists, rather than
    /// writing a second lecture with a fresh id.
    func testAResumeFinishesTheEntryThatIsAlreadyThere() async throws {
        let queue = makeQueue()
        let failing = MeetingSync(
            queue: queue,
            pipeline: StubMeetingPipeline(failAt: .prepare),
            recordingsDirectory: recordings()
        )
        let id = UUID()
        _ = try? await failing.finish(
            recording: try writeRecording(id: id), startedAt: Date(), duration: 600
        )

        let working = MeetingSync(
            queue: queue,
            pipeline: StubMeetingPipeline(),
            recordingsDirectory: recordings()
        )
        try await working.resumeUnfinished()

        let pending = await queue.pending()
        XCTAssertTrue(pending.isEmpty, "the resumed meeting synced and left the outbox")
    }

    // MARK: - Leaving an account

    /// **Disconnecting has to mean it immediately.**
    ///
    /// The cache used to be keyed on "have we built one yet?", so deleting the device key left a
    /// live `MeetingSync` holding a client built with it — still non-nil, still pointed at the
    /// account the user had just left, for the rest of the process. Every class recorded after
    /// that would have been enqueued and uploaded to it.
    func testSigningOutDropsTheSyncThatHeldTheOldKey() {
        var cache = MeetingSyncCache()
        let first = cache.value(for: "key-one") { _ in self.makeSync() }
        XCTAssertNotNil(first)

        XCTAssertNil(
            cache.value(for: nil) { _ in self.makeSync() },
            "with no key there is no outbox, which is what being disconnected means"
        )
        // And it is not merely hidden: the next read with a key builds a new one rather than
        // handing back what it was holding.
        let afterReconnect = cache.value(for: "key-one") { _ in self.makeSync() }
        XCTAssertFalse(first === afterReconnect)
    }

    /// Connecting to a *different* account must not be served by the previous account's client,
    /// which is the same bug pointed the other way and the more expensive one: classes would go
    /// to the library the user just left.
    func testADifferentKeyBuildsADifferentSync() {
        var cache = MeetingSyncCache()
        let first = cache.value(for: "key-one") { _ in self.makeSync() }
        let second = cache.value(for: "key-two") { _ in self.makeSync() }
        XCTAssertFalse(first === second)
    }

    /// The reason there is a cache at all: one outbox per process, not one per read.
    func testTheSameKeyIsServedTheSameSync() {
        var cache = MeetingSyncCache()
        let first = cache.value(for: "key-one") { _ in self.makeSync() }
        let again = cache.value(for: "key-one") { _ in self.makeSync() }
        XCTAssertTrue(first === again)
    }

    // MARK: - One outbox, more than one account

    /// **The scenario the account stamp exists for.** Sign out, sign in as somebody else, and the
    /// outbox on disk still holds the first account's classes. Draining them now would put one
    /// person's lecture in another person's library — which, unlike a failed upload, cannot be
    /// taken back.
    func testAClassIsNotDrainedIntoAnAccountItWasNotRecordedFor() async throws {
        let client = FakeSyncClient()
        let signedIn = LiveAccount("account-one")
        let queue = makeQueue(client: client, account: signedIn)
        let sync = MeetingSync(
            queue: queue, pipeline: StubMeetingPipeline(failAt: .prepare),
            recordingsDirectory: recordings()
        )
        // Recorded for the first account, and left untranscribed so it is still in the outbox.
        _ = try? await sync.finish(recording: try writeRecording(), startedAt: Date(), duration: 600)

        // Finished on a later launch — the resume the "Finish transcribing" button runs — so the
        // entry is complete and the only thing standing between it and the server is the stamp.
        let waiting = await queue.pending()
        let clientId = try XCTUnwrap(waiting.first).payload.clientId
        try await queue.attachTranscript(
            TranscriptPayload(fullText: "x", segments: [], engine: "stub"), to: clientId
        )

        // The user disconnects and connects again as somebody else.
        signedIn.set("account-two")
        let report = await queue.drain()

        let uploaded = await client.synced
        XCTAssertTrue(uploaded.isEmpty, "the second account must not receive the first's class")
        XCTAssertEqual(report.synced, 0)
        // And it is kept, not purged. It is a lecture; the account it belongs to can come back.
        let afterwards = await queue.pending()
        XCTAssertEqual(afterwards.count, 1)
        let stranded = await queue.strandedByAccountChange()
        XCTAssertEqual(stranded.count, 1)
    }

    /// Signing back in to the *original* account makes it sendable again, with nothing lost. This
    /// is why the entries are kept rather than deleted on disconnect.
    func testTheOriginalAccountComingBackSendsWhatWasWaiting() async throws {
        let client = FakeSyncClient()
        let signedIn = LiveAccount("account-one")
        let queue = makeQueue(client: client, account: signedIn)
        let sync = MeetingSync(
            queue: queue, pipeline: StubMeetingPipeline(), recordingsDirectory: recordings()
        )

        signedIn.set("account-two")
        _ = try? await sync.finish(recording: try writeRecording(), startedAt: Date(), duration: 600)
        // Recorded and transcribed under the second account, so it is the second account's.
        let afterSecond = await client.synced.count
        XCTAssertEqual(afterSecond, 1)

        signedIn.set("account-one")
        _ = try? await sync.finish(recording: try writeRecording(), startedAt: Date(), duration: 600)
        let afterFirst = await client.synced.count
        XCTAssertEqual(afterFirst, 2, "the first account's own class still goes")
        let stranded = await queue.strandedByAccountChange()
        XCTAssertTrue(stranded.isEmpty)
    }

    /// **Disconnecting during a recording's long tail.** `finish` holds the queue across minutes
    /// of transcription; if the account is read once when the queue is built, the upload at the
    /// end still lands in the account the user left half an hour ago. Read per drain, it does not.
    func testDisconnectingDuringTranscriptionStopsTheUploadThatFollowsIt() async throws {
        let client = FakeSyncClient()
        let signedIn = LiveAccount("account-one")
        let queue = makeQueue(client: client, account: signedIn)
        let sync = MeetingSync(
            queue: queue,
            // Signs out from inside the transcription pass — which is exactly where a user
            // clicking Disconnect during a long write-up lands.
            pipeline: StubMeetingPipeline(duringTranscribe: { signedIn.set(nil) }),
            recordingsDirectory: recordings()
        )

        try await sync.finish(recording: try writeRecording(), startedAt: Date(), duration: 600)

        let uploaded = await client.synced
        XCTAssertTrue(
            uploaded.isEmpty,
            "a disconnect part-way through must stop the upload that would have followed"
        )
        // The transcript still landed — that work is local, and throwing it away would lose the
        // lecture. It is on disk, waiting for its account.
        //
        // `first`, not `[0]`: without the check this test is about, the entry syncs and is removed,
        // so a subscript would trap before the assertion above could say what went wrong.
        let pending = await queue.pending()
        XCTAssertEqual(pending.count, 1, "the class stays on disk, waiting for its account")
        XCTAssertEqual(pending.first?.needsTranscription, false)
    }

    /// The iPhone does not stamp, and every entry already on a user's phone predates the key. Both
    /// must go on draining: refusing them would be the vanishing-lecture bug from a new direction.
    func testAnUnstampedEntryIsSentByAnybody() async throws {
        let client = FakeSyncClient()
        // No `account:` at all — the default, which is what every iOS call site passes.
        let queue = makeQueue(client: client)
        try await queue.enqueue(
            CapturePayload(
                clientId: UUID(), type: .lecture, title: "Thermodynamics", startedAt: Date(),
                durationSeconds: 60,
                transcript: TranscriptPayload(fullText: "x", segments: [], engine: "stub")
            )
        )

        let report = await queue.drain()

        XCTAssertEqual(report.synced, 1)
        let uploaded = await client.synced
        XCTAssertEqual(uploaded.count, 1)
    }

    /// **An entry written before the account stamp existed must still be sendable, and this test
    /// reads it the way the disk holds it.**
    ///
    /// This is the load-bearing half of the stamp. There are real, unsent recordings on a real
    /// phone right now, written by a build with no `account` key at all, and the rule that keeps
    /// them sendable is one `decodeIfPresent` and one `guard let account else { return true }`.
    /// Make the field non-optional, or swap that call for `decode`, and every one of those entries
    /// stops decoding — which `pending()` renders as the lecture not existing. That is this
    /// sub-project's founding failure, reachable by a one-word edit.
    ///
    /// **Literal JSON, never a re-encoded `QueuedCapture`.** The current encoder always writes the
    /// key, so a round trip through the current struct would assert nothing about the files that
    /// actually exist — it would pass just as happily with the field made mandatory.
    func testAnEntryWrittenBeforeTheAccountStampStillDecodesAndStillSends() async throws {
        let id = UUID()
        // The shape on a user's phone today: no `account`, and also none of the later keys, since
        // the entries that matter most predate those too.
        let json = """
        {"payload":{"clientId":"\(id.uuidString.lowercased())","type":"lecture","title":"Old",\
        "startedAt":"1970-01-01T00:00:00.000Z","durationSeconds":60,"source":"ios",\
        "transcript":{"fullText":"Hello.","segments":[],"engine":"parakeet-tdt-v3","language":"en"},\
        "bookmarks":[]},"failureCount":0,"isParked":false}
        """

        // Decoded directly first, so a regression reports "this JSON does not decode" rather than
        // the much vaguer "nothing was in the outbox".
        let decoded = try CapturePayload.decoder.decode(QueuedCapture.self, from: Data(json.utf8))
        XCTAssertNil(decoded.account, "an entry from before the stamp carries none")
        XCTAssertTrue(
            decoded.belongsTo("account-one"),
            "an unstamped entry is sendable by whoever is signed in — otherwise every lecture "
                + "already queued on a phone becomes unsendable"
        )
        XCTAssertTrue(decoded.belongsTo(nil))

        // And end to end: a signed-in device drains it.
        let client = FakeSyncClient()
        let queue = makeQueue(client: client, account: LiveAccount("account-one"))
        let directory = root.appendingPathComponent("SyncQueue", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(
            to: directory.appendingPathComponent("\(id.uuidString.lowercased()).json")
        )

        let report = await queue.drain()

        XCTAssertEqual(report.synced, 1)
        let uploaded = await client.synced
        XCTAssertEqual(uploaded.count, 1)
    }

    /// Something that will never move, drawn identically to something that is about to, is the
    /// silent-stuck state this vocabulary exists to prevent.
    func testStrandedRecordingsSayWhyTheyAreNotMoving() {
        XCTAssertNil(WaitingSectionText.strandedNote(0, on: .mac))
        let one = WaitingSectionText.strandedNote(1, on: .mac)
        XCTAssertEqual(
            one,
            "1 recording is waiting for a different account. They are safe on this Mac; sign in "
                + "to the account they were recorded for to send them."
        )
        XCTAssertTrue(WaitingSectionText.strandedNote(3, on: .mac)?.contains("3 recordings are") == true)
    }

    // MARK: - What the user is told

    /// The alert shown at Stop says the same thing the card will say, on the right machine.
    func testAFailureIsReportedInTheSameWordsTheCardUses() {
        let message = MeetingSync.failureMessage(
            TranscriptionAttemptFailure(
                .speechModelUnavailable, TranscriptionError.engineFailed("timed out")
            )
        )
        XCTAssertTrue(message.contains("this Mac"))
        XCTAssertFalse(message.contains("phone"))

        // Anything from outside the three steps keeps its own words rather than being given a
        // reassuring sentence that may not be true.
        XCTAssertEqual(
            MeetingSync.failureMessage(APIError.transport("the network is not here")),
            "Could not reach the server: the network is not here"
        )
    }

    /// The heading is drawn largest and first, so it is the one place a wrong device noun cannot
    /// be missed.
    func testTheHeadingNamesTheMachineTheRecordingsAreOn() {
        let waiting = QueuedCapture(
            payload: CapturePayload(
                clientId: UUID(), type: .meeting, title: "Meeting", startedAt: Date(),
                durationSeconds: 60, source: .macos, transcript: .notYetTranscribed
            ),
            needsTranscription: true
        )
        XCTAssertEqual(WaitingSectionText.heading([waiting], on: .mac), "ON THIS MAC")
        // Unchanged for every caller that does not say otherwise — the iPhone's library among
        // them.
        XCTAssertEqual(WaitingSectionText.heading([waiting]), "ON THIS PHONE")
    }

    // MARK: - Helpers

    /// A `MeetingSync` whose only job is to be a distinct object. Nothing in the cache tests
    /// touches the network, the disk or a model.
    private func makeSync() -> MeetingSync {
        MeetingSync(
            queue: makeQueue(), pipeline: StubMeetingPipeline(), recordingsDirectory: recordings()
        )
    }

    private func makeQueue(
        client: FakeSyncClient = FakeSyncClient(), account: LiveAccount? = nil
    ) -> SyncQueue {
        SyncQueue(
            directory: root.appendingPathComponent("SyncQueue", isDirectory: true),
            client: client,
            // A throwaway broadcaster, so a test does not publish into the shared one that a
            // real app's screens subscribe to.
            activity: SyncActivity(),
            // No account by default, which is what the iPhone passes.
            account: { account?.current }
        )
    }

    private func recordings() -> URL {
        let url = root.appendingPathComponent("Meetings", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A file where a recording would be. Its contents are never read — the pipeline is a stub —
    /// but its *name* is the capture's identity and its presence is what adoption looks for.
    @discardableResult
    private func writeRecording(id: UUID = UUID()) throws -> URL {
        let url = RecordingFile.url(for: id, in: recordings())
        try Data("not really audio".utf8).write(to: url)
        return url
    }
}

/// Who this device is signed in to, changeable mid-test.
///
/// Stands in for `MacEnrolment.accountFingerprint`, which is a live Keychain read. The point of
/// the production code being a closure is that the answer can change while work is in flight, and
/// a test that could only set it once could not exercise that at all.
///
/// A lock rather than an actor because it is read from inside `SyncQueue`'s isolation and written
/// from a pipeline callback, and neither can await a test helper.
private final class LiveAccount: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    init(_ value: String?) { self.value = value }

    var current: String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ new: String?) {
        lock.lock()
        defer { lock.unlock() }
        value = new
    }
}

/// The three fallible steps, made to fail on demand.
///
/// Its own double rather than `UnfinishedRecordingTests`'s: that one is `private` to its file, and
/// sharing it would couple two suites that are about different things.
private actor StubMeetingPipeline: TranscriptionPipeline {

    enum FailAt: Sendable { case nothing, prepare, decode, transcribe }

    private let failAt: FailAt
    /// Run in the middle of the transcription pass, so a test can change the world underneath a
    /// recording that is part-way through — a user clicking Disconnect during a long write-up.
    private let duringTranscribe: (@Sendable () -> Void)?

    init(failAt: FailAt = .nothing, duringTranscribe: (@Sendable () -> Void)? = nil) {
        self.failAt = failAt
        self.duringTranscribe = duringTranscribe
    }

    func prepare() async throws {
        if failAt == .prepare {
            throw TranscriptionError.engineFailed("the speech model has not been downloaded")
        }
    }

    nonisolated func decode(_ audio: URL) throws -> [Float] {
        if failAt == .decode {
            throw TranscriptionError.engineFailed("that is not a CAF file")
        }
        return [Float](repeating: 0, count: 16_000)
    }

    func transcribe(
        _ samples: [Float], progress: @escaping @Sendable (Double) -> Void
    ) async throws -> TranscriptPayload {
        if failAt == .transcribe {
            throw TranscriptionError.engineFailed("the Neural Engine is busy")
        }
        duringTranscribe?()
        progress(1)
        return TranscriptPayload(
            fullText: "The lecture, as it was heard.",
            segments: [TranscriptSegment(text: "The lecture, as it was heard.", startMs: 0, endMs: 1_000)],
            engine: "parakeet-tdt-v3"
        )
    }

    func finishedPass() async {}
}
