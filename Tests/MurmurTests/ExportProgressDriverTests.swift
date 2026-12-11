import os
import XCTest
@testable import MurmurKit

// MARK: - Doubles

/// A scripted `DriveExporting`. Each run id has a queue of answers for `export(id:)`; the last one
/// repeats once the queue is down to it. `runExports()` pops its queue and then answers "nothing
/// active", which is what a server with no work says.
private actor FakeExporter: DriveExporting {
    var exportScript: [String: [Result<ExportRunSummary, any Error>]] = [:]
    var runScript: [Result<ExportDrainReport, any Error>] = []
    var active: [ExportRunSummary] = []
    private(set) var exportCalls: [String: Int] = [:]
    private(set) var runCalls = 0
    private(set) var activeCalls = 0

    func script(_ id: String, _ answers: [Result<ExportRunSummary, any Error>]) { exportScript[id] = answers }
    func scriptRuns(_ answers: [Result<ExportDrainReport, any Error>]) { runScript = answers }
    func setActive(_ runs: [ExportRunSummary]) { active = runs }

    // A client that has been called but has not yet handed its request to the network: with
    // `holdBeforeDispatch()`, each call parks at that point until `releaseParked()`, then does
    // what `URLSession` does with a cancelled task (does not send) or counts itself dispatched.
    private var holdsBeforeDispatch = false
    private var parked: [CheckedContinuation<Void, Never>] = []
    /// Requests that reached the network.
    private(set) var dispatched = 0
    /// Parked requests whose task was cancelled. Outside the actor, so a test can read it in the
    /// same synchronous stretch as the `invalidate()` that caused it.
    nonisolated let cancelledWhileParked = OSAllocatedUnfairLock(initialState: 0)

    func holdBeforeDispatch() { holdsBeforeDispatch = true }
    var parkedCount: Int { parked.count }
    func releaseParked() {
        let waiting = parked
        parked = []
        for continuation in waiting { continuation.resume() }
    }

    private func beforeDispatch() async throws {
        if holdsBeforeDispatch {
            await withTaskCancellationHandler {
                await withCheckedContinuation { parked.append($0) }
            } onCancel: {
                cancelledWhileParked.withLock { $0 += 1 }
            }
            try Task.checkCancellation()
        }
        dispatched += 1
    }

    func export(id: String, items: ExportItemFilter) async throws -> ExportRunDetail {
        exportCalls[id, default: 0] += 1
        try await beforeDispatch()
        guard var queue = exportScript[id], let next = queue.first else {
            throw APIError.rejected("not_found")
        }
        if queue.count > 1 { queue.removeFirst(); exportScript[id] = queue }
        return ExportRunDetail(run: try next.get(), items: [])
    }

    func runExports() async throws -> ExportDrainReport {
        runCalls += 1
        try await beforeDispatch()
        guard !runScript.isEmpty else { return ExportDrainReport(steps: 0, active: 0, runs: []) }
        return try runScript.removeFirst().get()
    }

    func activeExports() async throws -> [ExportRunSummary] {
        activeCalls += 1
        try await beforeDispatch()
        return active
    }

    // Not used by the driver. Throwing rather than answering, so a driver that started calling one
    // of these would fail a test instead of being quietly satisfied.
    func googleConnection() async throws -> GoogleConnection? { throw APIError.rejected("unused") }
    func startGoogleConnect() async throws -> GoogleAuthStart { throw APIError.rejected("unused") }
    func googleSession(id: String) async throws -> GoogleSessionResult { throw APIError.rejected("unused") }
    func disconnectGoogle() async throws -> GoogleDisconnection { throw APIError.rejected("unused") }
    func setDefaultFolder(ref: String) async throws -> GoogleConnection { throw APIError.rejected("unused") }
    func startPicker(target: PickTarget, multiple: Bool) async throws -> GoogleAuthStart { throw APIError.rejected("unused") }
    func driveFolders() async throws -> [DriveFolderRef] { throw APIError.rejected("unused") }
    func createDriveFolder(name: String, parent: String, requestId: UUID, mapFolderId: String?) async throws -> DriveFolderRef { throw APIError.rejected("unused") }
    func mappings() async throws -> [FolderMapping] { throw APIError.rejected("unused") }
    func setMapping(folderId: String, ref: String) async throws -> DriveFolderRef { throw APIError.rejected("unused") }
    func removeMapping(folderId: String) async throws -> Bool { throw APIError.rejected("unused") }
    func startExport(_ request: ExportRequest) async throws -> ExportRunSummary { throw APIError.rejected("unused") }
    func retryExport(id: String, itemIds: [String]?) async throws -> ExportRunSummary { throw APIError.rejected("unused") }
    func cancelExport(id: String) async throws -> ExportRunSummary { throw APIError.rejected("unused") }
    func captureExports(captureId: String) async throws -> [CaptureExportLocation] { throw APIError.rejected("unused") }
}

/// Records every wait. Immediate by default; gated, each wait parks until the test releases it,
/// which is how a test holds a loop still at a known point.
private actor Sleeper {
    private(set) var recorded: [Duration] = []
    private let gated: Bool
    private var pending: [UUID: CheckedContinuation<Void, any Error>] = [:]

    init(gated: Bool = false) { self.gated = gated }

    var pendingCount: Int { pending.count }

    func sleep(_ duration: Duration) async throws {
        recorded.append(duration)
        guard gated else {
            await Task.yield()
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func release() {
        let waiting = pending.values
        pending = [:]
        for continuation in waiting { continuation.resume() }
    }

    private func cancel(_ id: UUID) {
        pending.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}

private func summary(_ id: String, _ status: ExportRunStatus, nextPollMs: Int?) -> ExportRunSummary {
    ExportRunSummary(
        id: id, kind: .bulk, mode: .mirror, status: status,
        createdAt: Date(timeIntervalSince1970: 0), finishedAt: nil, destination: nil,
        counts: .init(total: 3, pending: 1, running: 1, done: 1, unchanged: 0, skipped: 0, failed: 0),
        error: nil, nextPollMs: nextPollMs
    )
}

private func running(_ id: String = "A") -> Result<ExportRunSummary, any Error> {
    .success(summary(id, .running, nextPollMs: 2_000))
}

private func finished(_ id: String = "A") -> Result<ExportRunSummary, any Error> {
    .success(summary(id, .finished, nextPollMs: nil))
}

private func report(steps: Int, active: Int, runs: [ExportRunSummary] = []) -> Result<ExportDrainReport, any Error> {
    .success(ExportDrainReport(steps: steps, active: active, runs: runs))
}

/// No jitter, so the waits are exact.
private let testBackoff = BackoffPolicy(base: 2, multiplier: 2, maximum: 60, maximumAttempts: 4, jitter: 0)

// MARK: - Tests

/// Spec test 33: the driver stops at `nextPollMs == null`, backs off on transport errors, resumes
/// an active run found at launch, and never runs two loops for one run.
final class ExportProgressDriverTests: XCTestCase {

    private func makeDriver(_ api: FakeExporter, _ sleeper: Sleeper) -> ExportProgressDriver {
        ExportProgressDriver(api: api, sleep: { try await sleeper.sleep($0) }, backoff: testBackoff)
    }

    /// Everything the stream yields until it finishes, or nil if it did not finish in time.
    private static func collect(
        _ stream: AsyncStream<ExportRunSummary>, timeout: Duration = .seconds(5)
    ) async -> [ExportRunSummary]? {
        await withTaskGroup(of: [ExportRunSummary]?.self) { group in
            group.addTask {
                var values: [ExportRunSummary] = []
                for await value in stream { values.append(value) }
                return values
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func finishValues(
        _ stream: AsyncStream<ExportRunSummary>, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> [ExportRunSummary] {
        let values = await Self.collect(stream)
        return try XCTUnwrap(values, "the stream never finished", file: file, line: line)
    }

    private func followToEnd(
        _ driver: ExportProgressDriver, _ runId: String, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> [ExportRunSummary] {
        let stream = await driver.follow(runId: runId)
        return try await finishValues(stream, file: file, line: line)
    }

    private func eventually(
        _ what: String, file: StaticString = #filePath, line: UInt = #line,
        _ condition: () async -> Bool
    ) async {
        for _ in 0..<20_000 {
            if await condition() { return }
            await Task.yield()
        }
        XCTFail("timed out waiting for: \(what)", file: file, line: line)
    }

    // MARK: Stopping

    func testFollowStopsWhenNextPollMsIsNull() async throws {
        let api = FakeExporter()
        await api.script("A", [running(), running(), finished()])
        let sleeper = Sleeper()
        let driver = makeDriver(api, sleeper)

        let values = try await followToEnd(driver, "A")

        XCTAssertEqual(values.last?.status, .finished)
        XCTAssertEqual(values.filter { $0.status == .running }.count, 2)
        let calls = await api.exportCalls["A"]
        XCTAssertEqual(calls, 3)
        // Polled at the server's `nextPollMs`, and no more waiting once it said null.
        let waits = await sleeper.recorded
        XCTAssertEqual(waits, [.milliseconds(2_000), .milliseconds(2_000)])
        let followed = await driver.followedRunIds
        XCTAssertEqual(followed, [])
    }

    func testANonRetryableErrorEndsTheStream() async throws {
        let api = FakeExporter()
        await api.script("A", [.failure(APIError.rejected("not_found"))])
        let driver = makeDriver(api, Sleeper())

        let values = try await followToEnd(driver, "A")
        XCTAssertEqual(values, [])
        let calls = await api.exportCalls["A"]
        XCTAssertEqual(calls, 1)
    }

    func testStopEndsTheStreamAndTheLoop() async throws {
        let api = FakeExporter()
        await api.script("A", [running()])
        let sleeper = Sleeper(gated: true)
        let driver = makeDriver(api, sleeper)

        let stream = await driver.follow(runId: "A")
        await eventually("the poll loop waits") { await sleeper.pendingCount == 1 }
        await driver.stop(runId: "A")

        _ = try await finishValues(stream)
        let followed = await driver.followedRunIds
        XCTAssertEqual(followed, [])
        await eventually("draining stops with the last loop") { await !driver.isDraining }
    }

    // MARK: Backing off

    func testBacksOffOnTransportErrorsThenCarriesOn() async throws {
        let api = FakeExporter()
        await api.script("A", [
            .failure(APIError.transport("offline")), .failure(APIError.server(502)), finished(),
        ])
        let sleeper = Sleeper()
        let driver = makeDriver(api, sleeper)

        let values = try await followToEnd(driver, "A")

        XCTAssertEqual(values.last?.status, .finished)
        let waits = await sleeper.recorded
        XCTAssertEqual(waits, [.seconds(2), .seconds(4)])
    }

    func testGivesUpAfterTheBackoffPolicysAttempts() async throws {
        let api = FakeExporter()
        await api.script("A", [.failure(APIError.transport("offline"))])
        let driver = makeDriver(api, Sleeper())

        let values = try await followToEnd(driver, "A")
        XCTAssertEqual(values, [])
        let calls = await api.exportCalls["A"]
        XCTAssertEqual(calls, testBackoff.maximumAttempts)
    }

    // MARK: Draining

    func testDrainsUntilTheServerSaysNothingIsActive() async throws {
        let api = FakeExporter()
        await api.script("A", [running(), finished()])
        await api.scriptRuns([report(steps: 2, active: 1), report(steps: 1, active: 1), report(steps: 1, active: 0)])
        let sleeper = Sleeper(gated: true)
        let driver = makeDriver(api, sleeper)

        let stream = await driver.follow(runId: "A")
        await eventually("three drains") { await api.runCalls == 3 }
        await eventually("draining stops at active 0") { await !driver.isDraining }
        await eventually("the poll loop waits") { await sleeper.pendingCount == 1 }
        await sleeper.release()

        let values = try await finishValues(stream)
        XCTAssertEqual(values.last?.status, .finished)
        let runs = await api.runCalls
        XCTAssertEqual(runs, 3, "drained again after the server said nothing was active")
    }

    func testAnIdleDrainWaitsInsteadOfSpinning() async throws {
        let api = FakeExporter()
        await api.script("A", [running()])
        // Work is active but none of it is due yet (an item in Drive backoff, say).
        await api.scriptRuns([report(steps: 0, active: 1, runs: [summary("A", .running, nextPollMs: 2_000)])])
        let sleeper = Sleeper(gated: true)
        let driver = makeDriver(api, sleeper)

        _ = await driver.follow(runId: "A")
        await eventually("the poll and the drain both wait") { await sleeper.pendingCount == 2 }
        let runs = await api.runCalls
        XCTAssertEqual(runs, 1)
        await driver.stop(runId: "A")
    }

    func testDrainingStopsWhenTheOnlyActiveRunIsPaused() async throws {
        let api = FakeExporter()
        await api.script("A", [.success(summary("A", .pausedReconnect, nextPollMs: 2_000))])
        // A paused run still holds the bulk slot, so the server may count it as active.
        await api.scriptRuns([report(steps: 0, active: 1, runs: [summary("A", .pausedReconnect, nextPollMs: 2_000)])])
        let sleeper = Sleeper(gated: true)
        let driver = makeDriver(api, sleeper)

        _ = await driver.follow(runId: "A")
        await eventually("draining stops") { await !driver.isDraining }
        await eventually("the poll loop waits") { await sleeper.pendingCount == 1 }
        let runs = await api.runCalls
        XCTAssertEqual(runs, 1)
        // The paused run is still followed, so "Connect again" can show and the run picks up.
        let followed = await driver.followedRunIds
        XCTAssertEqual(followed, ["A"])
        await driver.stop(runId: "A")
    }

    func testDrainingRestartsByItselfWhenAPausedRunResumes() async throws {
        let api = FakeExporter()
        // Paused, then (after the person reconnects elsewhere in the app) running again.
        await api.script("A", [
            .success(summary("A", .pausedReconnect, nextPollMs: 2_000)),
            running(), running(), finished(),
        ])
        await api.scriptRuns([
            // What the server answers: a paused run is listed but not counted as drainable.
            report(steps: 0, active: 0, runs: [summary("A", .pausedReconnect, nextPollMs: 2_000)]),
            report(steps: 3, active: 0, runs: [summary("A", .running, nextPollMs: 2_000)]),
        ])
        let sleeper = Sleeper(gated: true)
        let driver = makeDriver(api, sleeper)

        let stream = await driver.follow(runId: "A")
        await eventually("draining stops while paused") {
            let draining = await driver.isDraining
            let calls = await api.runCalls
            return !draining && calls == 1
        }
        await eventually("the poll loop waits") { await sleeper.pendingCount == 1 }

        // The next poll sees the run moving again. Nobody calls `follow` a second time.
        await sleeper.release()
        await eventually("draining restarts on its own") { await api.runCalls == 2 }

        let releaser = Task {
            while !Task.isCancelled {
                await sleeper.release()
                await Task.yield()
            }
        }
        defer { releaser.cancel() }
        let values = try await finishValues(stream)
        XCTAssertEqual(values.last?.status, .finished)
    }

    func testDrainBacksOffOnTransportErrors() async throws {
        let api = FakeExporter()
        await api.script("A", [running()])
        await api.scriptRuns([.failure(APIError.transport("offline")), report(steps: 1, active: 0)])
        let sleeper = Sleeper()
        let driver = makeDriver(api, sleeper)

        _ = await driver.follow(runId: "A")
        await eventually("two drains") { await api.runCalls == 2 }
        await eventually("draining stops") { await !driver.isDraining }
        let waits = await sleeper.recorded
        XCTAssertTrue(waits.contains(.seconds(2)), "no backoff in \(waits)")
        await driver.stop(runId: "A")
    }

    // MARK: One loop per run

    func testNeverRunsTwoLoopsForOneRun() async throws {
        let api = FakeExporter()
        await api.script("A", [running(), finished()])
        let driver = makeDriver(api, Sleeper())

        let first = await driver.follow(runId: "A")
        let second = await driver.follow(runId: "A")
        async let a = Self.collect(first)
        async let b = Self.collect(second)
        let (valuesA, valuesB) = await (a, b)

        XCTAssertEqual(try XCTUnwrap(valuesA).last?.status, .finished)
        XCTAssertEqual(try XCTUnwrap(valuesB).last?.status, .finished)
        let calls = await api.exportCalls["A"]
        XCTAssertEqual(calls, 2, "two followers made two loops")
    }

    func testResumeActiveFollowsOnlyActiveRunsAndALaterFollowJoinsIt() async throws {
        let api = FakeExporter()
        await api.setActive([summary("A", .running, nextPollMs: 2_000), summary("B", .finished, nextPollMs: nil)])
        await api.script("A", [running(), finished()])
        await api.script("B", [finished("B")])
        let sleeper = Sleeper(gated: true)
        let driver = makeDriver(api, sleeper)

        await driver.resumeActive()
        await eventually("A's loop waits") { await sleeper.pendingCount == 1 }
        let followed = await driver.followedRunIds
        XCTAssertEqual(followed, ["A"])

        // The progress sheet opening now joins the loop resumeActive started.
        let stream = await driver.follow(runId: "A")
        await driver.resumeActive()
        await sleeper.release()

        let values = try await finishValues(stream)
        // Joined late, it is handed the latest summary straight away, then the rest.
        XCTAssertEqual(values.first?.status, .running)
        XCTAssertEqual(values.last?.status, .finished)
        let callsA = await api.exportCalls["A"]
        let callsB = await api.exportCalls["B"]
        XCTAssertEqual(callsA, 2)
        XCTAssertNil(callsB)
    }

    func testResumeActiveWithNothingActiveDoesNothing() async {
        let api = FakeExporter()
        let driver = makeDriver(api, Sleeper())
        await driver.resumeActive()
        let followed = await driver.followedRunIds
        XCTAssertEqual(followed, [])
        let runs = await api.runCalls
        XCTAssertEqual(runs, 0)
        let active = await api.activeCalls
        XCTAssertEqual(active, 1)
    }

    // MARK: - The account going away

    /// `invalidate()` is how the driver's owner says the client's account has gone. Nothing is
    /// asked after it returns: not by a loop that was waiting, not by a later `follow`, not by
    /// `resumeActive`. Streams end, so their followers do.
    func testAnInvalidatedDriverAsksNothingMore() async throws {
        let api = FakeExporter()
        await api.script("A", [running()])
        await api.scriptRuns(Array(repeating: report(steps: 0, active: 1, runs: [summary("A", .running, nextPollMs: 2_000)]), count: 50))
        await api.setActive([summary("B", .running, nextPollMs: 2_000)])
        let sleeper = Sleeper(gated: true)
        let driver = makeDriver(api, sleeper)

        let stream = await driver.follow(runId: "A")
        // Both loops have asked once and are waiting.
        await eventually("both loops to wait") { await sleeper.pendingCount == 2 }
        let exportsBefore = await api.exportCalls
        let runsBefore = await api.runCalls

        driver.invalidate()
        // Wake the loops straight away: whichever gets there first, the check or the teardown,
        // no request follows.
        await sleeper.release()
        _ = try await finishValues(stream)

        let late = await driver.follow(runId: "A")
        let lateValues = try await finishValues(late)
        XCTAssertEqual(lateValues, [])
        await driver.resumeActive()
        for _ in 0..<200 { await Task.yield() }

        let exportsAfter = await api.exportCalls
        let runsAfter = await api.runCalls
        let activeCalls = await api.activeCalls
        XCTAssertEqual(exportsAfter, exportsBefore)
        XCTAssertEqual(runsAfter, runsBefore)
        XCTAssertEqual(activeCalls, 0)
        let followed = await driver.followedRunIds
        let draining = await driver.isDraining
        XCTAssertTrue(followed.isEmpty)
        XCTAssertFalse(draining)
    }

    /// What `invalidate()` promises when it returns, pinned at the point a request has been
    /// started but not yet handed to the network: the drain's `POST /api/exports/run` (which
    /// changes things on the server) and the poll are both parked there. Each has been cancelled
    /// by the time `invalidate()` returns, with no await in between, so neither is sent.
    func testInvalidateCancelsRequestsNotYetDispatchedBeforeItReturns() async throws {
        let api = FakeExporter()
        await api.script("A", [running()])
        await api.scriptRuns([report(steps: 1, active: 1, runs: [summary("A", .running, nextPollMs: 2_000)])])
        await api.holdBeforeDispatch()
        let driver = makeDriver(api, Sleeper())

        let stream = await driver.follow(runId: "A")
        await eventually("the poll and the drain to be parked before dispatch") { await api.parkedCount == 2 }
        XCTAssertEqual(api.cancelledWhileParked.withLock { $0 }, 0)

        driver.invalidate()
        // No suspension since `invalidate()` returned: this is its own doing, not `stopAll()`'s.
        XCTAssertEqual(api.cancelledWhileParked.withLock { $0 }, 2)

        await api.releaseParked()
        let values = try await finishValues(stream)
        XCTAssertEqual(values, [])
        for _ in 0..<200 { await Task.yield() }
        let dispatched = await api.dispatched
        let runCalls = await api.runCalls
        let exportCalls = await api.exportCalls
        XCTAssertEqual(dispatched, 0, "a request with the old key reached the network after invalidate()")
        XCTAssertEqual(runCalls, 1)
        XCTAssertEqual(exportCalls, ["A": 1])
    }

    /// The same for the third place the driver asks: `resumeActive()`.
    func testInvalidateCancelsAResumeNotYetDispatched() async throws {
        let api = FakeExporter()
        await api.setActive([summary("B", .running, nextPollMs: 2_000)])
        await api.holdBeforeDispatch()
        let driver = makeDriver(api, Sleeper())

        let resume = Task { await driver.resumeActive() }
        await eventually("the read to be parked before dispatch") { await api.parkedCount == 1 }
        driver.invalidate()
        XCTAssertEqual(api.cancelledWhileParked.withLock { $0 }, 1)

        await api.releaseParked()
        await resume.value
        let dispatched = await api.dispatched
        let followed = await driver.followedRunIds
        XCTAssertEqual(dispatched, 0)
        XCTAssertTrue(followed.isEmpty)
    }

    /// The gate itself. Closing and starting share one lock, so there are only two orders, and
    /// both are pinned: started first, the request is cancelled before `close()` returns; closed
    /// first, the request is never called at all, however long ago its caller decided to send it.
    func testTheGateRefusesAfterCloseAndCancelsWhatItAdmitted() async throws {
        let gate = ExportRequestGate()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let entered = OSAllocatedUnfairLock(initialState: false)
        let admitted = Task {
            try await gate.send {
                entered.withLock { $0 = true }
                try await withTaskCancellationHandler {
                    try await Task.sleep(for: .seconds(60))
                } onCancel: {
                    cancelled.withLock { $0 = true }
                }
                return 1
            }
        }
        await eventually("the admitted request to start") { entered.withLock { $0 } }
        XCTAssertEqual(gate.inFlightCount, 1)

        gate.close()
        XCTAssertTrue(cancelled.withLock { $0 }, "close() returned with an admitted request not cancelled")
        XCTAssertFalse(gate.isOpen)
        do {
            _ = try await admitted.value
            XCTFail("the cancelled request answered")
        } catch {}
        XCTAssertEqual(gate.inFlightCount, 0)

        let called = OSAllocatedUnfairLock(initialState: false)
        do {
            _ = try await gate.send { called.withLock { $0 = true }; return 1 }
            XCTFail("a closed gate started a request")
        } catch is CancellationError {
        } catch {
            XCTFail("\(error)")
        }
        XCTAssertFalse(called.withLock { $0 })
    }
}
