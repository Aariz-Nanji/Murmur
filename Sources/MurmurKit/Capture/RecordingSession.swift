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
        bankedSeconds = elapsed(at: now)
        runStartedAt = nil
        state = .interrupted
        segmentBoundariesMs.append(Int((bankedSeconds * 1000).rounded()))
    }

    public mutating func resume(at now: TimeInterval) {
        guard state == .interrupted else { return }
        runStartedAt = now
        state = .recording
    }

    public mutating func finish(at now: TimeInterval) {
        guard state == .recording || state == .interrupted else { return }
        bankedSeconds = elapsed(at: now)
        runStartedAt = nil
        state = .finished
    }

    // MARK: - Reading

    /// Seconds of audio actually captured. Excludes time spent interrupted.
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
