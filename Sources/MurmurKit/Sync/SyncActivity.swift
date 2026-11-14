import Foundation

/// Something happened in the background that changes what a screen should be showing.
///
/// Deliberately coarse — two cases, not a change feed. Every consumer of this reacts by
/// re-fetching from the server, because the server is the source of truth for everything on
/// screen; a richer event would carry state that could disagree with what the next fetch
/// returns. What the cases buy is the ability to *not* react: the library cares about both, a
/// capture's detail screen cares only about the first.
public enum SyncEvent: String, Equatable, Sendable, CaseIterable {

    /// A note job reached a terminal state — notes were written, or generation was abandoned.
    ///
    /// Emitted only for `done`/`failed`, never for intermediate steps. Summarising chunk four of
    /// seven changes nothing a screen renders, so publishing it would make a 90-minute lecture
    /// reload the library seven times to show the same rows.
    case notesChanged

    /// What the library lists changed: a recording was queued, reached the server, ran out of
    /// retries, or was renamed, refiled or deleted — and, since folders exist, a folder was made,
    /// renamed or deleted.
    ///
    /// Still one case rather than four, and still for the reason at the top of this file: every
    /// consumer reacts by re-fetching, so a finer event would only let a screen skip a fetch it
    /// has no way to know is redundant. Renaming a capture changes a row; deleting a folder
    /// changes every row that was in it *and* the folder list; both are "look again".
    ///
    /// The rule that a screen must react by *reloading* and never by re-entering the work that
    /// published this is unchanged and matters more now, not less. A mutation publishes, the
    /// library reloads, and the reload mutates nothing — so nothing publishes again. A reload
    /// that drained or nudged would be a loop that costs a model call per turn, which is exactly
    /// what `LibraryView.reload(pushingQueue:)` is split in two to prevent.
    case capturesChanged
}

/// The seam between work that happens in the background and screens that have to notice.
///
/// This exists because there was nothing here at all, and the gap was invisible in exactly the
/// way an architectural gap is: `NoteJobDriver` was correctly built never to touch the UI, and
/// nothing else owned "and then what shows the answer". So the happy path *looked* broken — stop
/// a 90-minute lecture, watch the row say "Notes pending", watch the nudge loop succeed at every
/// step for three minutes, and watch the row go on saying "Notes pending" until the user
/// happened to pull to refresh.
///
/// A broadcaster rather than a callback, and it lives in MurmurKit rather than in the app, for
/// three reasons:
///
///  * **Two screens, not one.** The library and a capture's detail screen both have to react,
///    and either, both or neither may be on screen when a job finishes.
///  * **The publisher must not know about the subscriber.** `NoteJobDriver` and `SyncQueue` are
///    `Sendable` actors with no view layer in scope and no business acquiring one. Publishing a
///    domain event is not touching the UI.
///  * **It is testable here.** The iOS app target is in neither Swift test runner; MurmurKit is
///    in both. Logic put in `NoteQueueNudger` cannot be covered at all, so the logic is here and
///    the nudger stays a five-line adapter for `UIApplication` and background assertions.
///
/// Delivery is best-effort and lossy by design: each subscriber gets a buffer of one, newest
/// wins. A screen that is mid-reload when two events arrive should reload once more, not twice,
/// and the correct state is whatever the *next* fetch returns rather than whatever the event
/// backlog implies.
public actor SyncActivity {

    /// The instance the app wires up. Tests make their own so they never see each other's events.
    public static let shared = SyncActivity()

    private var subscribers: [UUID: AsyncStream<SyncEvent>.Continuation] = [:]

    public init() {}

    /// A stream of events, from now on. Ends when the consuming task is cancelled.
    ///
    /// `bufferingNewest(1)`: a consumer that reloads on every event is slower than the publisher
    /// by design, and coalescing a burst into one reload is the behaviour wanted, not a
    /// compromise. Unbounded buffering would queue up a redundant reload per event and make a
    /// scrolling list fight the user.
    public func events() -> AsyncStream<SyncEvent> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            subscribers[id] = continuation
            // Fires on cancellation of the consuming task and on an explicit `finish()`, which
            // is what keeps a dismissed screen's continuation from being retained forever. The
            // hop through a `Task` is unavoidable: the handler is synchronous and non-isolated,
            // and this is actor state.
            continuation.onTermination = { [weak self] _ in
                Task { await self?.unsubscribe(id) }
            }
        }
    }

    /// Tell everyone listening. Never blocks and never fails; a nudge that has finished its work
    /// must not be able to be held up by a screen that is slow to read.
    public func publish(_ event: SyncEvent) {
        for continuation in subscribers.values {
            continuation.yield(event)
        }
    }

    /// How many streams are currently live. For tests, and for nothing else.
    public var subscriberCount: Int { subscribers.count }

    private func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}
