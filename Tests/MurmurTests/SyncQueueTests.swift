import XCTest
@testable import MurmurKit

private actor FakeClient: CaptureSyncing {
    enum Behaviour: Sendable { case succeed, failRetryable, failPermanent }
    private var behaviour: Behaviour
    private(set) var calls = 0

    /// What `updateCapture` should do, kept apart from `behaviour` on purpose. The interesting
    /// case for "record into a folder" is the one where the transcript reaches the server and the
    /// filing does not, and a double whose two calls fail together cannot express it.
    private var filingBehaviour: Behaviour
    /// Every filing that actually went out, in order, with the capture id it was aimed at. The
    /// assertion this suite's folder tests are really about: a test that only checked the queue
    /// emptied would pass just as well with the `PATCH` deleted.
    private(set) var filings: [(id: String, filing: CaptureUpdate.Filing)] = []

    init(_ behaviour: Behaviour, filing: Behaviour = .succeed) {
        self.behaviour = behaviour
        self.filingBehaviour = filing
    }
    func set(_ new: Behaviour) { behaviour = new }
    func setFiling(_ new: Behaviour) { filingBehaviour = new }

    func sync(_ payload: CapturePayload) async throws -> SyncOutcome {
        calls += 1
        switch behaviour {
        case .succeed: return SyncOutcome(id: "cap_\(calls)", created: true)
        case .failRetryable: throw APIError.server(503)
        case .failPermanent: throw APIError.rejected("title must be a non-empty string")
        }
    }

    func updateCapture(id: String, _ update: CaptureUpdate) async throws -> CaptureEdited {
        switch filingBehaviour {
        case .succeed:
            filings.append((id: id, filing: update.filing))
            return CaptureEdited(id: id, title: "Lecture", folderId: update.filing.folderId)
        case .failRetryable:
            throw APIError.server(503)
        case .failPermanent:
            throw APIError.rejected("folderId must be a folder id, or null to unfile")
        }
    }
}

/// The id a filing names, for assertions. Not on `CaptureUpdate.Filing` itself: the whole point
/// of that type is that it is three cases rather than an optional, and giving it an
/// `folderId: String?` in production code is how the optional creeps back.
private extension CaptureUpdate.Filing {
    var folderId: String? {
        if case .folder(let id) = self { return id }
        return nil
    }
}

final class SyncQueueTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("murmur-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func payload(title: String = "Lecture") -> CapturePayload {
        CapturePayload(
            clientId: UUID(), type: .lecture, title: title,
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 60,
            transcript: TranscriptPayload(fullText: "Hello.", segments: [], engine: "parakeet-tdt-v3")
        )
    }

    func testEnqueuedItemSurvivesANewQueueInstance() async throws {
        let first = SyncQueue(directory: directory, client: FakeClient(.succeed))
        try await first.enqueue(payload(title: "Thermodynamics"))

        // Simulates the app being killed and relaunched. If this fails, a lecture recorded just
        // before a crash is gone.
        let second = SyncQueue(directory: directory, client: FakeClient(.succeed))
        let pending = await second.pending()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.payload.title, "Thermodynamics")
    }

    func testSuccessfulDrainRemovesTheItem() async throws {
        let queue = SyncQueue(directory: directory, client: FakeClient(.succeed))
        try await queue.enqueue(payload())

        let report = await queue.drain()
        XCTAssertEqual(report.synced, 1)
        let pending = await queue.pending()
        XCTAssertTrue(pending.isEmpty)
    }

    func testRetryableFailureKeepsTheItemAndCountsIt() async throws {
        let queue = SyncQueue(directory: directory, client: FakeClient(.failRetryable))
        try await queue.enqueue(payload())

        let report = await queue.drain()
        XCTAssertEqual(report.synced, 0)
        XCTAssertEqual(report.deferred, 1)

        let pending = await queue.pending()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.failureCount, 1)
    }

    func testPermanentFailureParksTheItemInsteadOfRetryingForever() async throws {
        let queue = SyncQueue(directory: directory, client: FakeClient(.failPermanent))
        try await queue.enqueue(payload())

        let report = await queue.drain()
        XCTAssertEqual(report.parked, 1)

        // Parked, not deleted: the transcript is still the user's, and a 400 is usually a bug we
        // will fix and re-drive rather than a reason to destroy a lecture.
        let pending = await queue.pending()
        XCTAssertEqual(pending.count, 1)
        XCTAssertTrue(pending.first?.isParked == true)
    }

    func testABackedOffItemIsSkippedUntilItsDelayElapses() async throws {
        final class Clock: @unchecked Sendable { var now: Date = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let client = FakeClient(.failRetryable)
        let queue = SyncQueue(
            directory: directory, client: client,
            policy: BackoffPolicy(base: 60, multiplier: 2, maximum: 600, maximumAttempts: 5, jitter: 0),
            now: { clock.now }
        )
        try await queue.enqueue(payload())

        _ = await queue.drain()
        var calls = await client.calls
        XCTAssertEqual(calls, 1)

        // Ten seconds later the 60 s backoff has not elapsed: no second request.
        clock.now = Date(timeIntervalSince1970: 10)
        _ = await queue.drain()
        calls = await client.calls
        XCTAssertEqual(calls, 1)

        // Past the delay, it tries again.
        clock.now = Date(timeIntervalSince1970: 120)
        _ = await queue.drain()
        calls = await client.calls
        XCTAssertEqual(calls, 2)
    }

    func testItemIsParkedOnceAttemptsAreExhausted() async throws {
        final class Clock: @unchecked Sendable { var now: Date = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let queue = SyncQueue(
            directory: directory, client: FakeClient(.failRetryable),
            policy: BackoffPolicy(base: 1, multiplier: 1, maximum: 1, maximumAttempts: 3, jitter: 0),
            now: { clock.now }
        )
        try await queue.enqueue(payload())

        for i in 1...4 {
            clock.now = Date(timeIntervalSince1970: Double(i) * 10)
            _ = await queue.drain()
        }

        let pending = await queue.pending()
        XCTAssertTrue(pending.first?.isParked == true)
    }

    func testRetryParkedPutsAnItemBackInPlay() async throws {
        let client = FakeClient(.failPermanent)
        let queue = SyncQueue(directory: directory, client: client)
        try await queue.enqueue(payload())
        _ = await queue.drain()
        var pendingAfterFailure = await queue.pending()
        XCTAssertTrue(pendingAfterFailure.first?.isParked == true)

        await client.set(.succeed)
        await queue.retryParked()
        let report = await queue.drain()

        XCTAssertEqual(report.synced, 1)
        pendingAfterFailure = await queue.pending()
        XCTAssertTrue(pendingAfterFailure.isEmpty)
    }

    func testDrainKeepsGoingAfterOneItemFails() async throws {
        let queue = SyncQueue(directory: directory, client: FakeClient(.failRetryable))
        try await queue.enqueue(payload(title: "First"))
        try await queue.enqueue(payload(title: "Second"))

        // One bad lecture must not block the one behind it.
        let report = await queue.drain()
        XCTAssertEqual(report.deferred, 2)
    }

    // MARK: - Saying that something changed (finding 4)

    private actor EventLog {
        private var seen: [SyncEvent] = []
        func record(_ event: SyncEvent) { seen.append(event) }
        func all() -> [SyncEvent] { seen }
    }

    private func collect(
        _ stream: AsyncStream<SyncEvent>, into log: EventLog
    ) -> Task<Void, Never> {
        Task { for await event in stream { await log.record(event) } }
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(200))
    }

    func testAQueuedRecordingIsAnnouncedBeforeItEverReachesTheServer() async throws {
        // A capture that has not synced is in no library — the library lists what the *server*
        // has — so until this signal existed, a lecture recorded with no signal simply vanished
        // from the user's point of view while sitting perfectly safe on disk.
        let activity = SyncActivity()
        let log = EventLog()
        let listener = collect(await activity.events(), into: log)
        let queue = SyncQueue(
            directory: directory, client: FakeClient(.failRetryable), activity: activity
        )

        try await queue.enqueue(payload(title: "Bioenergetics"))
        await settle()
        listener.cancel()

        let observed = await log.all()
        XCTAssertEqual(observed, [.capturesChanged])
    }

    func testASuccessfulDrainAnnouncesThatTheLibraryHasChanged() async throws {
        let activity = SyncActivity()
        let queue = SyncQueue(
            directory: directory, client: FakeClient(.succeed), activity: activity
        )
        try await queue.enqueue(payload())

        // Subscribed after the enqueue, so only the drain's own announcement is in scope.
        let log = EventLog()
        let listener = collect(await activity.events(), into: log)
        try await Task.sleep(for: .milliseconds(20))

        let report = await queue.drain()
        await settle()
        listener.cancel()

        XCTAssertEqual(report.synced, 1)
        let observed = await log.all()
        XCTAssertEqual(observed, [.capturesChanged])
    }

    func testAnItemStillWaitingOutItsBackoffAnnouncesNothing() async throws {
        // The library's load path drains, and a phone with no signal loads the library often.
        // Announcing "nothing happened" on every one of those would reload the list on a timer.
        let activity = SyncActivity()
        let queue = SyncQueue(
            directory: directory, client: FakeClient(.failRetryable), activity: activity
        )
        try await queue.enqueue(payload())

        let log = EventLog()
        let listener = collect(await activity.events(), into: log)
        try await Task.sleep(for: .milliseconds(20))

        let report = await queue.drain()
        await settle()
        listener.cancel()

        XCTAssertEqual(report.deferred, 1)
        let observed = await log.all()
        XCTAssertEqual(observed, [])
    }

    func testRunningOutOfRetriesIsAnnounced() async throws {
        // Parking is the one failure the user can act on, via the retry button — so it is the
        // one failure that has to reach a screen.
        let activity = SyncActivity()
        let queue = SyncQueue(
            directory: directory, client: FakeClient(.failPermanent), activity: activity
        )
        try await queue.enqueue(payload())

        let log = EventLog()
        let listener = collect(await activity.events(), into: log)
        try await Task.sleep(for: .milliseconds(20))

        let report = await queue.drain()
        await settle()
        listener.cancel()

        XCTAssertEqual(report.parked, 1)
        let observed = await log.all()
        XCTAssertEqual(observed, [.capturesChanged])
    }

    func testRetryParkedReportsWhatItRevivedAndSaysSo() async throws {
        // `retryParked()` had zero call sites in the whole app, which made parking a one-way
        // door: the queue gave up and nothing could ask it to try again. It now returns a count
        // so a caller can skip a pointless drain, and announces so the list redraws.
        let activity = SyncActivity()
        let client = FakeClient(.failPermanent)
        let queue = SyncQueue(directory: directory, client: client, activity: activity)
        try await queue.enqueue(payload(title: "Krebs cycle"))
        _ = await queue.drain()

        let log = EventLog()
        let listener = collect(await activity.events(), into: log)
        try await Task.sleep(for: .milliseconds(20))

        let revived = await queue.retryParked()
        await settle()
        listener.cancel()

        XCTAssertEqual(revived, 1)
        let observed = await log.all()
        XCTAssertEqual(observed, [.capturesChanged])

        await client.set(.succeed)
        let report = await queue.drain()
        XCTAssertEqual(report.synced, 1)
    }

    func testRetryParkedWithNothingParkedIsSilent() async throws {
        let activity = SyncActivity()
        let queue = SyncQueue(
            directory: directory, client: FakeClient(.failRetryable), activity: activity
        )
        try await queue.enqueue(payload())

        let log = EventLog()
        let listener = collect(await activity.events(), into: log)
        try await Task.sleep(for: .milliseconds(20))

        let revived = await queue.retryParked()
        await settle()
        listener.cancel()

        XCTAssertEqual(revived, 0)
        let observed = await log.all()
        XCTAssertEqual(observed, [])
    }

    // MARK: - Recording from inside a folder

    /// The feature, at its narrowest: a recording started in a folder reaches the server filed.
    ///
    /// Asserts on the request that went out and not on the queue emptying, because the queue
    /// empties on a successful sync whether or not a `PATCH` was ever sent — an assertion about
    /// `pending()` alone would pass with the filing call deleted.
    func testARecordingStartedInAFolderIsFiledWhenItSyncs() async throws {
        let client = FakeClient(.succeed)
        let queue = SyncQueue(directory: directory, client: client)
        try await queue.enqueue(payload(title: "Thermodynamics"), filing: .folder("folder-physics"))

        let report = await queue.drain()

        XCTAssertEqual(report.synced, 1)
        let filings = await client.filings
        XCTAssertEqual(filings.count, 1)
        XCTAssertEqual(filings.first?.id, "cap_1", "the filing must name the id the sync returned")
        XCTAssertEqual(filings.first?.filing, .folder("folder-physics"))
    }

    /// **The reason the folder lives on the queue entry rather than on the screen.**
    ///
    /// The second `SyncQueue` over the same directory is the app being killed and relaunched: a
    /// different process, no memory of the recording, nothing left but what was written to disk.
    /// Everything the alternatives would have used — a `@State` on the library, an argument to
    /// `CaptureCoordinator.finish`, a `PATCH` fired from the view once sync returns — is gone by
    /// this line, and the recording would be filed nowhere with nothing anywhere saying where it
    /// belonged.
    func testTheFolderSurvivesTheAppDyingBetweenRecordingAndSync() async throws {
        let beforeTheCrash = SyncQueue(directory: directory, client: FakeClient(.failRetryable))
        try await beforeTheCrash.enqueue(payload(title: "Krebs cycle"), filing: .folder("folder-bio"))

        let client = FakeClient(.succeed)
        let afterRelaunch = SyncQueue(directory: directory, client: client)

        // Read back before draining, so the assertion is about what was on disk rather than about
        // what the drain happened to do with it.
        let restored = await afterRelaunch.pending()
        XCTAssertEqual(restored.first?.filing, .folder("folder-bio"))

        let report = await afterRelaunch.drain()
        XCTAssertEqual(report.synced, 1)
        let filings = await client.filings
        XCTAssertEqual(filings.map(\.filing), [.folder("folder-bio")])
    }

    /// The other side of the absent-versus-null line, on the only path that could get it wrong.
    ///
    /// A recording started from the library at large must send **no** filing. `.unfiled` would be
    /// a different request — "take this out of its folder" — and while it is harmless against a
    /// capture that has just been created, it is one refactor away from being applied to a
    /// capture that is already filed. No request at all cannot be wrong later.
    func testARecordingStartedOutsideAFolderSendsNoFilingAtAll() async throws {
        let client = FakeClient(.succeed)
        let queue = SyncQueue(directory: directory, client: client)
        try await queue.enqueue(payload())

        _ = await queue.drain()

        let filings = await client.filings
        XCTAssertTrue(filings.isEmpty, "an unfiled recording must not PATCH anything")
    }

    /// A filing that fails must not drag the transcript back up the wire with it.
    ///
    /// On this deployment a resend is not free and not idempotent in the way the name suggests:
    /// the server deletes and rewrites the transcript rows, which resets the note job and throws
    /// away chunk summaries already generated. Doing that to retry setting a uuid would make a
    /// patchy connection expensive in money as well as in bytes.
    func testAFailedFilingIsRetriedWithoutResendingTheTranscript() async throws {
        final class Clock: @unchecked Sendable { var now: Date = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let client = FakeClient(.succeed, filing: .failRetryable)
        let queue = SyncQueue(
            directory: directory, client: client,
            policy: BackoffPolicy(base: 60, multiplier: 2, maximum: 600, maximumAttempts: 5, jitter: 0),
            now: { clock.now }
        )
        try await queue.enqueue(payload(title: "Photosynthesis"), filing: .folder("folder-bio"))

        _ = await queue.drain()
        var syncs = await client.calls
        XCTAssertEqual(syncs, 1)

        // Still owed, and it remembers the capture already exists.
        let waiting = await queue.pending()
        XCTAssertEqual(waiting.count, 1)
        XCTAssertEqual(waiting.first?.syncedId, "cap_1")
        XCTAssertTrue(waiting.first?.hasReachedServer == true)

        await client.setFiling(.succeed)
        clock.now = Date(timeIntervalSince1970: 120)
        let report = await queue.drain()

        syncs = await client.calls
        XCTAssertEqual(syncs, 1, "the transcript must not be uploaded a second time")
        XCTAssertEqual(report.synced, 1)
        let filings = await client.filings
        XCTAssertEqual(filings.map(\.id), ["cap_1"])
        let leftOver = await queue.pending()
        XCTAssertTrue(leftOver.isEmpty)
    }

    /// What the library is allowed to call "Waiting to upload".
    ///
    /// The section's own footer promises these are not on the server. A capture whose transcript
    /// landed and whose filing did not is on the server, and is already a row in the list above —
    /// listing it in both places shows one lecture twice and makes one of the two a lie.
    func testACaptureWhoseFilingIsStillOwedIsNotListedAsWaitingToUpload() async throws {
        let client = FakeClient(.succeed, filing: .failRetryable)
        let queue = SyncQueue(directory: directory, client: client)
        try await queue.enqueue(payload(title: "Optics"), filing: .folder("folder-physics"))

        _ = await queue.drain()

        // The queue still owes work — that is what makes this worth asserting rather than
        // trivially true.
        let owed = await queue.pending()
        let shown = await queue.unsent()
        XCTAssertEqual(owed.count, 1)
        XCTAssertTrue(shown.isEmpty)
    }

    /// Giving up on a folder must not mean giving up on the lecture.
    ///
    /// The usual reason a filing is refused outright is that the folder was deleted on another
    /// device. Parking the item for that would hold the recording's audio on a phone that stops
    /// recording when space runs short, list the lecture twice, and offer a "try again" button
    /// that can only fail. The transcript is safe; the folder is a two-tap repair.
    func testAFilingRefusedOutrightLeavesTheLectureSafeAndTheOutboxEmpty() async throws {
        let client = FakeClient(.succeed, filing: .failPermanent)
        let queue = SyncQueue(directory: directory, client: client)
        try await queue.enqueue(payload(title: "Set theory"), filing: .folder("deleted-folder"))

        let report = await queue.drain()

        XCTAssertEqual(report.synced, 1, "the transcript did reach the server")
        XCTAssertEqual(report.parked, 0)
        let leftOver = await queue.pending()
        XCTAssertTrue(leftOver.isEmpty, "no entry, so no orphaned audio file")
    }

    /// A transcript that never lands is still parked, exactly as before. The clause above must
    /// not have turned every permanent failure into a silent discard.
    func testAPermanentSyncFailureIsStillParkedAndNotDiscarded() async throws {
        let queue = SyncQueue(directory: directory, client: FakeClient(.failPermanent))
        try await queue.enqueue(payload(), filing: .folder("folder-physics"))

        let report = await queue.drain()

        XCTAssertEqual(report.parked, 1)
        XCTAssertEqual(report.synced, 0)
        let stillThere = await queue.pending()
        XCTAssertEqual(stillThere.count, 1)
    }

    /// **The upgrade path.** Every unsynced lecture already on a user's phone was written by a
    /// build with no `filing` key, and `pending()` treats a file it cannot decode as a file that
    /// is not there — so a decoder that insisted on the key would not fail loudly, it would make
    /// those recordings disappear.
    ///
    /// The JSON is written by hand rather than by encoding an older struct, because the thing
    /// under test is the *absence* of keys, and there is no older struct left to produce it.
    func testAQueueEntryWrittenBeforeFoldersExistedStillDecodes() async throws {
        let clientId = UUID()
        let legacy = """
        {
          "payload": {
            "clientId": "\(clientId.uuidString.lowercased())",
            "type": "lecture",
            "title": "Recorded before any of this",
            "startedAt": "1970-01-01T00:00:00.000Z",
            "durationSeconds": 60,
            "source": "ios",
            "transcript": {
              "fullText": "Hello.", "segments": [], "engine": "parakeet-tdt-v3", "language": "en"
            },
            "bookmarks": []
          },
          "failureCount": 0,
          "isParked": false
        }
        """
        try Data(legacy.utf8).write(
            to: directory.appendingPathComponent("\(clientId.uuidString.lowercased()).json")
        )

        let queue = SyncQueue(directory: directory, client: FakeClient(.succeed))
        let restored = await queue.pending()

        XCTAssertEqual(restored.count, 1, "a lecture queued by an older build must not vanish")
        XCTAssertEqual(restored.first?.payload.title, "Recorded before any of this")
        XCTAssertEqual(restored.first?.filing, .unchanged)
        XCTAssertNil(restored.first?.syncedId)
    }

    func testPendingStillListsAnItemThatHasNeverSyncedSoAScreenCanShowIt() async throws {
        // What the library reads to render its "Waiting to upload" section. Without it the most
        // recent lecture is absent from every screen in the app until it reaches the server.
        let queue = SyncQueue(directory: directory, client: FakeClient(.failRetryable))
        try await queue.enqueue(payload(title: "Photosynthesis"))
        _ = await queue.drain()

        let waiting = await queue.pending()
        XCTAssertEqual(waiting.count, 1)
        XCTAssertEqual(waiting.first?.payload.title, "Photosynthesis")
        XCTAssertEqual(waiting.first?.failureCount, 1)
        XCTAssertFalse(waiting.first?.isParked == true)
    }
}
