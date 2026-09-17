import XCTest
@testable import MurmurKit

/// The backend's timing constants, copied by hand.
///
/// A Swift test cannot import `backend/src/`, so these are a known and deliberate drift risk —
/// and the *point* of the risk is that it shows up here rather than on a phone. Every assertion
/// that uses them is a relationship, never a restatement: raise `DRAIN_BUDGET_MS` in TypeScript,
/// copy the new number into this enum, and whichever client-side bound no longer outlasts it
/// fails. That is exactly the mismatch that produced "request timed out" on a server that was
/// working normally — `DRAIN_BUDGET_MS` went from 50,000 to 290,000 when the project moved to
/// Vercel Pro and `URLSession`'s sixty-second default did not move with it, because nothing
/// connected the two.
///
/// Shared between `NotesAPITests` and `MurmurAPIClientTests`, which assert different halves of
/// the same chain.
enum ServerTiming {

    /// `DRAIN_BUDGET_MS` (`backend/src/notes/job.ts`) — the longest one `POST /api/jobs/run` can
    /// spend working the queue.
    static let drainBudget: TimeInterval = 290

    /// `MAX_STEP_MS.automatic` (`backend/src/notes/job.ts`) — the longest one job step of the
    /// automatic pass can take, and what a drain reserves before claiming one.
    ///
    /// Named for its path because on 2026-09-17 the server's step reserve became one number per
    /// `GenerationProfile`: the automatic pass every recording gets, and the premium pass a person
    /// asks for by tapping regenerate. This is the one to reach for by default — it is the step a
    /// caller is overwhelmingly likely to be waiting behind, and it is the one the server's own
    /// `HELD_JOB_POLL_MS` and sync budget are keyed to.
    static let maxStepAutomatic: TimeInterval = 95

    /// `MAX_STEP_MS.premium` (`backend/src/notes/job.ts`) — the longest one job step of a
    /// user-requested regeneration can take.
    ///
    /// 205 s: a 200 s model call (`MAX_GENERATION_MS.premium`) plus 5 s of database round trips.
    /// The budget behind it is not a latency measurement — the premium model has never been timed
    /// — but a structural bound: 16,000 output tokens, the cap both providers are given for one
    /// call, at the slowest emission rate the pipeline has ever measured. It exists because a live
    /// regenerate timed out against the automatic pass's 90 s on 2026-09-17.
    ///
    /// Nothing on the client had to change for it, and that is a finding rather than an
    /// assumption — every client bound is asserted against the server constant it is sized on, and
    /// the only one this number touches is `maxIterations`. See
    /// `testTheDefaultIterationsOutlastAHeldPremiumStep`.
    static let maxStepPremium: TimeInterval = 205

    /// `HELD_JOB_POLL_MS` (`backend/src/notes/job.ts`) — what the server says to wait when
    /// another worker holds the only remaining row.
    static let heldJobPoll: TimeInterval = 12

    /// `export const maxDuration = 300` on `app/api/jobs/run/route.ts` and
    /// `app/api/captures/route.ts` — the Vercel Pro ceiling at which the platform kills the
    /// function. The true upper bound on how long either request can be outstanding, and the
    /// thing a client timeout has to clear: `drainBudget` is only when the server stops claiming
    /// new work, and a response can still arrive between the two.
    static let functionCeiling: TimeInterval = 300

    /// `DRAIN_BUDGET_MS − MAX_STEP_MS.automatic` — the backend's own written budget for how long a
    /// `POST /api/captures` sync may take before its eager `after()` drain can no longer fit a
    /// step. See the comment on `DRAIN_BUDGET_MS`.
    ///
    /// Against the *automatic* step, which is what the backend's own comment on that callback now
    /// says too. A sync follows a transcript write, so the job its eager drain is most likely to
    /// find is the automatic one it has just queued; a sync slower than the premium step's own gap
    /// (85 s) loses only the ability to claim a *premium* row, which the next `/api/jobs/run`
    /// takes with the whole budget in hand. Keying this to the premium step would shorten the
    /// client's `capturePayload` deadline to protect against something that is not a deadline.
    static var syncBudget: TimeInterval { drainBudget - maxStepAutomatic }
}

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

    func testRegenerateReportsThatAJobWasAlreadyRunning() async throws {
        // The server no longer restarts an unfinished job, so the phone must stop claiming it
        // queued one. "Queued on a different, stronger model" under a job that is six chunks in
        // on the cheap model is wrong in both halves of the sentence.
        let client = makeClient(
            status: 202,
            body: #"{"queued":true,"alreadyRunning":true,"model":"gpt-5.6-luna"}"#
        )

        let queued = try await client.regenerateNotes(captureId: "cap_1")

        XCTAssertTrue(queued.alreadyRunning)
        // The model the *running* job carries, not the premium one that was asked for.
        XCTAssertEqual(queued.model, "gpt-5.6-luna")
    }

    func testRegenerateReportsAFreshlyQueuedJob() async throws {
        let client = makeClient(
            status: 202,
            body: #"{"queued":true,"alreadyRunning":false,"model":"claude-opus-5"}"#
        )

        let queued = try await client.regenerateNotes(captureId: "cap_1")

        XCTAssertFalse(queued.alreadyRunning)
        XCTAssertEqual(queued.model, "claude-opus-5")
    }

    func testRegenerateAgainstAServerThatSaysNeitherStillCountsAsQueued() async throws {
        // A 202 is the server saying the request was accepted. A body missing the two fields is
        // a deployment older than them, not a failure — throwing here would turn a successful
        // regenerate into an alert.
        let client = makeClient(status: 202, body: #"{"queued":true}"#)

        let queued = try await client.regenerateNotes(captureId: "cap_1")

        XCTAssertFalse(queued.alreadyRunning)
        XCTAssertNil(queued.model)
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

    /// Bounds that make a loop finish in test time.
    ///
    /// `retryDelay` is knocked down along with everything else: the production value rides out a
    /// cold start, and a suite that waited 2 + 4 + 8 seconds every time a stub answered 503
    /// would spend most of its run asleep.
    private var promptBounds: NoteQueueBounds {
        NoteQueueBounds(
            maxIterations: 50, maxDuration: 30, legacyConfirmDelay: 0, retryDelay: 0.01
        )
    }

    // MARK: - Watching for the signal

    /// Collects events off a `SyncActivity` so a test can assert on them after the fact.
    private actor EventLog {
        private var seen: [SyncEvent] = []
        func record(_ event: SyncEvent) { seen.append(event) }
        func all() -> [SyncEvent] { seen }
    }

    /// Drain a stream into a log until the task is cancelled.
    ///
    /// Returned rather than stored, because the test case is not `Sendable` and a `Task` that
    /// captured `self` would not compile under Swift 6.
    private func collect(
        _ stream: AsyncStream<SyncEvent>, into log: EventLog
    ) -> Task<Void, Never> {
        Task { for await event in stream { await log.record(event) } }
    }

    /// Give whatever was published time to reach the log.
    ///
    /// Publishing is an actor hop from inside the loop, so an event yielded microseconds before
    /// `nudge()` returns has not necessarily been recorded by the time the test looks. This is
    /// the wait, and it doubles as the "nothing arrived" window for the tests that assert none
    /// did. Every assertion below is on a count of zero or one, which is what makes those
    /// assertions independent of the stream's one-element coalescing buffer.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(200))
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

    // MARK: - Riding out a transient failure (finding 6)

    func testARetryableFailureIsRiddenOutRatherThanEndingTheLoop() async throws {
        // `APIError` exists to answer "could retrying work", and `SyncQueue` has always asked.
        // This loop did not: every error ended it permanently, so a cold-start 502 — the single
        // likeliest answer from a function nobody has hit in hours, which is exactly the state
        // it is in when a lecture finishes — abandoned a job that was perfectly fine.
        let client = makeLoopClient([
            (502, Data()),                                // cold start
            report(steps: 1, done: 1, outstanding: 0),    // and it was there all along
        ])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.done, 1)
        // The failed call is not an iteration: it cost no model call, so it must not spend the
        // money bound either.
        XCTAssertEqual(outcome.iterations, 1)
        XCTAssertEqual(NotesStub.callCount, 2)
    }

    func testATransportFailureMidLoopIsRiddenOutToo() async throws {
        // The Wi-Fi to cellular handoff, which is guaranteed to happen at some point during a
        // five-minute loop on a phone someone is carrying.
        let client = makeLoopClient([
            report(steps: 1, outstanding: 1),
            (504, Data()),                                // the gateway gave up on us
            report(steps: 1, done: 1, outstanding: 0),
        ])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.done, 1)
    }

    func testANonRetryableRefusalStillStopsAtOnce() async throws {
        // The other direction, and just as important: retrying a revoked key burns battery
        // against a server that will keep saying no. `isRetryable` is what tells the two apart,
        // so a fix that simply "retries three times on any error" fails here.
        let client = makeLoopClient([(401, Data(#"{"error":"unauthorized"}"#.utf8))])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .refused)
        XCTAssertEqual(NotesStub.callCount, 1)
    }

    func testRetryingIsBoundedRatherThanAStandOff() async throws {
        // An outage that outlasts a few seconds is better left to the next refresh than ground
        // against from a phone, so the retry budget is small and consecutive.
        let client = makeLoopClient([(503, Data())])
        let bounds = NoteQueueBounds(
            maxIterations: 50, maxDuration: 30, legacyConfirmDelay: 0,
            maxTransientRetries: 2, retryDelay: 0.01
        )

        let outcome = await NoteJobDriver().nudge(using: client, bounds: bounds)

        XCTAssertEqual(outcome.stoppedBecause, .unreachable)
        // The first call plus two retries, and then it gives up.
        XCTAssertEqual(NotesStub.callCount, 3)
    }

    func testTheRetryBudgetIsConsecutiveRatherThanCumulative() async throws {
        // A flaky connection that keeps recovering must not spend down the budget a genuine
        // outage will need; a counter that never resets would stop this loop on the third blip.
        let client = makeLoopClient([
            (503, Data()), report(steps: 1, outstanding: 1),
            (503, Data()), report(steps: 1, outstanding: 1),
            (503, Data()), report(steps: 1, done: 1, outstanding: 0),
        ])
        let bounds = NoteQueueBounds(
            maxIterations: 50, maxDuration: 30, legacyConfirmDelay: 0,
            maxTransientRetries: 1, retryDelay: 0.01
        )

        let outcome = await NoteJobDriver().nudge(using: client, bounds: bounds)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertEqual(outcome.done, 1)
    }

    // MARK: - Telling the screens something happened (finding 1)

    func testAFinishedJobTellsTheScreensToLookAgain() async throws {
        // The bug this whole seam exists for: the loop ran for minutes, succeeded at every step,
        // and the row that said "Notes pending" went on saying "Notes pending" until the user
        // happened to pull to refresh — which nothing ever suggested they should.
        let client = makeLoopClient([report(steps: 1, done: 1, outstanding: 0)])
        let activity = SyncActivity()
        let log = EventLog()
        let listener = collect(await activity.events(), into: log)

        let outcome = await NoteJobDriver(activity: activity)
            .nudge(using: client, bounds: promptBounds)
        await settle()
        listener.cancel()

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        let observed = await log.all()
        XCTAssertEqual(observed, [.notesChanged])
    }

    func testAnAbandonedJobAlsoTellsTheScreens() async throws {
        // A capture that gave up has just changed on the server too — and after the failure is
        // surfaced, it has something new to say. Silence here would be the same bug wearing a
        // different hat.
        let client = makeLoopClient([report(steps: 3, failed: 1, outstanding: 0)])
        let activity = SyncActivity()
        let log = EventLog()
        let listener = collect(await activity.events(), into: log)

        _ = await NoteJobDriver(activity: activity).nudge(using: client, bounds: promptBounds)
        await settle()
        listener.cancel()

        let observed = await log.all()
        XCTAssertEqual(observed, [.notesChanged])
    }

    func testIntermediateStepsDoNotWakeTheScreens() async throws {
        // Seven chunk summaries do not change a single pixel: the capture is `generating`
        // before and after each one. Publishing per step would have a 90-minute lecture reload
        // the library seven times to redraw the same rows, fighting whatever the user is doing.
        let client = makeLoopClient([
            report(steps: 1, outstanding: 1),
            report(steps: 1, outstanding: 1),
            report(steps: 1, done: 1, outstanding: 0),
        ])
        let activity = SyncActivity()
        let log = EventLog()
        let listener = collect(await activity.events(), into: log)

        let outcome = await NoteJobDriver(activity: activity)
            .nudge(using: client, bounds: promptBounds)
        await settle()
        listener.cancel()

        XCTAssertEqual(outcome.iterations, 3)
        // One, for the one thing that finished.
        let observed = await log.all()
        XCTAssertEqual(observed, [.notesChanged])
    }

    func testABoundedExitSaysNothingAtAll() async throws {
        // The one publish that must never happen. A bound exit leaves captures `generating`,
        // and the library nudges whenever it sees one — so an event here would be reload →
        // nudge → fresh loop → bound → event, forever, at up to one model call per iteration.
        // The bounds exist to cap spend; a signal that re-enters the loop uncaps them.
        let client = makeLoopClient([report(steps: 1, outstanding: 4)])
        let bounds = NoteQueueBounds(
            maxIterations: 3, maxDuration: 30, legacyConfirmDelay: 0, retryDelay: 0.01
        )
        let activity = SyncActivity()
        let log = EventLog()
        let listener = collect(await activity.events(), into: log)

        let outcome = await NoteJobDriver(activity: activity).nudge(using: client, bounds: bounds)
        await settle()
        listener.cancel()

        XCTAssertEqual(outcome.stoppedBecause, .iterationLimit)
        let observed = await log.all()
        XCTAssertEqual(observed, [])
    }

    func testARefusedServerSaysNothingToTheScreensEither() async throws {
        // A refusal is surfaced through `alert`, not through `SyncActivity`. The two are for
        // different things: an event means "re-fetch, something changed", and nothing changed.
        let client = makeLoopClient([(401, Data())])
        let activity = SyncActivity()
        let log = EventLog()
        let listener = collect(await activity.events(), into: log)

        _ = await NoteJobDriver(activity: activity).nudge(using: client, bounds: promptBounds)
        await settle()
        listener.cancel()

        let observed = await log.all()
        XCTAssertEqual(observed, [])
    }

    // MARK: - What is left when a bound ends the loop

    func testABoundedExitReportsTheWorkItKnowsIsStillOutstanding() async throws {
        // Not a stopping condition — the loop already stopped — but the difference between "it
        // finished and then noticed the clock" and "a lecture is half generated". The caller
        // cannot tell those apart from `stoppedBecause` alone.
        let client = makeLoopClient([report(steps: 1, outstanding: 4)])
        let bounds = NoteQueueBounds(
            maxIterations: 2, maxDuration: 30, legacyConfirmDelay: 0, retryDelay: 0.01
        )

        let outcome = await NoteJobDriver().nudge(using: client, bounds: bounds)

        XCTAssertEqual(outcome.stoppedBecause, .iterationLimit)
        XCTAssertEqual(outcome.outstanding, 4)
    }

    func testADeferredRerunIsReportedRatherThanSilentlyDropped() async throws {
        // A rerun requested mid-loop used to be cleared by the loop's `defer` when a bound
        // ended it, so a job queued during the last few iterations got no push and nothing
        // anywhere recorded that. Re-entering the loop instead would defeat the bounds, so it
        // is reported: the next foreground or refresh is what re-drives it.
        let client = makeLoopClient([report(steps: 1, outstanding: 1, retryInMs: 30)])
        let bounds = NoteQueueBounds(
            maxIterations: 3, maxDuration: 30, legacyConfirmDelay: 0, retryDelay: 0.01
        )
        let driver = NoteJobDriver()

        let loop = Task { await driver.nudge(using: client, bounds: bounds) }
        try await Task.sleep(for: .milliseconds(20))
        await driver.requestRerun()

        let outcome = await loop.value
        XCTAssertEqual(outcome.stoppedBecause, .iterationLimit)
        XCTAssertTrue(outcome.rerunPending)
    }

    func testAQueueThatEmptiesReportsNoPendingRerun() async throws {
        let client = makeLoopClient([report(steps: 1, done: 1, outstanding: 0)])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .queueEmpty)
        XCTAssertFalse(outcome.rerunPending)
        XCTAssertEqual(outcome.outstanding, 0)
    }

    // MARK: - The broadcaster itself

    func testEveryListenerHearsAnEvent() async throws {
        let activity = SyncActivity()
        let first = EventLog()
        let second = EventLog()
        let a = collect(await activity.events(), into: first)
        let b = collect(await activity.events(), into: second)
        try await Task.sleep(for: .milliseconds(20))

        await activity.publish(.capturesChanged)
        await settle()
        a.cancel()
        b.cancel()

        // Two screens can be alive at once — the library is still mounted underneath a capture's
        // detail view — and both have to react.
        let byFirst = await first.all()
        let bySecond = await second.all()
        XCTAssertEqual(byFirst, [.capturesChanged])
        XCTAssertEqual(bySecond, [.capturesChanged])
    }

    func testACancelledListenerIsForgotten() async throws {
        // A detail screen is pushed and popped over and over in one session. Continuations that
        // outlived their screens would accumulate for the life of the process.
        let activity = SyncActivity()
        let log = EventLog()
        let listener = collect(await activity.events(), into: log)
        try await Task.sleep(for: .milliseconds(20))
        let whileListening = await activity.subscriberCount
        XCTAssertEqual(whileListening, 1)

        listener.cancel()
        _ = await listener.value
        try await Task.sleep(for: .milliseconds(100))

        let afterCancelling = await activity.subscriberCount
        XCTAssertEqual(afterCancelling, 0)
    }

    func testNudgeGivesUpImmediatelyOnARevokedDevice() async throws {
        let client = makeLoopClient([(401, Data(#"{"error":"unauthorized"}"#.utf8))])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        // Retrying a revoked key just burns battery against a server that will keep saying no.
        XCTAssertEqual(outcome.stoppedBecause, .refused)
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

    // MARK: - The defaults against the server's own timing chain
    //
    // Every assertion below is a *relationship* to a server constant, not a restatement of a
    // number. A Swift file cannot import `backend/src/notes/job.ts`, so the server's side is
    // copied into the three constants here — a known drift risk, called out where they are
    // declared — but the relationships are what these tests protect, and they are exactly the
    // ones that broke when the deployment moved from Vercel Hobby to Pro on 2026-09-16 and the
    // whole chain was re-derived. Raising one of these bounds without the others fails here.

    private static let serverDrainBudget = ServerTiming.drainBudget
    private static let serverMaxStep = ServerTiming.maxStepAutomatic
    private static let serverMaxStepPremium = ServerTiming.maxStepPremium
    private static let serverHeldJobPoll = ServerTiming.heldJobPoll

    func testTheDefaultLegacyDelayOutlastsAWholeServerSideStep() async throws {
        // A worker holds a claimed row for up to MAX_STEP_MS, during which every caller is told
        // {0,0,0} within milliseconds. A confirmation shorter than that confirms nothing — it
        // asks the same contended question twice and believes the second answer.
        //
        // Against the automatic step, and deliberately not the premium one, because this delay is
        // only ever used against a server too old to report `outstanding` — and any such server
        // predates the two-budget split and has exactly one 95 s step for every job. Sizing this
        // to 205 s would make every legacy confirmation three and a half minutes to guard against
        // a step that server cannot run.
        XCTAssertGreaterThan(NoteQueueBounds.default.legacyConfirmDelay, Self.serverMaxStep)
    }

    func testTheDefaultIterationsOutlastAHeldPremiumStep() async throws {
        // The one client bound the server's two-budget split actually touches, asserted rather
        // than assumed — the whole point of this section is that "the client did not have to
        // change" is a claim somebody has to check.
        //
        // When another worker holds the only remaining row, the server answers `retryInMs =
        // HELD_JOB_POLL_MS` and the phone spends one iteration on each such poll. That interval is
        // keyed server-side to the *automatic* step, because `queueOutlook` counts rows and cannot
        // see which path a held one is on. So waiting out a full-length premium step costs
        // ⌈205 / 12⌉ = 18 iterations, where an automatic step costs ⌈95 / 12⌉ = 8.
        //
        // 24 covers it. If the premium budget ever rises far enough that it does not, the fix is
        // here or in HELD_JOB_POLL_MS, and this line is what says so — rather than a phone that
        // quietly stops nudging halfway through somebody's regeneration.
        let polls = Int((Self.serverMaxStepPremium / Self.serverHeldJobPoll).rounded(.up))
        XCTAssertGreaterThanOrEqual(NoteQueueBounds.default.maxIterations, polls)

        // And the wall clock has to cover the same wait, or the loop ends on time rather than on
        // iterations and the count above never gets spent.
        XCTAssertGreaterThan(NoteQueueBounds.default.maxDuration, Self.serverMaxStepPremium)
    }

    func testTheDefaultTimeBoundOutlastsOneWholeServerSideDrain() async throws {
        // New with Vercel Pro, and the sharpest of these. One invocation can now occupy a whole
        // DRAIN_BUDGET_MS, so a time bound below it would let the loop give up *while a call it
        // made was still working* — the phone abandoning work it had already paid for. Under
        // Hobby a whole drain was 50s against this bound's 300s and could not come close.
        XCTAssertGreaterThan(NoteQueueBounds.default.maxDuration, Self.serverDrainBudget)
    }

    func testTheDefaultBoundsFinishALongLectureInOneNudge() async throws {
        // A 90-minute lecture at CHUNK_MAX_CHARS = 15,000: ~17,000 tokens of transcript over
        // 3,750 tokens per chunk is 5 chunks, so 5 summariseChunk + 1 synthesise = 6 model calls,
        // plus the free chunk-count step = 7 job steps.
        let steps = 7

        // Shape one — the phone does the work. A drain fits at least ⌊290 / 95⌋ = 3 whole steps.
        let stepsPerInvocation = Int(Self.serverDrainBudget / Self.serverMaxStep)
        let workingIterations = (steps + stepsPerInvocation - 1) / stepsPerInvocation
        XCTAssertGreaterThanOrEqual(NoteQueueBounds.default.maxIterations, workingIterations)

        // Shape two, and the one that costs more iterations — the post-sync `after()` drain on
        // /api/captures claims the row first and the phone only polls it out at HELD_JOB_POLL_MS.
        // Priced against the smoke script's deliberately pessimistic 134s upper bound for a
        // lecture rather than the ~40s measured on 2026-09-16, because the point of a bound is
        // the bad case. Shrinking HELD_JOB_POLL_MS server-side without raising maxIterations here
        // fails this line.
        let pessimisticLectureSeconds: TimeInterval = 134
        let pollingIterations = Int((pessimisticLectureSeconds / Self.serverHeldJobPoll).rounded(.up))
        XCTAssertGreaterThanOrEqual(NoteQueueBounds.default.maxIterations, pollingIterations)

        // …and the wall clock has to cover that same pessimistic lecture, with margin for the
        // 1.55× provider spread measured on identical input.
        XCTAssertGreaterThanOrEqual(
            NoteQueueBounds.default.maxDuration,
            pessimisticLectureSeconds * 1.55
        )
    }

    // MARK: - How long the phone waits, against what the server is allowed to take (defect 1)
    //
    // The bug, in one line: `MurmurAPIClient` set no timeout, so every request inherited
    // URLSession's sixty-second default while `POST /api/jobs/run` was entitled to work for
    // `DRAIN_BUDGET_MS` = 290 seconds. On a physical iPhone that read as "request timed out" on a
    // server that was mid-drain and perfectly healthy, and the phone then re-nudged a queue whose
    // previous call it had just abandoned.
    //
    // Every assertion below is a relationship to `ServerTiming`, for the same reason the bounds
    // above are. A blanket number would have been the same bug with a bigger constant.

    func testTheDrainTimeoutOutlastsTheServersDrainBudget() async throws {
        // The literal mismatch that produced the bug. 60 < 290; anything at all must be > 290.
        XCTAssertGreaterThan(MurmurAPITimeouts.default.queueDrain, ServerTiming.drainBudget)
    }

    func testTheDrainTimeoutOutlastsTheWholeFunctionCeilingNotJustTheDrainBudget() async throws {
        // The sharper of the two, and the one a careless fix gets wrong. `DRAIN_BUDGET_MS` is
        // when the server stops *claiming* new work; `maxDuration` is when the platform kills the
        // function. In the ten seconds between them the server is finishing a step it already
        // started and flushing a response. A client sized to 290 gives up inside that window —
        // a narrower version of the original bug rather than a fix for it.
        XCTAssertGreaterThan(MurmurAPITimeouts.default.queueDrain, ServerTiming.functionCeiling)
    }

    func testTheDrainTimeoutStaysInsideTheLoopsOwnBatteryBound() async throws {
        XCTAssertLessThan(MurmurAPITimeouts.default.queueDrain, NoteQueueBounds.default.maxDuration)
    }

    func testTheCapturePayloadTimeoutOutlastsTheServersOwnBudgetForASync() async throws {
        // Sized for a different reason and so a different number: nothing on the captures routes
        // blocks on a model call (the eager drain is in `after()`, past the response). What it
        // must outlast is the sync itself, which the backend budgets at DRAIN_BUDGET_MS −
        // MAX_STEP_MS before its drain can no longer fit a step.
        XCTAssertGreaterThan(MurmurAPITimeouts.default.capturePayload, ServerTiming.syncBudget)

        // And it is deliberately *not* the drain number. Holding a socket open for five and a
        // half minutes on a path that is never intentionally silent costs the radio for nothing.
        XCTAssertLessThan(
            MurmurAPITimeouts.default.capturePayload, MurmurAPITimeouts.default.queueDrain
        )
    }

    func testNoPerRequestBoundExceedsTheWholeTransferBound() async throws {
        // URLSession applies both. A `timeoutIntervalForResource` below a request's own
        // `timeoutInterval` silently caps the latter at itself, so tuning `queueDrain` would have
        // no effect whatsoever — the same invisible-mismatch failure this whole section exists
        // to catch, one layer down.
        let timeouts = MurmurAPITimeouts.default
        XCTAssertGreaterThanOrEqual(timeouts.resource, timeouts.queueDrain)
        XCTAssertGreaterThanOrEqual(timeouts.resource, timeouts.capturePayload)
        XCTAssertGreaterThanOrEqual(timeouts.resource, timeouts.standard)
    }

    func testTheSystemDefaultCouldNeverHaveSurvivedADrain() async throws {
        // Pinning the bug itself, against the real system value rather than a remembered one. If
        // Apple ever raises this past the drain budget the test stops meaning anything, which is
        // worth knowing; until then it is the reason none of these may be left unset.
        let systemDefault = URLSessionConfiguration.default.timeoutIntervalForRequest
        XCTAssertLessThan(systemDefault, ServerTiming.drainBudget)
        XCTAssertNotEqual(MurmurAPITimeouts.default.queueDrain, systemDefault)
    }

    func testRunNoteJobsAsksForTheDrainTimeoutRatherThanInheritingOne() async throws {
        // The wiring, not the arithmetic: a correct constant nobody stamps onto the request is
        // exactly as broken as no constant at all.
        let client = makeLoopClient([report(steps: 1, done: 1, outstanding: 0)])

        _ = try await client.runNoteJobs()

        let request = try XCTUnwrap(NotesStub.lastRequest)
        XCTAssertEqual(request.timeoutInterval, MurmurAPITimeouts.default.queueDrain)
    }

    func testRegenerateUsesTheStandardTimeoutBecauseItNeverWaitsForAModel() async throws {
        let client = makeClient(status: 202, body: #"{"model":"claude-opus-5"}"#)

        _ = try await client.regenerateNotes(captureId: "cap_1")

        let request = try XCTUnwrap(NotesStub.lastRequest)
        XCTAssertEqual(request.timeoutInterval, MurmurAPITimeouts.default.standard)
        // Explicitly *not* the drain number: this endpoint answers 202 the moment the row exists.
        XCTAssertNotEqual(request.timeoutInterval, MurmurAPITimeouts.default.queueDrain)
    }

    func testTheSessionCarriesTheWholeTransferBoundBecauseARequestCannot() async throws {
        // `timeoutIntervalForResource` has no per-request equivalent, which is the second reason
        // `URLSession.shared` could never have carried this configuration.
        let session = MurmurAPIClient.makeSession(timeouts: .default)
        defer { session.invalidateAndCancel() }

        XCTAssertEqual(
            session.configuration.timeoutIntervalForResource, MurmurAPITimeouts.default.resource
        )
        XCTAssertEqual(
            session.configuration.timeoutIntervalForRequest, MurmurAPITimeouts.default.standard
        )
    }

    // MARK: - Transient stays silent, permanent does not (defect 2)
    //
    // The loop has always known the difference — `APIError.isRetryable` is the whole reason that
    // type distinguishes its cases — and has always thrown it away at the boundary, reporting
    // every failure as `.unreachable` with nothing attached. During the first real end-to-end run
    // the deployment answered `503 not_configured` to every single nudge and the app showed
    // nothing at all: the capture sat on "Notes pending" indefinitely.

    /// A `503 not_configured`, exactly as the deployment sent it.
    private func notConfigured(detail: String = "ANTHROPIC_API_KEY") -> (status: Int, body: Data) {
        (503, Data(#"{"error":"not_configured","detail":"\#(detail)"}"#.utf8))
    }

    func testAnUnconfiguredDeploymentRaisesSomethingTheUserCanActOn() async throws {
        let client = makeLoopClient([notConfigured()])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .refused)
        XCTAssertEqual(outcome.alert, .serverNotConfigured)
        // And not retried: a key that is absent from the environment is still absent in two
        // seconds, so the three transient retries would be three requests spent proving it.
        XCTAssertEqual(NotesStub.callCount, 1)
    }

    func testARevokedDeviceRaisesSomethingTheUserCanActOn() async throws {
        let client = makeLoopClient([(401, Data(#"{"error":"unauthorized"}"#.utf8))])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .refused)
        XCTAssertEqual(outcome.alert, .deviceNotAuthorised)
    }

    func testAnOrdinaryServerErrorStaysSilent() async throws {
        // The other direction, and the one that keeps this from becoming noise: a 500 is a blip,
        // the job is durable, and the next refresh retries. Saying "couldn't reach the server"
        // on every subway journey teaches the user to ignore the line that matters.
        let client = makeLoopClient([(500, Data())])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .unreachable)
        XCTAssertNil(outcome.alert)
    }

    func testAnOrdinary503StaysSilentEvenThoughNotConfiguredIsAlsoA503() async throws {
        // Same status code, opposite treatment. The body is the only thing that tells them apart,
        // which is why `throwIfFailure` reads it before falling back to `.server`.
        let client = makeLoopClient([(503, Data(#"{"error":"upstream_unavailable"}"#.utf8))])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .unreachable)
        XCTAssertNil(outcome.alert)
    }

    func testARefusalCanBePermanentAndStillBeNobodysBusiness() async throws {
        // `.refused` and "show the user something" are two different questions, and conflating
        // them would put a malformed-request detail on a library row about a lecture. A 400 on
        // the queue endpoint is a bug in this app, not an action for the person holding it.
        let client = makeLoopClient([(400, Data(#"{"error":"invalid_request"}"#.utf8))])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)

        XCTAssertEqual(outcome.stoppedBecause, .refused)
        XCTAssertNil(outcome.alert)
    }

    func testEveryErrorKindIsEitherSilentOrActionableAndNeverBoth() async throws {
        // The whole of `APIError`, so a case added later has to be classified on purpose rather
        // than falling into whichever branch the compiler happens to allow. A timeout arrives as
        // `.transport`, which is why there is no separate case for one.
        let expected: [(APIError, NoteQueueAlert?)] = [
            (.notConfigured("ANTHROPIC_API_KEY"), .serverNotConfigured),
            (.unauthorized, .deviceNotAuthorised),
            (.forbidden, nil),
            (.rejected("title must be a non-empty string"), nil),
            (.server(500), nil),
            (.transport("The request timed out."), nil),
        ]

        for (error, alert) in expected {
            XCTAssertEqual(NoteQueueAlert(error), alert, "\(error)")
            // Anything worth telling the user about must be permanent: raising an alert for
            // something that heals on its own is the noise this design is avoiding.
            if alert != nil {
                XCTAssertFalse(error.isRetryable, "\(error)")
            }
        }
    }

    func testTheServersOwnWordingNeverReachesTheScreen() async throws {
        // `not_configured` carries a `detail` that names the missing setting. That is operator
        // vocabulary, it means nothing to a reader, and it is the field most likely to grow a
        // value in it the first time somebody makes the backend message "more helpful". It is
        // dropped at the boundary rather than trusted.
        let secretish = "ANTHROPIC_API_KEY"
        let client = makeLoopClient([notConfigured(detail: secretish)])

        let outcome = await NoteJobDriver().nudge(using: client, bounds: promptBounds)
        let alert = try XCTUnwrap(outcome.alert)

        XCTAssertFalse(alert.message.contains(secretish))
        XCTAssertFalse(alert.rowNote.contains(secretish))
        XCTAssertFalse(alert.message.contains("ANTHROPIC"))
        // The error itself does carry it — it is useful in a log — so the assertions above are
        // testing a deliberate drop rather than an empty pipe.
        XCTAssertTrue(APIError.notConfigured(secretish).localizedDescription.contains(secretish))
    }

    func testBothAlertsSayWhatToDoAndThatNothingIsLost() async throws {
        // A permanent failure the user cannot interpret is the same as no message: the whole
        // point is that somebody reading it knows what happened to their lecture.
        for alert in NoteQueueAlert.allCases {
            XCTAssertFalse(alert.rowNote.isEmpty, "\(alert)")
            XCTAssertTrue(alert.message.contains("safe"), "\(alert)")
            XCTAssertGreaterThan(alert.message.count, alert.rowNote.count, "\(alert)")
        }
    }

    // MARK: - When a standing alert goes away

    func testHealthStartsWithNothingToSay() async throws {
        XCTAssertNil(NoteQueueHealth().alert)
    }

    func testAPermanentRefusalRaisesTheAlert() async throws {
        var health = NoteQueueHealth()
        health.record(nudge(.refused, alert: .serverNotConfigured))
        XCTAssertEqual(health.alert, .serverNotConfigured)
    }

    func testOneSuccessfulCallRetiresTheAlert() async throws {
        // The only available proof that the deployment is configured and the key is valid is a
        // `/api/jobs/run` that was actually answered, which neither of those failures permits.
        var health = NoteQueueHealth(alert: .serverNotConfigured)
        health.record(nudge(.queueEmpty, iterations: 1))
        XCTAssertNil(health.alert)
    }

    func testATransientFailureNeitherRaisesNorRetiresAnything() async throws {
        // Both halves matter. It must not raise one — that is the noise — and it must not clear
        // one either, because an offline phone has learned nothing about the server's health and
        // blinking the message off would leave the capture back on a bare "Notes pending".
        var quiet = NoteQueueHealth()
        quiet.record(nudge(.unreachable))
        XCTAssertNil(quiet.alert)

        var standing = NoteQueueHealth(alert: .serverNotConfigured)
        standing.record(nudge(.unreachable))
        XCTAssertEqual(standing.alert, .serverNotConfigured)
    }

    func testANudgeThatFoldedIntoARunningLoopChangesNothing() async throws {
        // `.alreadyRunning` makes no request at all. Reading it as good news would blink the
        // banner off constantly: the library and a capture's detail screen both nudge on refresh,
        // so a second nudge landing on a live loop is the ordinary case rather than a rare one.
        var health = NoteQueueHealth(alert: .deviceNotAuthorised)
        health.record(nudge(.alreadyRunning))
        XCTAssertEqual(health.alert, .deviceNotAuthorised)
    }

    func testBeingCancelledOrBoundedChangesNothingEither() async throws {
        for reason: NoteQueueNudge.StopReason in [.cancelled, .iterationLimit, .timeLimit] {
            var health = NoteQueueHealth(alert: .serverNotConfigured)
            health.record(nudge(reason))
            XCTAssertEqual(health.alert, .serverNotConfigured, "\(reason)")
        }
    }

    func testARefusalThatCarriesNoAlertDoesNotClearAStandingOne() async throws {
        // A 400 stops the loop and says nothing. It also learned nothing about the key or the
        // deployment, so it must leave a standing message where it was.
        var health = NoteQueueHealth(alert: .serverNotConfigured)
        health.record(nudge(.refused, alert: nil))
        XCTAssertEqual(health.alert, .serverNotConfigured)
    }

    /// A nudge outcome with everything but the fields a health decision reads left at zero.
    private func nudge(
        _ reason: NoteQueueNudge.StopReason,
        iterations: Int = 0,
        alert: NoteQueueAlert? = nil
    ) -> NoteQueueNudge {
        NoteQueueNudge(
            iterations: iterations, steps: 0, done: 0, failed: 0, stoppedBecause: reason,
            outstanding: nil, rerunPending: false, alert: alert
        )
    }
}
