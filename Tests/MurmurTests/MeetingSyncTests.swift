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
        let name = MeetingAudioFile.url(for: id, in: FileManager.default.temporaryDirectory).lastPathComponent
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

    // MARK: - The end of the file's life

    /// **A class the server has taken must not still be on this Mac**, or the next launch finds a
    /// file with no queue entry — an orphan by definition — and re-adopts, re-transcribes and
    /// re-uploads it, for ever, while 346 MB a lecture accumulates until nothing can record.
    func testAudioIsThrownAwayOnceTheServerHasTheClass() async throws {
        let queue = makeQueue()
        let sync = MeetingSync(
            queue: queue, pipeline: StubMeetingPipeline(), recordingsDirectory: recordings()
        )
        let id = UUID()
        let audio = try writeRecording(id: id)

        try await sync.finish(recording: audio, startedAt: Date(), duration: 600)

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: audio.path),
            "the audio of a class that reached the server has no reader left"
        )
        // And so the launch after this one finds nothing to adopt, which is the whole point.
        let adopted = await sync.adoptOrphans()
        XCTAssertTrue(adopted.isEmpty, "a sent class must never be re-adopted")
    }

    /// The other half, and the more important one: audio is thrown away **only** because the
    /// server took it. A recording that did not sync keeps its file — deleting on any other
    /// signal is how a lecture is lost rather than merely delayed.
    func testAudioSurvivesEverythingShortOfReachingTheServer() async throws {
        let recordingsDirectory = recordings()

        // 1. The upload failed.
        let unsent = MeetingSync(
            queue: makeQueue(client: FakeSyncClient(.refuseToReach)),
            pipeline: StubMeetingPipeline(), recordingsDirectory: recordingsDirectory
        )
        let unsentAudio = try writeRecording()
        try await unsent.finish(recording: unsentAudio, startedAt: Date(), duration: 600)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unsentAudio.path))

        // 2. Transcription failed, so it never became sendable at all.
        let untranscribed = MeetingSync(
            queue: makeQueue(), pipeline: StubMeetingPipeline(failAt: .prepare),
            recordingsDirectory: recordingsDirectory
        )
        let untranscribedAudio = try writeRecording()
        _ = try? await untranscribed.finish(
            recording: untranscribedAudio, startedAt: Date(), duration: 600
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: untranscribedAudio.path))

        // 3. A class being recorded right now: on disk, no entry, and no drain of its own.
        let live = try writeRecording()
        let other = MeetingSync(
            queue: makeQueue(), pipeline: StubMeetingPipeline(),
            recordingsDirectory: recordingsDirectory
        )
        await other.drain()
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: live.path),
            "a drain must never touch a file it did not just send"
        )
    }

    // MARK: - Disconnecting, and connecting again

    /// **The property that must hold however the user comes and goes: nothing they can do leaves a
    /// recording permanently unsendable.**
    ///
    /// This is the test the account stamp could not have passed. That design refused any entry
    /// whose stamp did not match the key in use — and `POST /api/devices` mints a *new* key on
    /// every enrolment, so reconnecting the same Mac to the same account produced a different
    /// stamp and refused the user's own lectures for ever. The sequence below is the ordinary one:
    /// record, disconnect, connect again. It must end with the class on the server.
    func testARecordingSurvivesDisconnectingAndConnectingAgain() async throws {
        let client = FakeSyncClient()
        let connected = LiveConnection(isConnected: true)
        let queue = makeQueue(client: client, connection: connected)
        let sync = MeetingSync(
            queue: queue,
            // The user clicks Disconnect while the class is being written up.
            pipeline: StubMeetingPipeline(duringTranscribe: { connected.set(false) }),
            recordingsDirectory: recordings()
        )

        try await sync.finish(recording: try writeRecording(), startedAt: Date(), duration: 600)

        // Held back, and — this is the half that matters — held back *without* being counted as a
        // failed attempt, so nothing is parked and no backoff is standing between it and the next
        // try.
        let heldBack = await queue.pending()
        XCTAssertEqual(heldBack.count, 1, "a disconnect never deletes a lecture")
        XCTAssertEqual(heldBack.first?.failureCount, 0)
        XCTAssertEqual(heldBack.first?.isParked, false)
        let nothingYet = await client.synced
        XCTAssertTrue(nothingYet.isEmpty)

        // The user connects again — which on this backend mints a brand-new device key, so any
        // check against the *identity* of the previous one would refuse this for ever.
        connected.set(true)
        let afterwards = await sync.drain()

        XCTAssertEqual(afterwards.synced, 1, "connecting again must send what was waiting")
        let uploaded = await client.synced
        XCTAssertEqual(uploaded.count, 1)
        let leftOver = await queue.pending()
        XCTAssertTrue(leftOver.isEmpty)
    }

    /// **Disconnecting during a recording's long tail.** `finish` holds the queue across minutes of
    /// transcription; if the answer is read once when the queue is built, the upload at the end
    /// still goes out with a credential the user has just withdrawn. Read per item, it does not.
    func testDisconnectingDuringTranscriptionStopsTheUploadThatFollowsIt() async throws {
        let client = FakeSyncClient()
        let connected = LiveConnection(isConnected: true)
        let queue = makeQueue(client: client, connection: connected)
        let sync = MeetingSync(
            queue: queue,
            // Disconnects from inside the transcription pass — which is exactly where a user
            // clicking Disconnect during a long write-up lands.
            pipeline: StubMeetingPipeline(duringTranscribe: { connected.set(false) }),
            recordingsDirectory: recordings()
        )

        try await sync.finish(recording: try writeRecording(), startedAt: Date(), duration: 600)

        let uploaded = await client.synced
        XCTAssertTrue(
            uploaded.isEmpty,
            "a disconnect part-way through must stop the upload that would have followed"
        )
        // The transcript still landed — that work is local, and throwing it away would lose the
        // lecture. It is on disk, and reconnecting sends it.
        //
        // `first`, not `[0]`: without the check this test is about, the entry syncs and is removed,
        // so a subscript would trap before the assertion above could say what went wrong.
        let pending = await queue.pending()
        XCTAssertEqual(pending.count, 1, "the class stays on disk until this Mac is connected again")
        XCTAssertEqual(pending.first?.needsTranscription, false)
    }

    /// The iPhone passes no answer at all, and must go on sending exactly as it did.
    func testADeviceThatNeverAsksTheQuestionSendsAsItAlwaysDid() async throws {
        let client = FakeSyncClient()
        // No `connection:` — the default, which is what every iOS call site passes.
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

    /// **An entry written by any earlier build must still decode, and still send.**
    ///
    /// There are real, unsent recordings on a real phone right now, written before `filing`,
    /// `needsTranscription` and the rest existed — and, for two commits on this branch, some were
    /// written *with* an `account` key that this build no longer knows about. Both directions have
    /// to survive: a missing key must not throw, and an unrecognised one must not either.
    /// `pending()` renders an entry it cannot decode as a lecture that does not exist, which is
    /// this sub-project's founding failure reachable by a one-word edit.
    ///
    /// **Literal JSON, never a re-encoded `QueuedCapture`.** A round trip through the current
    /// struct can only ever produce keys the current struct has, so it would say nothing about the
    /// files that actually exist on disk.
    func testAnEntryFromAnEarlierBuildStillDecodesAndStillSends() async throws {
        func entry(id: UUID, extraKeys: String) -> String {
            """
            {"payload":{"clientId":"\(id.uuidString.lowercased())","type":"lecture","title":"Old",\
            "startedAt":"1970-01-01T00:00:00.000Z","durationSeconds":60,"source":"ios",\
            "transcript":{"fullText":"Hello.","segments":[],"engine":"parakeet-tdt-v3","language":"en"},\
            "bookmarks":[]},"failureCount":0,"isParked":false\(extraKeys)}
            """
        }

        // The shape on a user's phone today: none of the keys added since.
        let old = UUID()
        let oldJSON = entry(id: old, extraKeys: "")
        // And the shape written by the two commits that stamped an account onto every entry. The
        // field is gone; a build that trips over a key it does not recognise would lose these.
        let stamped = UUID()
        let stampedJSON = entry(id: stamped, extraKeys: ",\"account\":\"3f9a21c0e7b45d18\"")

        // Decoded directly first, so a regression reports "this JSON does not decode" rather than
        // the much vaguer "nothing was in the outbox".
        for json in [oldJSON, stampedJSON] {
            XCTAssertNoThrow(
                try CapturePayload.decoder.decode(QueuedCapture.self, from: Data(json.utf8)),
                "an entry written by an earlier build must still be readable: \(json)"
            )
        }

        let client = FakeSyncClient()
        let queue = makeQueue(client: client, connection: LiveConnection(isConnected: true))
        let directory = root.appendingPathComponent("SyncQueue", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (id, json) in [(old, oldJSON), (stamped, stampedJSON)] {
            try Data(json.utf8).write(
                to: directory.appendingPathComponent("\(id.uuidString.lowercased()).json")
            )
        }

        let report = await queue.drain()

        XCTAssertEqual(report.synced, 2)
        let uploaded = await client.synced
        XCTAssertEqual(uploaded.count, 2)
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
        client: FakeSyncClient = FakeSyncClient(), connection: LiveConnection? = nil
    ) -> SyncQueue {
        SyncQueue(
            directory: root.appendingPathComponent("SyncQueue", isDirectory: true),
            client: client,
            // A throwaway broadcaster, so a test does not publish into the shared one that a
            // real app's screens subscribe to.
            activity: SyncActivity(),
            // Always authorised by default, which is what the iPhone passes.
            isAuthorised: { connection?.isConnected ?? true }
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

/// Whether this device is connected, changeable mid-test.
///
/// Stands in for `MacEnrolment.isEnrolled`, which is a live Keychain read. The point of the
/// production code being a closure is that the answer can change while work is in flight, and a
/// test that could only set it once could not exercise that at all.
///
/// A lock rather than an actor because it is read from inside `SyncQueue`'s isolation and written
/// from a pipeline callback, and neither can await a test helper.
private final class LiveConnection: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(isConnected: Bool) { self.value = isConnected }

    var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ new: Bool) {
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
