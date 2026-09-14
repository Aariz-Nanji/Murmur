import XCTest
@testable import MurmurKit

/// Intercepts requests and answers from a queued script, so a *loop* of calls can be tested
/// against a specific sequence of server answers rather than one canned reply.
///
/// Same shape as the stub in `MurmurAPIClientTests`, extended in the one way the note queue needs:
/// the responses are a list, and the last one repeats forever once the list runs out. That is
/// what lets a test say "report progress three times, then report idle" — which is the only way
/// to exercise a driver whose whole job is deciding when to stop asking.
private final class NotesStub: URLProtocol, @unchecked Sendable {

    private static let lock = NSLock()
    nonisolated(unsafe) private static var responses: [(status: Int, body: Data)] = []
    nonisolated(unsafe) private static var calls = 0
    nonisolated(unsafe) private static var recorded: [URLRequest] = []

    static func script(_ script: [(status: Int, body: Data)]) {
        lock.withLock {
            responses = script
            calls = 0
            recorded = []
        }
    }

    static func reset() {
        lock.withLock {
            responses = []
            calls = 0
            recorded = []
        }
    }

    static var callCount: Int { lock.withLock { calls } }
    static var lastRequest: URLRequest? { lock.withLock { recorded.last } }

    private static func next(for request: URLRequest) -> (status: Int, body: Data) {
        lock.withLock {
            recorded.append(request)
            calls += 1
            guard !responses.isEmpty else { return (200, Data()) }
            return responses[min(calls - 1, responses.count - 1)]
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let (status, body) = Self.next(for: request)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class NotesAPITests: XCTestCase {

    private let base = URL(string: "https://example.test")!

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NotesStub.self]
        return URLSession(configuration: config)
    }

    private func makeClient(status: Int, body: String) -> MurmurAPIClient {
        NotesStub.script([(status, Data(body.utf8))])
        return MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())
    }

    private func report(steps: Int, done: Int, failed: Int) -> (status: Int, body: Data) {
        (200, Data(#"{"steps":\#(steps),"done":\#(done),"failed":\#(failed)}"#.utf8))
    }

    override func tearDown() {
        NotesStub.reset()
        super.tearDown()
    }

    // MARK: - The endpoints

    func testRunNoteJobsDecodesTheReport() async throws {
        let client = makeClient(status: 200, body: #"{"steps":4,"done":1,"failed":0}"#)
        let report = try await client.runNoteJobs()

        XCTAssertEqual(report.steps, 4)
        XCTAssertEqual(report.done, 1)
        XCTAssertEqual(report.failed, 0)
        XCTAssertFalse(report.isIdle)
    }

    func testRunNoteJobsPostsToTheQueueEndpointAsTheDevice() async throws {
        let client = makeClient(status: 200, body: #"{"steps":0,"done":0,"failed":0}"#)
        _ = try await client.runNoteJobs()

        let request = try XCTUnwrap(NotesStub.lastRequest)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/jobs/run")
        // The endpoint spends money per call, so it is device-authenticated rather than public.
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer mk_test")
    }

    func testRunNoteJobsSurfacesAnUnauthorisedDevice() async throws {
        let client = makeClient(status: 401, body: #"{"error":"unauthorized"}"#)

        do {
            _ = try await client.runNoteJobs()
            XCTFail("expected an error")
        } catch let error as APIError {
            XCTAssertEqual(error, .unauthorized)
        }
    }

    func testRunNoteJobsRejectsAnUnreadableReportRatherThanInventingZeroes() async throws {
        // Zeroes would read as "queue empty" and stop the driver. A body it cannot parse is not
        // evidence of anything, so it has to be an error.
        let client = makeClient(status: 200, body: #"{"steps":"four"}"#)

        do {
            _ = try await client.runNoteJobs()
            XCTFail("expected an error")
        } catch let error as APIError {
            XCTAssertEqual(error, .rejected("unreadable job report"))
        }
    }

    func testRegenerateAcceptsA202() async throws {
        let client = makeClient(status: 202, body: #"{"queued":true}"#)
        try await client.regenerateNotes(captureId: "abc")   // must not throw
    }

    func testRegeneratePostsToTheCapturesNotesPath() async throws {
        let client = makeClient(status: 202, body: #"{"queued":true,"model":"claude"}"#)
        try await client.regenerateNotes(captureId: "cap_1")

        let request = try XCTUnwrap(NotesStub.lastRequest)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/captures/cap_1/notes")
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer mk_test")
    }

    func testRegenerateTreatsAServerErrorAsRetryable() async throws {
        let client = makeClient(status: 503, body: "")

        do {
            try await client.regenerateNotes(captureId: "abc")
            XCTFail("expected an error")
        } catch let error as APIError {
            XCTAssertTrue(error.isRetryable)
        }
    }

    // MARK: - Driving the queue

    private func makeLoopClient(_ script: [(status: Int, body: Data)]) -> MurmurAPIClient {
        NotesStub.script(script)
        return MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())
    }

    /// No pause between the confirming probes, so the loop tests run at full speed.
    private var promptBounds: NoteQueueBounds {
        NoteQueueBounds(maxIterations: 50, maxDuration: 30, idleConfirmDelay: 0)
    }

    func testNudgeKeepsCallingWhileTheServerReportsProgress() async throws {
        // Three productive passes, then nothing. One call could never finish this job: the
        // server's function ceiling means a long lecture needs one invocation per step.
        let client = makeLoopClient([
            report(steps: 1, done: 0, failed: 0),
            report(steps: 1, done: 0, failed: 0),
            report(steps: 1, done: 1, failed: 0),
            report(steps: 0, done: 0, failed: 0),
        ])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.steps, 3)
        XCTAssertEqual(outcome.done, 1)
        // Three productive calls, then two idle ones to confirm the queue is really empty.
        XCTAssertEqual(outcome.iterations, 5)
    }

    func testNudgeDoesNotBelieveASingleIdleReport() async throws {
        // `{0,0,0}` means "queue empty" *or* "lost three claim races and gave up". Treating the
        // first one as empty abandons a half-generated lecture whenever another worker — the
        // server's own eager drain after a sync, say — happened to be holding the job.
        let client = makeLoopClient([
            report(steps: 0, done: 0, failed: 0),
            report(steps: 2, done: 1, failed: 0),
            report(steps: 0, done: 0, failed: 0),
            report(steps: 0, done: 0, failed: 0),
        ])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.iterations, 4)
        XCTAssertEqual(outcome.done, 1)
    }

    func testNudgeStopsOnTwoIdleReportsWithoutCallingAgain() async throws {
        let client = makeLoopClient([report(steps: 0, done: 0, failed: 0)])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.iterations, 2)
        XCTAssertEqual(NotesStub.callCount, 2)
    }

    func testNudgeStopsAtTheIterationLimitRatherThanLoopingForever() async throws {
        // A server that always claims progress must not be able to hold the phone's radio open
        // indefinitely — every iteration can cost a model call.
        let client = makeLoopClient([report(steps: 1, done: 0, failed: 0)])
        let bounds = NoteQueueBounds(maxIterations: 3, maxDuration: 30, idleConfirmDelay: 0)

        let outcome = await NoteJobDriver().nudge(using: client, bounds: bounds)

        XCTAssertEqual(outcome.stoppedBecause, .iterationLimit)
        XCTAssertEqual(outcome.iterations, 3)
        XCTAssertEqual(NotesStub.callCount, 3)
    }

    func testNudgeStopsOnTheWallClockEvenWhenIterationsRemain() async throws {
        let client = makeLoopClient([report(steps: 1, done: 0, failed: 0)])
        // Already expired: the first bound check should end the loop before any call is made.
        let bounds = NoteQueueBounds(maxIterations: 50, maxDuration: 0, idleConfirmDelay: 0)

        let outcome = await NoteJobDriver().nudge(using: client, bounds: bounds)

        XCTAssertEqual(outcome.stoppedBecause, .timeLimit)
        XCTAssertEqual(NotesStub.callCount, 0)
    }

    func testNudgeSwallowsAnUnreachableServer() async throws {
        // A nudge that cannot land costs nothing — the job is durably queued server-side and the
        // next refresh picks it up. It must not throw, and it must not become a user-facing error.
        let client = makeLoopClient([(503, Data())])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .unreachable)
        XCTAssertEqual(outcome.iterations, 0)
    }

    func testNudgeGivesUpImmediatelyOnARevokedDevice() async throws {
        let client = makeLoopClient([(401, Data(#"{"error":"unauthorized"}"#.utf8))])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        // Retrying a revoked key just burns battery against a server that will keep saying no.
        XCTAssertEqual(outcome.stoppedBecause, .unreachable)
        XCTAssertEqual(NotesStub.callCount, 1)
    }

    func testNudgeStopsWhenCancelled() async throws {
        // What backgrounding the app looks like: the loop is told to stop, stops between calls,
        // and leaves the rest of the job queued on the server rather than half-applied.
        let client = makeLoopClient([report(steps: 1, done: 0, failed: 0)])
        let bounds = NoteQueueBounds(maxIterations: 1_000_000, maxDuration: 30, idleConfirmDelay: 0)
        let driver = NoteJobDriver()

        let task = Task { await driver.nudge(using: client, bounds: bounds) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()

        let outcome = await task.value
        XCTAssertEqual(outcome.stoppedBecause, .cancelled)
    }

    func testASecondNudgeFoldsIntoTheRunningOne() async throws {
        // Two loops against one queue would race for claims and double the spend, and each would
        // make the other's idle reports meaningless.
        let client = makeLoopClient([report(steps: 0, done: 0, failed: 0)])
        let driver = NoteJobDriver()
        let slow = NoteQueueBounds(maxIterations: 50, maxDuration: 30, idleConfirmDelay: 1)

        let first = Task { await driver.nudge(using: client, bounds: slow) }
        // The first loop is parked in its confirming pause by now.
        try await Task.sleep(for: .milliseconds(100))

        let second = await driver.nudge(using: client, bounds: slow)
        XCTAssertEqual(second.stoppedBecause, .alreadyRunning)
        XCTAssertEqual(second.iterations, 0)

        let outcome = await first.value
        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
    }
}
