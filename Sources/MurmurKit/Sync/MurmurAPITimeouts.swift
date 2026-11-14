import Foundation

/// How long the phone will wait on each kind of Murmur request before deciding the connection is
/// dead.
///
/// **This type exists because there was no such decision.** `MurmurAPIClient` took
/// `session: URLSession = .shared` and set no timeout on anything, so every request inherited
/// `URLSessionConfiguration.default.timeoutIntervalForRequest` — sixty seconds. Meanwhile
/// `POST /api/jobs/run` is allowed to work for `DRAIN_BUDGET_MS` = 290 seconds without sending a
/// byte. On a real iPhone against the deployed backend that produced "request timed out" on a
/// server that was working normally, every time, and the phone re-nudged a queue it had just
/// abandoned mid-drain.
///
/// **One blanket number would be the same bug again**, so the values below are named for the
/// request they cover and each one says which server constant it is sized against. A bare `120`
/// here tells the next reader nothing about which ceiling has to move with it.
///
/// ## Which URLSession timeout
///
/// `timeoutIntervalForRequest` is a *stall* timer: it fires after that long with **no data
/// arriving**, and every byte received resets it. `timeoutIntervalForResource` bounds the whole
/// transfer end to end, no matter how much progress it is making.
///
/// The three per-request values below are stall bounds, and that is the right kind for this
/// backend. A request to `/api/jobs/run` is silent by construction — the server is inside a model
/// call, there is no progress to report and nothing to stream — so the only question the client
/// can usefully ask is "has the server gone away", and the honest answer is "not until longer than
/// the server is allowed to work". A total-transfer bound sized the same way would additionally
/// punish a large transcript crawling up a bad cellular link, which is a healthy connection.
///
/// `resource` is the one whole-transfer bound, and it is deliberately far larger than any of them:
/// a resource bound below a request bound silently makes the request bound unreachable, which is
/// precisely the class of mismatch this whole type exists to stop.
///
/// ## The server constants these are derived from
///
/// A Swift file cannot import `backend/src/`, so the numbers are mirrored in the tests and the
/// *relationships* are asserted there — raise one of these server constants without raising the
/// matching client timeout and `NotesAPITests` fails. The chain itself is written out on
/// `REQUEST_TIMEOUT_MS` in `backend/src/notes/anthropic.ts`. What matters here:
///
///   * `maxDuration = 300` on `app/api/jobs/run/route.ts` and `app/api/captures/route.ts` — the
///     Vercel Pro ceiling at which the platform kills the function. The true upper bound on how
///     long either request can be outstanding.
///   * `DRAIN_BUDGET_MS` = 290 s — how long one `/api/jobs/run` may spend working the queue.
///   * `DRAIN_BUDGET_MS − MAX_STEP_MS.automatic` = 195 s — the backend's own written budget for
///     how long a `POST /api/captures` sync may take before its eager drain can no longer fit a
///     step.
///
/// **None of these moved when the server gained a second generation budget on 2026-09-17**, and
/// that is worth stating because a client timeout that failed to follow a server constant is
/// precisely the bug this type was created to fix. `MAX_GENERATION_MS` and `MAX_STEP_MS` became
/// one number per path — a user-requested regeneration now gets 200 s of model call and a 205 s
/// step, against the automatic pass's 90 s and 95 s. Every value below is sized against a number
/// that did not change: `queueDrain` against the 300 s function ceiling, which still bounds how
/// long *any* response can take; `capturePayload` against the automatic step's 195 s gap, which
/// is still what bounds a sync. A 205 s step fits inside a 290 s drain, so the longest a request
/// can be outstanding is unchanged. The one client bound the split does touch is
/// `NoteQueueBounds.maxIterations` — see the assertion in `NotesAPITests`.
public struct MurmurAPITimeouts: Equatable, Sendable {

    /// `POST /api/jobs/run` — the long one, and the request the 60-second default broke.
    ///
    /// Sized against the **function ceiling**, not against `DRAIN_BUDGET_MS`. The drain budget
    /// (290 s) is when the server stops *claiming* new work; the platform kill (`maxDuration` =
    /// 300 s) is when a response can last arrive, and between the two the server is still
    /// finishing a step and serialising `{steps, done, failed, outstanding, retryInMs}`. A client
    /// sized to 290 would give up in that window — a narrower version of the original bug rather
    /// than a fix for it.
    ///
    ///     300 s  function ceiling (`export const maxDuration = 300`)
    ///   +  30 s  network margin: DNS, TCP and TLS on a cold cellular link, the edge proxy in
    ///            front of the function, and the response flush back down it
    ///   = 330 s
    ///
    /// The margin is generous because over-waiting is nearly free here and under-waiting is not.
    /// The only cost of a too-long value is noticing a genuinely dead socket late, and
    /// `NoteJobDriver` is already bounded twice over — `NoteQueueBounds.maxDuration` (420 s) ends
    /// the loop regardless. That relationship is asserted: this must stay *below* the loop's own
    /// bound, so one stalled call can never consume more than the whole budget the loop was given.
    public var queueDrain: TimeInterval

    /// `POST /api/captures` and `GET /api/captures/{id}` — the two requests that move a whole
    /// lecture across the network.
    ///
    /// Generous for a different reason, which is why it is a different number. Neither route
    /// blocks on a model call: the eager drain on the sync runs inside `after()`, past the
    /// response. What the phone is waiting on here is **bytes** — a multi-hundred-KB transcript up
    /// a cellular link, or the same transcript coming back down — plus the server-side transaction
    /// that writes it against a pool that may have to cold-connect.
    ///
    ///     195 s  `DRAIN_BUDGET_MS − MAX_STEP_MS`, the backend's own written budget for how long
    ///            a sync may take (see the comment on `DRAIN_BUDGET_MS` in `notes/job.ts`)
    ///   +  45 s  handshake, and one Wi-Fi-to-cellular handoff's worth of radio silence
    ///   = 240 s
    ///
    /// Shorter than `queueDrain` on purpose. Nothing on this path is *deliberately* silent for
    /// minutes, so silence past four of them means the socket is gone, and holding a dead one open
    /// for five and a half minutes costs the radio for nothing. Remember this is a stall bound:
    /// a slow upload that is still delivering bytes never trips it, however long it takes.
    public var capturePayload: TimeInterval

    /// Everything else: `GET /api/captures`, `POST /api/devices`,
    /// `POST /api/captures/{id}/notes`, and — since folders — `PATCH` and `DELETE` on
    /// `/api/captures/{id}`, plus all four of `/api/folders`.
    ///
    /// Sixty seconds — the same as the system default, but *chosen* rather than inherited, which
    /// is the entire difference between this and the bug. None of these routes declares a
    /// `maxDuration`, so each runs under the platform default and does one indexed query or one
    /// insert; the regenerate endpoint answers 202 the moment the row exists and never waits for
    /// a model. A minute is already an order of magnitude more than any of them needs, and
    /// lengthening it would only make a dead connection take longer to notice on the screens where
    /// somebody is watching a spinner.
    ///
    /// The eight editing routes belong here rather than anywhere longer, and the reason is worth
    /// stating because one of them *looks* heavy. Deleting a capture cascades to its transcript,
    /// its bookmarks, its note versions and its job row, and deleting a folder runs the foreign
    /// key's `SET NULL` over every capture filed in it — but all of those are single indexed
    /// statements inside one transaction, and none of them goes near a model. Reaching for
    /// `queueDrain` because a delete "does a lot" would put a five-and-a-half-minute patience
    /// behind a button someone is standing over, which is the blanket-constant mistake this whole
    /// type exists to stop, pointed the other way.
    public var standard: TimeInterval

    /// `timeoutIntervalForResource` — the whole transfer, progress or no progress.
    ///
    /// Fifteen minutes, and the only constraint that really matters is that it is comfortably
    /// above every per-request value above: URLSession applies both, so a resource bound *below* a
    /// request bound would quietly cap the request bound at itself and no amount of tuning
    /// `queueDrain` would have any effect. The tests assert that ordering.
    ///
    /// The other end of the range is a 90-minute lecture's transcript on a genuinely bad link. At
    /// a few hundred KB and a usable cellular floor of tens of kbit/s that is minutes of honest
    /// transfer, and a resource bound is the one timer that does not forgive slow progress.
    public var resource: TimeInterval

    public init(
        queueDrain: TimeInterval = 330,
        capturePayload: TimeInterval = 240,
        standard: TimeInterval = 60,
        resource: TimeInterval = 900
    ) {
        self.queueDrain = queueDrain
        self.capturePayload = capturePayload
        self.standard = standard
        self.resource = resource
    }

    public static let `default` = MurmurAPITimeouts()
}
