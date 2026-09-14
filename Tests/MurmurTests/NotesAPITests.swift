import XCTest
@testable import MurmurKit

/// Intercepts requests and answers from a queued script, so a *loop* of calls can be tested
/// against a specific sequence of server answers rather than one canned reply.
///
/// Same shape as the stub in `MurmurAPIClientTests`, extended in the one way the note queue needs:
/// the responses are a list, and the last one repeats forever once the list runs out. That is
/// what lets a test say "claim nothing three times while work is still outstanding, then finish
/// it" — which is the only way to exercise a driver whose whole job is deciding when to stop
/// asking.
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

    /// A response from a server that reports what the queue still owes.
    private func report(
        steps: Int = 0, done: Int = 0, failed: Int = 0,
        outstanding: Int, retryInMs: Int = 0
    ) -> (status: Int, body: Data) {
        let body = #"{"steps":\#(steps),"done":\#(done),"failed":\#(failed),"#
            + #""outstanding":\#(outstanding),"retryInMs":\#(retryInMs)}"#
        return (200, Data(body.utf8))
    }

    /// A response from a deployment older than `outstanding` — counts and nothing else.
    private func legacyReport(steps: Int = 0, done: Int = 0, failed: Int = 0) -> (status: Int, body: Data) {
        (200, Data(#"{"steps":\#(steps),"done":\#(done),"failed":\#(failed)}"#.utf8))
    }

    override func tearDown() {
        NotesStub.reset()
        super.tearDown()
    }

    // MARK: - The endpoints

    func testRunNoteJobsDecodesTheReport() async throws {
        let client = makeClient(status: 200, body: #"{"steps":4,"done":1,"failed":0,"outstanding":2,"retryInMs":5000}"#)
        let report = try await client.runNoteJobs()

        XCTAssertEqual(report.steps, 4)
        XCTAssertEqual(report.done, 1)
        XCTAssertEqual(report.failed, 0)
        XCTAssertEqual(report.outstanding, 2)
        XCTAssertEqual(report.retryInMs, 5000)
        XCTAssertFalse(report.isIdle)
    }

    func testRunNoteJobsDecodesAnOlderServerWithoutTheQueueFields() async throws {
        // An app can ship ahead of its backend. Missing fields must read as "this server does not
        // say", not as "the queue is empty" — the second is a lie that abandons a lecture.
        let client = makeClient(status: 200, body: #"{"steps":0,"done":0,"failed":0}"#)
        let report = try await client.runNoteJobs()

        XCTAssertNil(report.outstanding)
        XCTAssertNil(report.retryInMs)
        XCTAssertTrue(report.isIdle)
    }

    func testRunNoteJobsPostsToTheQueueEndpointAsTheDevice() async throws {
        let client = makeClient(status: 200, body: #"{"steps":0,"done":0,"failed":0,"outstanding":0}"#)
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
        // Zeroes would read as a report, and a report is what the loop reasons from. A body it
        // cannot parse is not evidence of anything, so it has to be an error.
        let client = makeClient(status: 200, body: #"{"steps":"four"}"#)

        do {
            _ = try await client.runNoteJobs()
            XCTFail("expected an error")
        } catch let error as APIError {
            XCTAssertEqual(error, .rejected("unreadable job report"))
        }
    }

    func testAnUnconfiguredDeploymentIsNotReportedAsATransientProblem() async throws {
        // A 503 normally means "try later". This one never heals on its own — the deployment has
        // no key — so saying "it will retry" would be false on the one screen where the user has
        // just pressed a button. The detail names the setting and never its value.
        let client = makeClient(
            status: 503, body: #"{"error":"not_configured","detail":"ANTHROPIC_API_KEY is not set"}"#
        )

        do {
            _ = try await client.runNoteJobs()
            XCTFail("expected an error")
        } catch let error as APIError {
            XCTAssertEqual(error, .notConfigured("ANTHROPIC_API_KEY is not set"))
            XCTAssertFalse(error.isRetryable)
            XCTAssertTrue(error.localizedDescription.contains("ANTHROPIC_API_KEY"))
        }
    }

    func testAnOrdinary503IsStillARetryableServerProblem() async throws {
        let client = makeClient(status: 503, body: "")

        do {
            _ = try await client.runNoteJobs()
            XCTFail("expected an error")
        } catch let error as APIError {
            XCTAssertEqual(error, .server(503))
            XCTAssertTrue(error.isRetryable)
        }
    }

    func testRegenerateAcceptsA202() async throws {
        let client = makeClient(status: 202, body: #"{"queued":true}"#)
        try await client.regenerateNotes(captureId: "abc")   // must not throw

        // Without this the test also passes against a method body that does nothing at all.
        XCTAssertEqual(NotesStub.callCount, 1)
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

    private var promptBounds: NoteQueueBounds {
        NoteQueueBounds(maxIterations: 50, maxDuration: 30, legacyConfirmDelay: 0)
    }

    /// The failure the whole design exists to prevent, as a test.
    ///
    /// Stop a 90-minute lecture: the sync fires the server's own eager drain, and the phone nudges
    /// at the same instant. The drain wins the claim and starts a 35-second model call, during
    /// which the row is `running` and `claimNextJob` will not touch it — so every `/api/jobs/run`
    /// returns `{0,0,0}` within *milliseconds*, three claim misses and out. Any rule that reads
    /// those counts as "nothing to do" stops here, two seconds in, with eight steps outstanding
    /// and nothing but a manual pull-to-refresh to recover.
    ///
    /// `outstanding` is what makes that case legible: the work is right there in the queue,
    /// somebody else is simply holding it.
    func testAContendedQueueIsNotMistakenForAnEmptyOne() async throws {
        let client = makeLoopClient([
            report(outstanding: 1, retryInMs: 0),   // held by the eager drain
            report(outstanding: 1, retryInMs: 0),   // still held
            report(outstanding: 1, retryInMs: 0),   // still held
            report(steps: 1, done: 1, outstanding: 0),
        ])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.done, 1)
        // Four calls, not two. A rule that believed the second `{0,0,0}` would have stopped with
        // `done == 0` and the lecture half generated.
        XCTAssertEqual(outcome.iterations, 4)
    }

    func testNudgeKeepsCallingWhileTheServerStillOwesWork() async throws {
        // One call could never finish this job: the server's function ceiling means a long
        // lecture needs roughly one invocation per step.
        let client = makeLoopClient([
            report(steps: 1, outstanding: 1),
            report(steps: 1, outstanding: 1),
            report(steps: 1, done: 1, outstanding: 0),
        ])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.steps, 3)
        XCTAssertEqual(outcome.done, 1)
        XCTAssertEqual(outcome.iterations, 3)
    }

    func testNudgeStopsOnTheFirstAnswerThatSaysNothingIsOutstanding() async throws {
        // No confirming probe needed when the server has actually been asked the right question.
        let client = makeLoopClient([report(steps: 2, done: 1, outstanding: 0)])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.iterations, 1)
        XCTAssertEqual(NotesStub.callCount, 1)
    }

    func testNudgeWaitsAsLongAsTheServerAsksBeforeAskingAgain() async throws {
        // `retryInMs` is how the server says "in someone else's hands" or "waiting out a backoff".
        // Ignoring it turns a backoff into a spin against a gate the phone cannot open.
        let client = makeLoopClient([
            report(outstanding: 1, retryInMs: 400),
            report(steps: 1, done: 1, outstanding: 0),
        ])

        let started = Date()
        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.iterations, 2)
        XCTAssertGreaterThanOrEqual(elapsed, 0.4)
    }

    func testNudgeWillNotSleepPastItsOwnDeadline() async throws {
        // Sleeping through the deadline and then noticing wastes the wait and, on a phone, holds
        // a background assertion for nothing.
        let client = makeLoopClient([report(outstanding: 1, retryInMs: 10_000)])
        let bounds = NoteQueueBounds(maxIterations: 50, maxDuration: 1, legacyConfirmDelay: 0)

        let started = Date()
        let outcome = await NoteJobDriver().nudge(using: client, bounds: bounds)
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(outcome.stoppedBecause, .timeLimit)
        XCTAssertEqual(NotesStub.callCount, 1)
        XCTAssertLessThan(elapsed, 5)
    }

    func testNudgeStopsAtTheIterationLimitRatherThanLoopingForever() async throws {
        // A server that always owes work must not be able to spend without limit — every
        // iteration can cost a model call.
        let client = makeLoopClient([report(steps: 1, outstanding: 1)])
        let bounds = NoteQueueBounds(maxIterations: 3, maxDuration: 30, legacyConfirmDelay: 0)

        let outcome = await NoteJobDriver().nudge(using: client, bounds: bounds)

        XCTAssertEqual(outcome.stoppedBecause, .iterationLimit)
        XCTAssertEqual(outcome.iterations, 3)
        XCTAssertEqual(NotesStub.callCount, 3)
    }

    func testNudgeStopsOnTheWallClockWhileIterationsRemain() async throws {
        // The deadline is fixed when the loop starts. Recomputing it each pass — an easy mistake —
        // means it never trips, and this run would end on the iteration limit instead.
        let client = makeLoopClient([report(steps: 1, outstanding: 1, retryInMs: 200)])
        let bounds = NoteQueueBounds(maxIterations: 8, maxDuration: 0.5, legacyConfirmDelay: 0)

        let outcome = await NoteJobDriver().nudge(using: client, bounds: bounds)

        XCTAssertEqual(outcome.stoppedBecause, .timeLimit)
        XCTAssertLessThan(outcome.iterations, 8)
        XCTAssertGreaterThan(outcome.iterations, 0)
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
        let client = makeLoopClient([report(steps: 1, outstanding: 1)])
        let bounds = NoteQueueBounds(maxIterations: 1_000_000, maxDuration: 30, legacyConfirmDelay: 0)
        let driver = NoteJobDriver()

        let task = Task { await driver.nudge(using: client, bounds: bounds) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()

        let outcome = await task.value
        XCTAssertEqual(outcome.stoppedBecause, .cancelled)
    }

    func testADriverWorksAgainAfterALoopHasFinished() async throws {
        // The "is a loop already running" flag has to be cleared on *every* exit. Left set, the
        // driver is permanently wedged and every later nudge in the app's lifetime is a no-op —
        // silently, because nothing about a folded nudge is visible.
        let client = makeLoopClient([report(steps: 1, done: 1, outstanding: 0)])
        let driver = NoteJobDriver()

        let first = await driver.nudge(using: client, bounds: promptBounds)
        XCTAssertEqual(first.stoppedBecause, .queueEmpty)

        let second = await driver.nudge(using: client, bounds: promptBounds)
        XCTAssertEqual(second.stoppedBecause, .queueEmpty)
        XCTAssertEqual(second.iterations, 1)
        XCTAssertEqual(NotesStub.callCount, 2)
    }

    func testASecondNudgeFoldsIntoTheRunningOne() async throws {
        // Two loops against one queue would race for claims and double the spend.
        let client = makeLoopClient([
            report(outstanding: 1, retryInMs: 1_000),
            report(steps: 1, done: 1, outstanding: 0),
        ])
        let driver = NoteJobDriver()
        // Hoisted out of the closure: `promptBounds` is a property, so reading it inside a `Task`
        // would capture the test case itself across a concurrency boundary.
        let bounds = promptBounds

        let first = Task { await driver.nudge(using: client, bounds: bounds) }
        try await Task.sleep(for: .milliseconds(100))   // the loop is in its wait by now

        let second = await driver.nudge(using: client, bounds: promptBounds)
        XCTAssertEqual(second.stoppedBecause, .alreadyRunning)
        XCTAssertEqual(second.iterations, 0)

        let outcome = await first.value
        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
    }

    func testANudgeArrivingMidLoopIsDeferredRatherThanDropped() async throws {
        // A running loop has already decided what the queue contained; a caller arriving after
        // that has news it does not — `regenerate()` has just queued a premium job. Dropping the
        // request means that job gets no push at all until the user refreshes by hand.
        let client = makeLoopClient([
            report(outstanding: 1, retryInMs: 500),      // the loop parks here
            report(outstanding: 0),                      // would stop, but a rerun was requested
            report(steps: 1, done: 1, outstanding: 0),   // the newly queued job, worked
        ])
        let driver = NoteJobDriver()
        let bounds = promptBounds

        let loop = Task { await driver.nudge(using: client, bounds: bounds) }
        try await Task.sleep(for: .milliseconds(100))
        await driver.requestRerun()

        let outcome = await loop.value
        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.iterations, 3)   // two without the deferred rerun
        XCTAssertEqual(outcome.done, 1)
    }

    // MARK: - Against a server that predates `outstanding`

    func testAgainstAnOlderServerASingleIdleReportIsNotBelieved() async throws {
        // Same ambiguity, no field to resolve it: `{0,0,0}` means "queue empty" *or* "lost three
        // claim races". All the client can do is ask again after long enough to matter.
        let client = makeLoopClient([
            legacyReport(),
            legacyReport(steps: 2, done: 1),
            legacyReport(),
            legacyReport(),
        ])
        let bounds = NoteQueueBounds(maxIterations: 50, maxDuration: 30, legacyConfirmDelay: 0.05)

        let outcome = await NoteJobDriver().nudge(using: client, bounds: bounds)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.iterations, 4)
        XCTAssertEqual(outcome.done, 1)
    }

    func testAgainstAnOlderServerTheConfirmingProbeActuallyWaits() async throws {
        // The delay is the entire mechanism on this path — a confirmation asked a millisecond
        // later just re-reads the same contended answer. A regression that skipped the sleep would
        // look identical in every other test, so this one measures it.
        let client = makeLoopClient([legacyReport()])
        let bounds = NoteQueueBounds(maxIterations: 50, maxDuration: 30, legacyConfirmDelay: 0.4)

        let started = Date()
        let outcome = await NoteJobDriver().nudge(using: client, bounds: bounds)
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.iterations, 2)
        XCTAssertGreaterThanOrEqual(elapsed, 0.4)
    }

    func testTheDefaultLegacyDelayOutlastsAWholeServerSideStep() async throws {
        // A worker holds a claimed row for up to MAX_STEP_MS (40s), during which every caller is
        // told {0,0,0} within milliseconds. A confirmation shorter than that confirms nothing.
        XCTAssertGreaterThan(NoteQueueBounds.default.legacyConfirmDelay, 40)
    }

    func testTheDefaultBoundsLeaveRoomForALongLecture() async throws {
        // ~8 steps for a 90-minute lecture, one per invocation in the worst case.
        XCTAssertGreaterThanOrEqual(NoteQueueBounds.default.maxIterations, 8)
        // …and enough wall clock that those steps are not cut off at typical model latency.
        XCTAssertGreaterThanOrEqual(
            NoteQueueBounds.default.maxDuration / Double(NoteQueueBounds.default.maxIterations),
            20
        )
    }
}
