import Foundation

/// A reason the note queue is not going to make progress until somebody does something.
///
/// **The gap this fills.** `NoteJobDriver` deliberately swallows every failure: a nudge that
/// cannot reach the server has cost nothing and lost nothing, because the job is durable and the
/// next refresh retries. That is right for a tunnel, a cold-start 502 or a dropped radio — saying
/// "couldn't reach the server" on every subway journey is noise, and the user cannot act on it.
///
/// It is wrong for a failure that will still be there tomorrow. During the first real end-to-end
/// run the deployment answered `503 not_configured` — an API key genuinely absent from the
/// environment — to every single nudge, and the app showed *nothing at all*: the capture sat on
/// "Notes pending" indefinitely, the loop gave up silently every time, and finding out why took a
/// debugging session against a server that was saying it in one line on every response.
///
/// `APIError` already draws the line (`isRetryable`), and this type is the small, closed set of
/// non-retryable failures that are worth a person's attention. Everything else stays silent.
///
/// ## What reaches the screen
///
/// Both strings below are **fixed constants**. Nothing from the server is interpolated into
/// either, and that is deliberate rather than incidental: `APIError.notConfigured` carries a
/// `detail` naming the missing setting, which is operator vocabulary (`ANTHROPIC_API_KEY`), means
/// nothing to a reader, and is exactly the sort of value that grows a secret in it the first time
/// somebody makes the backend's message "more helpful". The detail is dropped on the way in — see
/// `init?(_:)` — so there is no path from a response body to a label.
public enum NoteQueueAlert: String, Equatable, Sendable, CaseIterable {

    /// The deployment is missing something note generation needs, and will keep missing it.
    /// Server-side `503 not_configured`.
    case serverNotConfigured

    /// This device's key is gone or revoked, so nothing this phone asks for will be answered.
    /// Server-side `401`.
    case deviceNotAuthorised

    /// The alert an error deserves, or nil when the user should never hear about it.
    ///
    /// Nil is the common answer and the safe default. A `.server`, a `.transport` or a timeout is
    /// a blip; `.rejected` and `.forbidden` are non-retryable but are not things a user of this
    /// screen can do anything about — a malformed job-run request or a bad bootstrap secret is a
    /// bug or a registration problem, and neither belongs on a library row about a lecture.
    ///
    /// Note the deliberately valueless pattern on `.notConfigured`: the associated `detail` is not
    /// bound, so it cannot be carried any further even by accident.
    public init?(_ error: APIError) {
        switch error {
        case .notConfigured: self = .serverNotConfigured
        case .unauthorized: self = .deviceNotAuthorised
        case .forbidden, .rejected, .server, .transport: return nil
        }
    }

    /// One short clause for a library row, which already renders a status like "Notes pending"
    /// in the same place and has room for nothing longer.
    public var rowNote: String {
        switch self {
        case .serverNotConfigured: return "Notes unavailable — server not set up"
        case .deviceNotAuthorised: return "Notes unavailable — device not authorised"
        }
    }

    /// The full sentence for a capture's detail screen, where there is room to say what happened,
    /// what to do, and — the part that matters most to somebody who has just recorded a lecture —
    /// that nothing has been lost.
    public var message: String {
        switch self {
        case .serverNotConfigured:
            return """
                Notes cannot be generated: the server is missing a setting it needs. \
                Your recording and its transcript are safe and nothing has to be recorded again — \
                notes will generate once that setting is added.
                """
        case .deviceNotAuthorised:
            return """
                Notes cannot be generated: this device is no longer authorised. \
                Register it again in Settings. Your recording and its transcript are safe.
                """
        }
    }
}

/// Whether the note queue is currently blocked on something a person has to fix.
///
/// A value type on purpose. The decision about what to show, and — harder — about when to stop
/// showing it, is the part worth testing, and the iOS app target is in neither Swift test runner.
/// So the rules live here, in MurmurKit, and the app holds one of these inside an `@Observable`
/// box and renders `alert`.
///
/// ## When an alert clears
///
/// Only on proof, and the only proof available is a successful call. `iterations > 0` means at
/// least one `POST /api/jobs/run` was answered, which cannot happen on a deployment that is
/// missing its key (the route refuses before it claims anything) or from a device whose key has
/// been revoked (the route refuses before that). One success therefore retires both alerts.
///
/// Everything else leaves the alert exactly where it was, and each for its own reason:
///
///  * **`.unreachable`** — the loop ran out of transient retries. It learned nothing, so it must
///    not clear a standing alert, and it must not raise one either.
///  * **`.cancelled`** — the phone was locked mid-loop. Learned nothing.
///  * **`.alreadyRunning`** — this nudge folded into a loop already in flight and made no request
///    at all. Treating that as good news would blink the banner off every time a second screen
///    nudged, which on this app is constantly: the library and a capture's detail screen both
///    nudge on refresh.
///  * **A bound exit with no completed work** — the loop stopped on its own clock. Says nothing
///    about the server's health.
public struct NoteQueueHealth: Equatable, Sendable {

    /// What to tell the user, or nil when there is nothing they can act on.
    public private(set) var alert: NoteQueueAlert?

    public init(alert: NoteQueueAlert? = nil) {
        self.alert = alert
    }

    /// Fold in what one nudge found out.
    public mutating func record(_ nudge: NoteQueueNudge) {
        // A permanent refusal wins over anything this pass managed beforehand. In practice the
        // two do not co-occur — the refusals here are answered before a job is ever claimed — but
        // if they ever did, the one the user needs to know about is the one that stopped the loop.
        if let raised = nudge.alert {
            alert = raised
            return
        }
        if nudge.iterations > 0 {
            alert = nil
        }
    }
}
