import Foundation

/// How far one nudge is allowed to push the server's note queue.
///
/// Both bounds exist because neither one bounds the other, and they cross over at
/// `maxDuration / maxIterations` — 17.5 seconds per invocation on the defaults. Faster than that
/// and the iteration count binds first; slower and the wall clock does. Which one trips is not
/// something to tune for: neither bound is a promise that the job will finish. The job is durable
/// and resumable server-side, so a bound that trips defers work to the next refresh rather than
/// losing any of it. They are there to cap what one nudge can spend and how long it can hold the
/// radio, not to guarantee completion.
///
/// **Every number here is derived from a server constant or a measurement, and both moved on
/// 2026-09-16** when the deployment went from Vercel Hobby (60 s functions) to Pro (300 s). The
/// server-side chain is written out on `REQUEST_TIMEOUT_MS` in `backend/src/notes/anthropic.ts`;
/// the measurements are in `.superpowers/sdd/2026-09-12-notes-pipeline/pro-retune-report.md`.
/// The three that matter below:
///
///   * `DRAIN_BUDGET_MS` = 290 s — the longest one `/api/jobs/run` call can take.
///   * `MAX_STEP_MS` — the longest one job step can take, and what a drain reserves before
///     claiming one. **One number per path since 2026-09-17:** 95 s for the automatic pass every
///     recording gets, 205 s for a user-requested regeneration, which is allowed to be slow
///     because it happens once per tap. So one invocation fits at least `⌊290 / 95⌋` = 3 whole
///     automatic steps (six to eight at measured cost) or one premium step. Under Hobby it fitted
///     exactly one of anything, which is what made the old numbers here what they were.
///   * `HELD_JOB_POLL_MS` = 12 s — what the server tells a caller to wait when another worker is
///     holding the only remaining row. Keyed server-side to the *automatic* step, so waiting out
///     a held premium step costs ⌈205 / 12⌉ = 18 of `maxIterations` rather than 8. That is the
///     only place the two-budget split reaches this file, and `NotesAPITests` asserts it fits.
public struct NoteQueueBounds: Equatable, Sendable {

    /// Hard ceiling on invocations of `POST /api/jobs/run` — the money bound, since each
    /// invocation can cost one or more model calls.
    ///
    /// **A 90-minute lecture finishes in one nudge. The arithmetic:**
    ///
    ///     ~17,000 tokens of transcript / (CHUNK_MAX_CHARS 15,000 / 4 chars per token)
    ///                                              = 5 chunks
    ///     5 × summariseChunk + 1 × synthesise      = 6 model calls
    ///     + the free chunk-count step at the front = 7 job steps
    ///     ⌈7 / 3 steps guaranteed per invocation⌉  = 3 invocations, worst case
    ///
    /// Three, not the fifteen the same lecture needed at the old chunk size and the old ceiling.
    /// Measured, the whole lecture is one invocation: `pnpm smoke:notes` on 2026-09-16 timed
    /// `gpt-5.6-luna` — the model every recording actually runs on — at **4.5 s** per
    /// `summariseChunk` on a full 15,000-character chunk and **17.4 s** for `synthesise` over a
    /// lecture's five summaries, so all seven steps are ~40 s of work inside a 290 s drain.
    ///
    /// The count here is not sized on that three, though, because the expensive shape is the
    /// other one: the post-sync `after()` drain on `/api/captures` usually claims the row first,
    /// and every call the phone makes while it holds one is answered "held, ask again in 12 s"
    /// — no model call, no money, but one iteration each. That is `⌈work / 12 s⌉` iterations,
    /// twelve against the smoke script's deliberately pessimistic 134 s upper bound for a lecture
    /// and four against the 40 s actually measured. Twenty-four leaves room for that, for the
    /// three transient retries below, and for a couple of lost claims.
    ///
    /// **The other shape that spends this, and the reason it did not have to move on 2026-09-17:**
    /// a *premium* job's step reserve is 205 s, so waiting one out at a 12 s poll costs 18 of
    /// these. Twenty-four still covers it, with the three retries. It is the tightest this number
    /// has ever been and it is the one client bound the server's two generation budgets touch, so
    /// `NotesAPITests` asserts it against the server constant rather than leaving it to be
    /// rediscovered — a regeneration abandoned at iteration 24 would look exactly like a server
    /// that had stopped answering.
    ///
    /// It was twelve, against a server that did one step per invocation.
    public var maxIterations: Int

    /// Hard ceiling on how long the whole loop may run — the battery bound.
    ///
    /// Iterations do not bound this, because a single invocation can now occupy a whole
    /// `DRAIN_BUDGET_MS`, and that is what sets the floor: **a bound shorter than 290 s would let
    /// the loop give up while one server call was still working**, which is a new hazard — under
    /// Hobby a whole drain was 50 s against this bound's 300 s and could not come close. Seven
    /// minutes is one full-length invocation plus room for a second call and a poll.
    ///
    /// Against measured latency it is generous on purpose: a 90-minute lecture is ~40 s of model
    /// time (2026-09-16, `gpt-5.6-luna`), and the pessimistic upper bound the smoke script prints
    /// is 134 s. The margin is there because provider latency is not stable — the same fixture,
    /// same model, same day has measured a 1.55× spread, and `claude-opus-5` drifted 28.8 s →
    /// 33.8 s on identical input two days apart. A bound sized to the median would turn that
    /// spread into a deferred lecture.
    ///
    /// It was five minutes, which was one server-side step short of covering a lecture at the old
    /// chunk size and would now be one server call short of covering a slow single invocation.
    public var maxDuration: TimeInterval

    /// Only used against a server too old to report `outstanding`. See `NoteJobDriver`.
    ///
    /// Calibrated to the server's own numbers rather than picked: a worker holds a claimed row
    /// for up to `MAX_STEP_MS` (95 s), during which every other caller is told `{0,0,0}` within
    /// milliseconds. A confirmation delay shorter than that does not confirm anything — it just
    /// asks the same contended question twice in quick succession and believes the second answer.
    /// A hundred and five seconds outlasts a full-length step. It was forty-five, against a
    /// forty-second step.
    ///
    /// Against the *automatic* 95 s step and not the 205 s premium one, which is not an oversight:
    /// this delay is only reachable when the server does not report `outstanding`, and any server
    /// that old predates the two-budget split and runs every job under one 95 s step. Sizing it
    /// for a step such a server cannot take would make every legacy confirmation three and a half
    /// minutes long to guard against nothing.
    public var legacyConfirmDelay: TimeInterval

    /// How many times in a row the loop will ride out a *retryable* failure before giving up.
    ///
    /// `APIError.isRetryable` exists to answer "could trying again work", and `SyncQueue` has
    /// always consulted it; this loop used to treat every error alike and stop permanently. The
    /// errors that answers wrongly are the ordinary ones on this deployment: a cold-start 502
    /// from a function that has not been hit in hours, a 500 or 504 under load, and — the one
    /// that will happen during a 90-minute lecture — a Wi-Fi to cellular handoff, which surfaces
    /// as `.transport` mid-loop. Ending the loop there abandons a job that is fine, mid-flight,
    /// for no reason but a two-second gap.
    ///
    /// Three, and consecutive: a success anywhere resets the count, so a flaky connection that
    /// keeps recovering does not spend down a budget a genuine outage will need. Small on
    /// purpose — the work is durable server-side, so an outage that outlasts three tries is
    /// better left to the next refresh than ground against from a phone.
    public var maxTransientRetries: Int

    /// First backoff after a retryable failure; doubles per consecutive retry.
    ///
    /// Short, because the loop's own `maxDuration` is the real ceiling and a long wait here
    /// simply converts into less work done inside it. Two, four and eight seconds covers a cold
    /// start and a radio handoff, which is what this is for.
    public var retryDelay: TimeInterval

    public init(
        maxIterations: Int = 24,
        maxDuration: TimeInterval = 420,
        legacyConfirmDelay: TimeInterval = 105,
        maxTransientRetries: Int = 3,
        retryDelay: TimeInterval = 2
    ) {
        self.maxIterations = maxIterations
        self.maxDuration = maxDuration
        self.legacyConfirmDelay = legacyConfirmDelay
        self.maxTransientRetries = maxTransientRetries
        self.retryDelay = retryDelay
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

    /// What the server last said it still owed, or nil if it never got to say (no call landed,
    /// or the server predates the field).
    ///
    /// Not a stopping condition — the loop already used it for that — but the honest answer to
    /// "was there work left when this gave up?", which `stoppedBecause` alone cannot give: a
    /// `.timeLimit` with nothing outstanding is a loop that finished and then noticed the clock,
    /// and a `.timeLimit` with three outstanding is a lecture that is still half generated.
    public let outstanding: Int?

    /// True when a nudge arrived while this loop was running and a bound ended the loop before
    /// it could be honoured.
    ///
    /// Deliberately reported rather than acted on. A deferred rerun used to be silently dropped
    /// here, which abandoned known-outstanding work — but the fix is not to re-enter the loop,
    /// because the bounds are the money and battery caps and a loop that renews itself whenever
    /// it still has work to do has no cap at all. The re-entry points are the ones a person
    /// creates: foregrounding the app, loading the library, opening or refreshing a capture.
    /// This field is what lets a caller log or show that the queue was left owing something.
    public let rerunPending: Bool

    /// Set only when the loop stopped on something a person has to fix, and only for the kinds
    /// worth telling them about. Nil for every transient failure, which is most of them.
    ///
    /// This is the field that closes the second half of the gap the `SyncActivity` seam opened.
    /// The loop already knew, from `APIError.isRetryable`, whether an error could heal on its own;
    /// it simply threw that away at the boundary and reported every failure as `.unreachable`.
    /// Callers could not tell a tunnel from a deployment with no API key, so they showed the same
    /// thing for both — nothing.
    ///
    /// See `NoteQueueAlert` for why the server's own wording never travels with it.
    public let alert: NoteQueueAlert?

    public enum StopReason: String, Equatable, Sendable {
        /// The server said nothing is outstanding — or, against an old server, said so twice.
        case queueEmpty
        case iterationLimit
        case timeLimit
        /// The app was backgrounded or the caller cancelled. Whatever is left is still queued.
        case cancelled
        /// The server could not be reached, even after `NoteQueueBounds.maxTransientRetries`
        /// tries. **Transient, and deliberately not surfaced to the user** — the job is durable
        /// and the next refresh retries, so an offline phone has lost nothing worth a sentence.
        case unreachable
        /// The server answered, and refused in a way retrying cannot fix.
        ///
        /// Split out from `.unreachable` because the two need opposite treatment and used to be
        /// the same case: this one means the next refresh will fail identically, so a caller that
        /// stays quiet leaves the user watching "Notes pending" forever. Check `alert` for
        /// whether there is anything worth saying — a refusal can be permanent and still be
        /// nobody's business (see `NoteQueueAlert.init?`).
        case refused
        /// Another nudge was already driving the queue; this one was folded into it as a rerun.
        case alreadyRunning
    }
}

/// Drives the server's note queue from the phone.
///
/// The phone is the *primary* driver here, not a backstop, and that is forced by the deployment
/// rather than chosen. It used to be forced harder: `POST /api/jobs/run` ran inside a Vercel
/// Hobby function with a sixty-second ceiling, so one invocation bought one model call and a
/// 90-minute lecture needed fifteen of them. The project moved to Pro on 2026-09-16 and one
/// invocation now drains for up to 290 seconds and fits at least three whole job steps — enough
/// that a single call usually finishes a lecture outright. The loop stays, because what it is
/// really for has not changed: the server's own eager drain after a sync can legitimately claim
/// nothing, there is no cron doing this work (see `backend/README.md`), and nothing but this
/// loop would notice a job that failed and backed off. If the phone only ever called once, a
/// lecture that lost a race would sit part-generated until the user happened to refresh.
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
///
/// **It does, now, say when something finished.** Not by touching the UI — by publishing
/// `SyncEvent.notesChanged` to a `SyncActivity`, which screens subscribe to. That seam is the
/// answer to the oldest bug in this file's history: the loop would run for minutes, succeed at
/// every step, and leave the row that said "Notes pending" saying "Notes pending", because
/// nothing owned the step between "the work finished" and "the screen shows it". Publishing only
/// on `done`/`failed` — never on an intermediate step, never on a bound exit — is what keeps
/// that signal from turning into a refresh loop that re-nudges itself; see `publishIfLanded`.
public actor NoteJobDriver {

    public static let shared = NoteJobDriver()

    private var isRunning = false
    private var rerunRequested = false
    private let activity: SyncActivity

    public init(activity: SyncActivity = .shared) {
        self.activity = activity
    }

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
    /// Never throws, and that rule has not moved. A nudge that cannot reach the server has cost
    /// nothing and lost nothing — the work is durably queued and the next refresh picks it up —
    /// so there is nothing here worth interrupting the user for, and nothing worth making a
    /// fire-and-forget caller write a `do`/`catch` around.
    ///
    /// What is new is that "nothing worth interrupting them for" is no longer true of *every*
    /// failure. A refusal that will still be a refusal tomorrow leaves `alert` non-nil on the
    /// returned value, for a caller that renders it somewhere quiet. Still returned rather than
    /// thrown: an alert is a state the screens should reflect, not an event that should unwind a
    /// background loop into somebody's `catch` block.
    @discardableResult
    public func nudge(
        using client: MurmurAPIClient,
        bounds: NoteQueueBounds = .default
    ) async -> NoteQueueNudge {
        guard !isRunning else {
            requestRerun()
            return NoteQueueNudge(
                iterations: 0, steps: 0, done: 0, failed: 0, stoppedBecause: .alreadyRunning,
                outstanding: nil, rerunPending: true, alert: nil
            )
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
        var outstanding: Int?
        var consecutiveFailures = 0

        func result(
            _ reason: NoteQueueNudge.StopReason, alert: NoteQueueAlert? = nil
        ) -> NoteQueueNudge {
            NoteQueueNudge(
                iterations: iterations, steps: steps, done: done, failed: failed,
                stoppedBecause: reason, outstanding: outstanding, rerunPending: rerunRequested,
                alert: alert
            )
        }

        /// Consume a deferred nudge, if one arrived while this loop was working.
        func shouldRerun() -> Bool {
            guard rerunRequested else { return false }
            rerunRequested = false
            return true
        }

        /// Tell the screens, but only when something they render actually changed.
        ///
        /// `done` and `failed` are exactly the transitions that move a capture out of
        /// `generating` — to `ready`, or to `transcript_only`/`ready`-with-a-failure. An
        /// intermediate step ("chunk four of seven is summarised") changes nothing on screen, so
        /// publishing it would reload the library seven times to redraw the same rows and fight
        /// whatever the user was doing.
        ///
        /// The exclusion that matters most is the one that is not written here: nothing is
        /// published when the loop *ends*. A bound exit leaves captures still `generating`, and
        /// the library nudges whenever it sees one — so an end-of-loop event would be reload →
        /// nudge → new loop → bound → event → reload, forever, at one model call an iteration.
        /// Publishing only on completion is self-limiting instead: each event requires a job to
        /// have finished, and there are finitely many jobs.
        func publishIfLanded(_ report: JobRunReport) async {
            guard report.done > 0 || report.failed > 0 else { return }
            await activity.publish(.notesChanged)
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
                if Task.isCancelled { return result(.cancelled) }

                // `APIError.isRetryable` is the whole reason that type distinguishes its cases,
                // and it was being ignored here: every error ended the loop permanently. A
                // 401 or a `rejected` should indeed stop — retrying a revoked key just burns
                // battery against a server that will keep saying no — but a cold-start 502, a
                // 500, a 504 or a radio handoff is a gap, not a verdict.
                //
                // The same distinction is now carried *out* of the loop as well as used inside
                // it. Reporting both as `.unreachable` was the second half of the bug: a caller
                // told only "it didn't work" can either stay silent — which left a capture on
                // "Notes pending" forever against a deployment with no API key — or shout on
                // every tunnel. It needs to be able to tell them apart, so it is told.
                if let apiError = error as? APIError, !apiError.isRetryable {
                    // The detail is logged and not shown. `APIError` never carries credential
                    // material — the backend's `not_configured` names the setting and never its
                    // value — and this line is precisely the one that was missing when a
                    // permanently misconfigured deployment took a debugging session to diagnose.
                    // What reaches the screen is a fixed string; see `NoteQueueAlert`.
                    Log.app.debug(
                        "note queue nudge refused: \(apiError.localizedDescription, privacy: .public)"
                    )
                    return result(.refused, alert: NoteQueueAlert(apiError))
                }

                // Anything else is treated as transient, including an error that is not an
                // `APIError` at all: the loop cannot prove such a thing is permanent, and the
                // safe direction to be wrong in is the silent one.
                consecutiveFailures += 1
                guard consecutiveFailures <= bounds.maxTransientRetries else {
                    // Quiet on purpose. A debug line is the only trace a failed nudge should
                    // leave; there is nothing here the user could act on.
                    Log.app.debug(
                        "note queue nudge stopped: \(error.localizedDescription, privacy: .public)"
                    )
                    return result(.unreachable)
                }

                // Doubling, from `retryDelay`. Bounded by the loop's own deadline like every
                // other wait here, so a retry can never push past the battery bound.
                let backoff = bounds.retryDelay * pow(2, Double(consecutiveFailures - 1))
                Log.app.debug(
                    "note queue nudge retrying after \(error.localizedDescription, privacy: .public)"
                )
                if Date().addingTimeInterval(backoff) >= deadline { return result(.timeLimit) }
                do {
                    try await Task.sleep(for: .seconds(backoff))
                } catch {
                    return result(.cancelled)
                }
                continue
            }

            // Consecutive, not cumulative: a connection that keeps recovering must not spend
            // down the budget a genuine outage will need.
            consecutiveFailures = 0

            iterations += 1
            steps += report.steps
            done += report.done
            failed += report.failed
            outstanding = report.outstanding
            await publishIfLanded(report)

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
