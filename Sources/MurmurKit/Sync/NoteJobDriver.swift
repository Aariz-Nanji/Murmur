import Foundation

/// How far one nudge is allowed to push the server's note queue.
///
/// Both bounds exist because neither one bounds the other, and they cross over at
/// `maxDuration / maxIterations` — 25 seconds per invocation on the defaults. Faster than that
/// and the iteration count binds first; slower and the wall clock does. Which one trips is not
/// something to tune for: neither bound is a promise that the job will finish. The job is durable
/// and resumable server-side, so a bound that trips defers work to the next refresh rather than
/// losing any of it. They are there to cap what one nudge can spend and how long it can hold the
/// radio, not to guarantee completion.
public struct NoteQueueBounds: Equatable, Sendable {

    /// Hard ceiling on invocations of `POST /api/jobs/run` — the money bound, since each
    /// invocation can cost one model call.
    ///
    /// A 90-minute lecture chunks into roughly six or seven pieces, so its job needs about eight
    /// steps, and in the worst case the server fits exactly one step into each invocation. Twelve
    /// covers that with room for a retry or two.
    public var maxIterations: Int

    /// Hard ceiling on how long the whole loop may run — the battery bound.
    ///
    /// Iterations do not bound this, because each invocation can occupy most of the server's
    /// sixty-second ceiling and the loop may additionally be told to wait out a backoff. Five
    /// minutes is enough for the eight steps a long lecture needs at a typical ten to twenty
    /// seconds per invocation; at the thirty-five-second worst case it trips around the seventh
    /// and the rest waits for the next refresh, which is the correct outcome rather than a failure.
    public var maxDuration: TimeInterval

    /// Only used against a server too old to report `outstanding`. See `NoteJobDriver`.
    ///
    /// Calibrated to the server's own numbers rather than picked: a worker holds a claimed row
    /// for up to `MAX_STEP_MS` (40 s), during which every other caller is told `{0,0,0}` within
    /// milliseconds. A confirmation delay shorter than that does not confirm anything — it just
    /// asks the same contended question twice in quick succession and believes the second answer.
    /// Forty-five seconds outlasts a full-length step.
    public var legacyConfirmDelay: TimeInterval

    public init(
        maxIterations: Int = 12,
        maxDuration: TimeInterval = 300,
        legacyConfirmDelay: TimeInterval = 45
    ) {
        self.maxIterations = maxIterations
        self.maxDuration = maxDuration
        self.legacyConfirmDelay = legacyConfirmDelay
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
        /// The server said nothing is outstanding — or, against an old server, said so twice.
        case queueEmpty
        case iterationLimit
        case timeLimit
        /// The app was backgrounded or the caller cancelled. Whatever is left is still queued.
        case cancelled
        /// The server could not be reached, or refused. Deliberately not surfaced to the user.
        case unreachable
        /// Another nudge was already driving the queue; this one was folded into it as a rerun.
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
/// **The stopping condition comes from the server, not from a timer.** Each response carries
/// `outstanding`: how many jobs the queue still owes, counting the ones another worker is holding.
/// Zero means stop; anything else means go again after `retryInMs`. Nothing is inferred from the
/// step counts, which cannot distinguish "nothing to do" from "someone else is mid-step" — and on
/// this deployment they routinely mean the second, because `/api/captures` fires an eager drain
/// at the same moment the phone nudges. That case *is* the primary flow: stop a lecture, and the
/// sync's own drain and this loop race for the first claim. Timing around it means guessing how
/// long a model call takes; asking the server means not guessing.
///
/// A server predating `outstanding` falls back to the old two-idle rule, with a confirmation
/// delay calibrated to outlast a full-length step. It is correct but slow, and exists only so an
/// app that ships ahead of its backend degrades rather than breaks.
///
/// The rest of what keeps this safe on a phone:
///
///  * **It is bounded twice over** — see `NoteQueueBounds`. Overrunning a bound is not a failure:
///    the job is durable server-side, so stopping early defers work rather than losing it.
///  * **It never touches the UI and never blocks it.** An actor, awaited off the main actor, with
///    a result the caller is free to ignore — which every caller does.
///  * **A nudge that arrives mid-loop is deferred, not dropped.** See `requestRerun`.
public actor NoteJobDriver {

    public static let shared = NoteJobDriver()

    private var isRunning = false
    private var rerunRequested = false

    public init() {}

    /// Ask the loop already in flight to take one more look before it finishes.
    ///
    /// Needed because a running loop has already decided what the queue contained, and a caller
    /// arriving after that decision has news it does not have: `regenerate()` has just queued a
    /// premium job, or a recording has just synced. Dropping that request means the new job gets
    /// no push at all and waits for a manual refresh — which is the thing this whole file exists
    /// to stop happening.
    ///
    /// One-shot, and it only defers the *stopping* decision. The bounds still end the loop.
    public func requestRerun() {
        guard isRunning else { return }
        rerunRequested = true
    }

    /// Push the queue until the server says it is empty, a bound trips, or something goes wrong.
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
            requestRerun()
            return NoteQueueNudge(iterations: 0, steps: 0, done: 0, failed: 0, stoppedBecause: .alreadyRunning)
        }
        isRunning = true
        // A request made before this loop existed is already satisfied by the pass about to run.
        rerunRequested = false
        defer {
            isRunning = false
            rerunRequested = false
        }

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

        /// Consume a deferred nudge, if one arrived while this loop was working.
        func shouldRerun() -> Bool {
            guard rerunRequested else { return false }
            rerunRequested = false
            return true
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

            let wait: TimeInterval
            if let outstanding = report.outstanding {
                idleReports = 0
                if outstanding == 0 {
                    if !shouldRerun() { return result(.queueEmpty) }
                    // Something was queued while this pass ran; look once more before believing it.
                    continue
                }
                // Milliseconds from a server that knows what it is waiting for: zero when a job is
                // claimable right now, a backoff gate when one is waiting out a failure, a short
                // poll when the only work left is in another worker's hands. Clamped to the loop's
                // own bound so a bad number cannot park the phone for longer than it may run.
                wait = min(max(0, TimeInterval(report.retryInMs ?? 0) / 1000), bounds.maxDuration)
            } else if report.isIdle {
                // Legacy path only. Two idles separated by longer than a whole server-side step.
                idleReports += 1
                if idleReports >= 2 {
                    if !shouldRerun() { return result(.queueEmpty) }
                    idleReports = 0
                    continue
                }
                wait = bounds.legacyConfirmDelay
            } else {
                idleReports = 0
                wait = 0
            }

            guard wait > 0 else { continue }
            // Sleeping past the deadline and then checking it wastes the wait; stop now instead.
            if Date().addingTimeInterval(wait) >= deadline { return result(.timeLimit) }
            do {
                try await Task.sleep(for: .seconds(wait))
            } catch {
                return result(.cancelled)
            }
        }
    }
}
