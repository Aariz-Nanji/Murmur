import XCTest
@testable import MurmurKit

private actor FakeClient: CaptureSyncing {
    enum Behaviour: Sendable { case succeed, failRetryable, failPermanent }
    private var behaviour: Behaviour
    private(set) var calls = 0

    init(_ behaviour: Behaviour) { self.behaviour = behaviour }
    func set(_ new: Behaviour) { behaviour = new }

    func sync(_ payload: CapturePayload) async throws -> SyncOutcome {
        calls += 1
        switch behaviour {
        case .succeed: return SyncOutcome(id: "cap_\(calls)", created: true)
        case .failRetryable: throw APIError.server(503)
        case .failPermanent: throw APIError.rejected("title must be a non-empty string")
        }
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
}
