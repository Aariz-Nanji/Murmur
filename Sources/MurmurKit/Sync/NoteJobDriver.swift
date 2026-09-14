import Foundation

/// How far one nudge is allowed to push the server's note queue.
///
/// Both bounds exist because neither one bounds the other. Iterations bound *money* — every
/// iteration can cost one model call — while wall clock bounds *battery*, because a single
/// invocation can legitimately sit on the radio for most of a minute waiting for the server's
/// function ceiling.
public struct NoteQueueBounds: Equatable, Sendable {

    /// Hard ceiling on invocations of `POST /api/jobs/run`.
    ///
    /// A 90-minute lecture chunks into roughly six or seven pieces, so its job needs about eight
    /// steps, and in the worst case the server fits exactly one step into each invocation. Twelve
    /// covers that with room for a retry or two and still puts a knowable ceiling on what one
    /// nudge can spend. Stopping short is safe: the job is durable server-side, and the next
    /// refresh resumes it exactly where this left off.
    public var maxIterations: Int

    /// Hard ceiling on how long the whole loop may run.
    ///
    /// Iterations alone do not bound this. Each invocation can take most of the server's sixty
    /// second ceiling, so twelve of them is potentially ten minutes of radio-on time for a phone
    /// that may well be in someone's pocket. Four minutes is about thirty seconds of typical
    /// round trips per step for the eight steps a long lecture needs, and is short enough that an
    /// unattended app is not quietly draining the battery.
    public var maxDuration: TimeInterval

    /// How long to wait before the one confirming probe that resolves an idle report.
    ///
    /// Long enough for whichever worker won the claim race to finish its step and release the
    /// job, short enough that the common case — the queue really is empty — costs almost nothing.
    public var idleConfirmDelay: TimeInterval

    public init(maxIterations: Int = 12, maxDuration: TimeInterval = 240, idleConfirmDelay: TimeInterval = 2) {
        self.maxIterations = maxIterations
        self.maxDuration = maxDuration
        self.idleConfirmDelay = idleConfirmDelay
    }

    public static let `default` = NoteQueueBounds()
}

/// What one nudge accomplished, and why it stopped.
public struct NoteQueueNudge: Equatable, Sendable {
    public let iterations: Int
    public let steps: Int
    public let done: Int
    public let failed: Int
    public let stoppedBecause: StopReason

    public enum StopReason: String, Equatable, Sendable {
        /// Two idle reports in a row: the queue really is empty.
        case queueEmpty
        case iterationLimit
        case timeLimit
        /// The app was backgrounded or the caller cancelled. Whatever is left is still queued.
        case cancelled
        /// The server could not be reached, or refused. Deliberately not surfaced to the user.
        case unreachable
        /// Another nudge was already driving the queue; this one folded into it.
        case alreadyRunning
    }
}

/// Drives the server's note queue from the phone.
///
/// The phone is the *primary* driver here, not a backstop, and that is forced by the deployment
/// rather than chosen: `POST /api/jobs/run` runs inside a Vercel Hobby function with a sixty
/// second ceiling, so in the worst case one invocation buys one model call. The server's own
/// eager drain after a sync legitimately does nothing when the sync itself ate the budget, and
/// Hobby caps cron at once per day. If the phone only ever called once, a long lecture would sit
/// part-generated until the user happened to refresh eight separate times.
///
/// So this loops. Three things make that safe to do on a phone:
///
///  * **It stops on a confirmed empty queue, not an apparent one.** `{steps:0,done:0,failed:0}`
///    means either "nothing left" or "lost three claim races and gave up", so one idle report is
///    not evidence of an empty queue. A second idle report after a pause is.
///  * **It is bounded twice over** — see `NoteQueueBounds`. Overrunning a bound is not a failure:
///    the job is durable server-side, so stopping early defers work rather than losing it.
///  * **It never touches the UI and never blocks it.** An actor, awaited off the main actor, with
///    a result the caller is free to ignore — which every caller does.
///
/// An actor rather than a free function because the interesting state is "is a loop already
/// running". Two loops against one queue would race for claims, double the spend, and make each
/// other's idle reports meaningless; a second nudge therefore folds into the first. That is
/// correct rather than merely convenient, since the running loop only stops on an *empty* queue
/// and so will pick up whatever the second caller was nudging about.
public actor NoteJobDriver {

    public static let shared = NoteJobDriver()

    private var isRunning = false

    public init() {}

    /// Push the queue until it is empty, a bound trips, or something goes wrong.
    ///
    /// Never throws. A nudge that cannot reach the server has cost nothing and lost nothing — the
    /// work is durably queued and the next refresh picks it up — so there is no error here worth
    /// interrupting the user for. Callers that want to know can read the returned `stoppedBecause`.
    @discardableResult
    public func nudge(
        using client: MurmurAPIClient,
        bounds: NoteQueueBounds = .default
    ) async -> NoteQueueNudge {
        guard !isRunning else {
            return NoteQueueNudge(iterations: 0, steps: 0, done: 0, failed: 0, stoppedBecause: .alreadyRunning)
        }
        isRunning = true
        defer { isRunning = false }

        let deadline = Date().addingTimeInterval(bounds.maxDuration)
        var iterations = 0
        var steps = 0
        var done = 0
        var failed = 0
        var idleReports = 0

        func result(_ reason: NoteQueueNudge.StopReason) -> NoteQueueNudge {
            NoteQueueNudge(
                iterations: iterations, steps: steps, done: done, failed: failed,
                stoppedBecause: reason
            )
        }

        while true {
            // Checked before the request rather than after, so a cancelled loop makes no call it
            // is about to throw away. The phone being backgrounded mid-loop lands here.
            if Task.isCancelled { return result(.cancelled) }
            if iterations >= bounds.maxIterations { return result(.iterationLimit) }
            if Date() >= deadline { return result(.timeLimit) }

            let report: JobRunReport
            do {
                report = try await client.runNoteJobs()
            } catch {
                // Quiet on purpose. `APIError` never carries credential material, so this is safe
                // to log, and a debug line is the only trace a failed nudge should leave.
                Log.app.debug("note queue nudge stopped: \(error.localizedDescription, privacy: .public)")
                return result(Task.isCancelled ? .cancelled : .unreachable)
            }

            iterations += 1
            steps += report.steps
            done += report.done
            failed += report.failed

            guard report.isIdle else {
                idleReports = 0
                continue
            }

            // One idle report is not proof of an empty queue — the server returns the same thing
            // when it lost three claim races to another worker, which a concurrent sync's eager
            // drain makes perfectly ordinary. Confirm with a second probe before believing it.
            idleReports += 1
            if idleReports >= 2 { return result(.queueEmpty) }

            do {
                try await Task.sleep(for: .seconds(bounds.idleConfirmDelay))
            } catch {
                return result(.cancelled)
            }
        }
    }
}
