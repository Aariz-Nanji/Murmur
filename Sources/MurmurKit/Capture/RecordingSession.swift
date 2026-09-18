import Foundation

/// The bookkeeping for one recording: how long it has actually been capturing, where the user
/// dropped bookmarks, and what a phone call did to both.
///
/// Deliberately free of `AVFoundation`. All time arrives as a monotonic `TimeInterval` supplied
/// by the caller, which is what makes a sixty-second phone call testable in microseconds.
public struct RecordingSession: Equatable, Sendable {

    public enum State: Equatable, Sendable {
        case idle
        case recording
        /// Paused by the system — almost always an incoming call.
        case interrupted
        /// Paused by the user, from the recording screen.
        ///
        /// A separate case from `interrupted` and not a flag beside it, because the two differ in
        /// the one thing the recorder acts on: who is allowed to end it. An interruption is ended
        /// by the system — `AVAudioSession`'s `.ended` notification, or the app coming back to the
        /// foreground — and `AudioRecorderService.resumeIfInterrupted` is wired to both. A user
        /// pause is ended by the user, and must survive a phone call, a trip to the home screen and
        /// a foregrounding without quietly resuming itself. One state with a flag would mean every
        /// one of those call sites had to remember to check the flag; two states means the compiler
        /// and the `guard`s do it.
        case paused
        case finished
    }

    public let clientId: UUID
    public let type: CaptureType
    /// Wall-clock start, for the payload. Not used for any arithmetic.
    public let startedAt: Date

    public private(set) var state: State = .idle
    public private(set) var bookmarks: [CaptureBookmark] = []
    /// Recorded-time offsets, in ms, where capture stopped and later resumed.
    public private(set) var segmentBoundariesMs: [Int] = []

    /// Total recorded seconds banked before the current run began. Interruptions bank time and
    /// reset the mark, which is how interrupted time is excluded without any clock arithmetic
    /// at read time.
    private var bankedSeconds: TimeInterval = 0
    private var runStartedAt: TimeInterval?

    public init(clientId: UUID = UUID(), type: CaptureType, startedAt: Date = Date()) {
        self.clientId = clientId
        self.type = type
        self.startedAt = startedAt
    }

    // MARK: - Transitions

    public mutating func start(at now: TimeInterval) {
        guard state == .idle else { return }
        state = .recording
        runStartedAt = now
    }

    public mutating func interrupt(at now: TimeInterval) {
        guard state == .recording else { return }
        suspend(at: now)
        state = .interrupted
    }

    /// The user pressed Pause.
    ///
    /// **Deliberately the same mechanism as an interruption, rather than a second one.** §4 already
    /// says what a gap in a recording is: time that is banked rather than counted, and a segment
    /// boundary at the offset where capture stopped, so the transcript can show that something was
    /// missed instead of running two sentences together as if nothing happened. A user pause is a
    /// gap in exactly that sense — the only difference is who asked for it — so it goes through the
    /// same `suspend(at:)` and produces the same boundary. Inventing a second kind of gap would
    /// mean the transcript could not tell them apart anyway, and would give the app two answers to
    /// "how long is this recording?".
    public mutating func pause(at now: TimeInterval) {
        guard state == .recording else { return }
        suspend(at: now)
        state = .paused
    }

    /// Bank what has been captured so far and mark where capture stopped.
    ///
    /// Shared by `interrupt` and `pause` so that the two cannot drift. The banking is what excludes
    /// the gap from `elapsed` without any clock arithmetic at read time: `runStartedAt` goes away,
    /// so the clock simply stops being consulted until something sets it again.
    private mutating func suspend(at now: TimeInterval) {
        bankedSeconds = elapsed(at: now)
        runStartedAt = nil
        segmentBoundariesMs.append(Int((bankedSeconds * 1000).rounded()))
    }

    public mutating func resume(at now: TimeInterval) {
        guard state == .interrupted else { return }
        runStartedAt = now
        state = .recording
    }

    /// The user pressed Resume.
    ///
    /// Separate from `resume(at:)` so that the system's recovery path — which fires on every
    /// foregrounding — cannot end a pause the user asked for. Appends to the same recording: the
    /// `clientId`, the file on disk, the bookmarks and the banked seconds are all untouched, and
    /// the only thing that changes is that the clock starts being consulted again.
    public mutating func resumeFromPause(at now: TimeInterval) {
        guard state == .paused else { return }
        runStartedAt = now
        state = .recording
    }

    /// The system took the audio session while the user had the recording paused.
    ///
    /// Hands a paused recording to the interruption machinery, which is the only thing that knows
    /// how to get it back: `AudioRecorderService.resumeIfInterrupted` retries on `.ended` and on
    /// every foregrounding, and a pause the user can no longer end by pressing Resume — because
    /// something else owns the microphone — needs exactly that.
    ///
    /// Takes no time and records no boundary, and both are the point. No time has passed in the
    /// recording's terms since the pause banked it, and the missing audio is one contiguous gap
    /// rather than two: a second boundary at the same offset would tell the transcript there were
    /// two interruptions where the user experienced one.
    public mutating func interruptWhilePaused() {
        guard state == .paused else { return }
        state = .interrupted
    }

    public mutating func finish(at now: TimeInterval) {
        guard state == .recording || state == .interrupted || state == .paused else { return }
        bankedSeconds = elapsed(at: now)
        runStartedAt = nil
        state = .finished
    }

    // MARK: - Reading

    /// Recording, or on its way back to recording.
    ///
    /// The question a screen actually wants answered — "is there a lecture in progress that must
    /// not be replaced by a new one?" — and the reason it is here rather than spelled out at each
    /// call site is that the honest answer is three of the five cases. A site that wrote
    /// `state == .recording` would let a user start a second recording over the top of a paused
    /// one, and the first would be the one lost.
    public var isLive: Bool {
        state == .recording || state == .paused || state == .interrupted
    }

    /// Seconds of audio actually captured. Excludes time spent interrupted **and time spent
    /// paused** — the same exclusion, because it is the same banking.
    public func elapsed(at now: TimeInterval) -> TimeInterval {
        guard let runStartedAt else { return bankedSeconds }
        return bankedSeconds + max(0, now - runStartedAt)
    }

    /// Final length, valid once finished.
    public var durationSeconds: Int {
        Int(bankedSeconds.rounded())
    }

    public mutating func addBookmark(at now: TimeInterval, label: String? = nil) {
        // Only while actually capturing: a bookmark dropped during a phone call would point at
        // audio that does not exist.
        guard state == .recording else { return }
        bookmarks.append(CaptureBookmark(atMs: Int((elapsed(at: now) * 1000).rounded()), label: label))
    }
}
