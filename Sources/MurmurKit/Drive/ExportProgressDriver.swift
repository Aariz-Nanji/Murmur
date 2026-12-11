import Foundation
import os

/// Keeps Drive exports moving while the app is open, and reports their progress.
///
/// **Why the app drives at all.** On Vercel nothing runs unless a request does, and no cron is
/// added (the user's decision 16), so an export advances only while some app calls
/// `POST /api/exports/run`. That is the same arrangement notes have with `NoteJobDriver`. If the
/// app closes, the run waits on the server; `resumeActive()` at launch and foreground picks it up.
///
/// Two kinds of loop, so progress stays live while a drain is working:
///
/// - **One drain loop for the whole user.** `runExports()` works every one of the user's runs for
///   up to the server's 25-second budget, so a loop per run would only make several requests do
///   one request's work. It repeats until the server answers `active == 0`, waits
///   `idleDrainInterval` between calls that did nothing (an item waiting out a Drive backoff, say)
///   instead of spinning, and stops early when the only active runs are paused for a reconnect,
///   because no drain moves those. The poll loop starts it again by itself when it sees such a
///   run advancing once more, after the person reconnects.
/// - **One poll loop per followed run**, never two: `export(id:)` every `nextPollMs` (2,000 ms
///   while active), yielding each summary to every follower, and stopping when the server answers
///   `nextPollMs == null`. A second `follow` of the same run joins the existing loop.
///
/// Both back off with `BackoffPolicy` on a retryable `APIError` (a transport failure or a 5xx),
/// and stop on anything else: a `404` will still be a `404` next time.
public actor ExportProgressDriver {

    public typealias Sleep = @Sendable (Duration) async throws -> Void

    /// Quicker than `BackoffPolicy.standard`, whose 5 s to 10 min is sized for a sync queue that
    /// runs unattended. Someone is usually watching this screen.
    public static let defaultBackoff = BackoffPolicy(
        base: 2, multiplier: 2, maximum: 60, maximumAttempts: 6, jitter: 0.2
    )

    /// The wait between drains that moved nothing. The spec's poll interval while a run is active.
    public static let idleDrainInterval: Duration = .milliseconds(2_000)

    private let api: any DriveExporting
    private let sleep: Sleep
    private let backoff: BackoffPolicy

    private struct Loop {
        let token: UUID
        let task: Task<Void, Never>
    }

    private var loops: [String: Loop] = [:]
    private var followers: [String: [UUID: AsyncStream<ExportRunSummary>.Continuation]] = [:]
    private var latest: [String: ExportRunSummary] = [:]
    private var drain: Loop?
    /// Set when the drain stopped with work still to do: it ran out of retries, or every active
    /// run was paused for a reconnect. A poll that later sees a run advancing again (the person
    /// reconnected, and the server moved the run back to `running`) starts the drain again, so
    /// no caller has to remember to `follow` a second time.
    private var drainAwaitsResume = false
    /// Every request to `api` starts here, and `invalidate()` closes it. Outside the actor's
    /// isolation so that closing takes effect the moment the owner asks, not when the actor next
    /// gets to it. See `ExportRequestGate`.
    private let gate = ExportRequestGate()

    public init(
        api: any DriveExporting,
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
        backoff: BackoffPolicy = ExportProgressDriver.defaultBackoff
    ) {
        self.api = api
        self.sleep = sleep
        self.backoff = backoff
    }

    /// The runs a poll loop is following right now.
    public var followedRunIds: Set<String> { Set(loops.keys) }

    /// Whether a drain loop is calling `runExports()`.
    public var isDraining: Bool { drain != nil }

    /// Summaries for one run, until the server says it is no longer active, `stop(runId:)` is
    /// called, or a non-retryable error. A follower that joins a loop already going is handed the
    /// latest summary straight away.
    public func follow(runId: String) -> AsyncStream<ExportRunSummary> {
        let (stream, continuation) = AsyncStream<ExportRunSummary>.makeStream(
            bufferingPolicy: .bufferingNewest(16)
        )
        guard isValid else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        followers[runId, default: [:]][id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeFollower(runId: runId, id: id) }
        }
        if loops[runId] != nil, let summary = latest[runId] {
            continuation.yield(summary)
        }
        startLoop(runId: runId)
        // Unconditional: the caller has just started, retried or opened this run, and one drain
        // that answers `active == 0` costs a single cheap request.
        startDraining()
        return stream
    }

    /// At launch and on foreground: follow every run the server still has active.
    public func resumeActive() async {
        guard isValid else { return }
        let runs: [ExportRunSummary]
        do {
            runs = try await gate.send { [api] in try await api.activeExports() }
            guard isValid else { return }
        } catch {
            // Quiet: the next foreground tries again, and a progress screen opened meanwhile
            // calls `follow` itself.
            Log.app.debug("export resume failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        for run in runs where run.isActive && loops[run.id] == nil {
            latest[run.id] = run
            startLoop(runId: run.id)
        }
        if runs.contains(where: { $0.isActive && $0.status.isAdvancing }) {
            startDraining()
        }
    }

    /// The account this driver's client belongs to has gone: never ask anything again.
    ///
    /// `stopAll()` is an actor call, so from the main actor it lands a hop later, and a loop
    /// waking in between would send one more request with the old key. This is synchronous, and
    /// shares one lock with the start of every request (`ExportRequestGate`). When it returns:
    ///
    /// - **No request is started again.** A loop that had decided to ask but had not yet started
    ///   its request is refused at the gate; there is no check-then-send gap to fall into.
    /// - **Every request already started has been cancelled.** One the client had not yet handed
    ///   to the network is not sent, as far as the client honours cancellation (`URLSession`'s
    ///   async calls do). One already on the wire cannot be recalled; its answer is dropped.
    ///
    /// The loops and streams are then torn down as `stopAll()` does. There is no way back; the
    /// owner builds a new driver for the next account.
    public nonisolated func invalidate() {
        gate.close()
        Task { await self.stopAll() }
    }

    private nonisolated var isValid: Bool { gate.isOpen }

    /// Stop following one run and finish its streams. The run itself carries on on the server.
    public func stop(runId: String) {
        guard let loop = loops.removeValue(forKey: runId) else { return }
        loop.task.cancel()
        finish(runId: runId)
        stopDrainingIfUnfollowed()
    }

    /// Stop everything, as when the app goes to the background.
    public func stopAll() {
        for runId in Array(loops.keys) { stop(runId: runId) }
        stopDraining()
    }

    // MARK: - Poll loops

    private func startLoop(runId: String) {
        guard loops[runId] == nil, isValid else { return }
        let token = UUID()
        let task = Task { await self.poll(runId: runId, token: token) }
        loops[runId] = Loop(token: token, task: task)
    }

    private func poll(runId: String, token: UUID) async {
        var failures = 0
        while !Task.isCancelled, isValid {
            let wait: Duration
            do {
                let run = try await gate.send { [api] in try await api.export(id: runId, items: .failed) }.run
                guard loops[runId]?.token == token, isValid else { return }
                failures = 0
                publish(run)
                guard let ms = run.nextPollMs else {
                    end(runId: runId, token: token)
                    return
                }
                if drainAwaitsResume && run.status.isAdvancing { startDraining() }
                // Clamped so a bad number can neither spin the loop nor park it for minutes.
                wait = .milliseconds(min(max(ms, 250), 60_000))
            } catch {
                guard loops[runId]?.token == token, !Task.isCancelled, isValid else { return }
                failures += 1
                guard Self.isRetryable(error), backoff.shouldRetry(after: failures) else {
                    Log.app.debug("export poll stopped: \(error.localizedDescription, privacy: .public)")
                    end(runId: runId, token: token)
                    return
                }
                wait = .seconds(backoff.delay(forAttempt: failures))
            }
            do { try await sleep(wait) } catch { return }
        }
    }

    private func publish(_ run: ExportRunSummary) {
        latest[run.id] = run
        for continuation in (followers[run.id] ?? [:]).values { continuation.yield(run) }
    }

    /// A loop ending on its own: the run finished, or polling it failed for good.
    private func end(runId: String, token: UUID) {
        guard loops[runId]?.token == token else { return }
        loops[runId] = nil
        finish(runId: runId)
        stopDrainingIfUnfollowed()
    }

    private func finish(runId: String) {
        let continuations = followers.removeValue(forKey: runId) ?? [:]
        latest[runId] = nil
        for continuation in continuations.values { continuation.finish() }
    }

    private func removeFollower(runId: String, id: UUID) {
        followers[runId]?[id] = nil
    }

    // MARK: - The drain loop

    private func startDraining() {
        guard drain == nil, isValid else { return }
        drainAwaitsResume = false
        let token = UUID()
        let task = Task { await self.drainLoop(token: token) }
        drain = Loop(token: token, task: task)
    }

    private func stopDraining() {
        drain?.task.cancel()
        drain = nil
    }

    /// Exports advance only while the app shows interest in one; with nothing followed there is
    /// nothing to report progress to, and the server keeps the run for next time.
    private func stopDrainingIfUnfollowed() {
        if loops.isEmpty { stopDraining() }
    }

    private func drainLoop(token: UUID) async {
        var failures = 0
        while !Task.isCancelled, isValid {
            let wait: Duration?
            do {
                let report = try await gate.send { [api] in try await api.runExports() }
                guard drain?.token == token, isValid else { return }
                failures = 0
                for run in report.runs where loops[run.id] != nil { publish(run) }

                let advancing = report.runs.contains { $0.status.isAdvancing }
                // A paused run is not counted in `active` (no drain can move it), but it is in
                // `runs`, and a reconnect will set it going again.
                let paused = report.runs.contains { $0.status == .pausedReconnect }
                if report.active == 0 || (report.steps == 0 && !report.runs.isEmpty && !advancing) {
                    endDrain(token: token, awaitsResume: paused)
                    return
                }
                wait = report.steps == 0 ? Self.idleDrainInterval : nil
            } catch {
                guard drain?.token == token, !Task.isCancelled, isValid else { return }
                guard Self.isRetryable(error) else {
                    Log.app.debug("export drain refused: \(error.localizedDescription, privacy: .public)")
                    endDrain(token: token, awaitsResume: false)
                    return
                }
                failures += 1
                guard backoff.shouldRetry(after: failures) else {
                    endDrain(token: token, awaitsResume: true)
                    return
                }
                wait = .seconds(backoff.delay(forAttempt: failures))
            }
            if let wait {
                do { try await sleep(wait) } catch { return }
            }
        }
    }

    private func endDrain(token: UUID, awaitsResume: Bool) {
        guard drain?.token == token else { return }
        drain = nil
        drainAwaitsResume = awaitsResume
    }

    // MARK: -

    /// Retryable `APIError`s only. A `DriveAPIError.conflict` and any refusal will be the same next
    /// time; an error that is not ours at all is treated as transient, the safe direction to be
    /// wrong in for a loop that is bounded by its policy anyway.
    private static func isRetryable(_ error: any Error) -> Bool {
        if error is CancellationError { return false }
        if let api = error as? APIError { return api.isRetryable }
        if error is DriveAPIError { return false }
        return true
    }
}

/// Where a driver's requests start, and where its owner stops them.
///
/// Checking a flag and then awaiting the client leaves a gap: the check passes, the loop is
/// descheduled, the owner invalidates and returns, and the request goes out afterwards. Here the
/// decision to start a request and the start itself (creating the task that runs it) happen under
/// the same lock `close()` takes, so the two cannot interleave: a request is either started before
/// `close()` (and `close()` cancels it before returning) or refused after.
final class ExportRequestGate: Sendable {

    private struct State {
        var isOpen = true
        /// How to cancel each request started and not yet answered.
        var inFlight: [UUID: @Sendable () -> Void] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isOpen: Bool { state.withLock { $0.isOpen } }

    /// The requests started and not yet answered.
    var inFlightCount: Int { state.withLock { $0.inFlight.count } }

    /// Start `request` and answer what it answers, or throw `CancellationError` without calling
    /// it when the gate is closed. Cancelling the caller cancels the request, as a plain `await`
    /// would.
    func send<T: Sendable>(_ request: @escaping @Sendable () async throws -> T) async throws -> T {
        let id = UUID()
        let started: Task<T, any Error>? = state.withLock { state in
            guard state.isOpen else { return nil }
            let task = Task { try await request() }
            state.inFlight[id] = { task.cancel() }
            return task
        }
        guard let started else { throw CancellationError() }
        defer { state.withLock { $0.inFlight[id] = nil } }
        return try await withTaskCancellationHandler {
            try await started.value
        } onCancel: {
            started.cancel()
        }
    }

    /// Refuse every later request and cancel every one in flight, before returning.
    func close() {
        let cancels = state.withLock { state in
            state.isOpen = false
            defer { state.inFlight = [:] }
            return Array(state.inFlight.values)
        }
        for cancel in cancels { cancel() }
    }
}
