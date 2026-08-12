import Foundation

/// Pure, OS-free logic for turning raw hotkey events into dictation actions.
///
/// This type deliberately knows nothing about Core Graphics, event taps, or AppKit so that
/// every branch in §7.1 of the PRD can be unit-tested without granting the test runner
/// Input Monitoring permission. `HotkeyManager` owns the OS plumbing and feeds this type.
///
/// Time is always passed in by the caller (`at:` parameters) rather than read from a clock,
/// which is what makes the double-tap / hold disambiguation deterministic under test.
public struct HotkeyStateMachine: Sendable {

    // MARK: - Inputs

    /// A raw event observed by the event tap, normalised to the hotkey we care about.
    public enum Event: Equatable, Sendable {
        /// The configured hotkey went down (for a modifier, its flag turned on).
        case keyDown
        /// The configured hotkey went up (for a modifier, its flag turned off).
        case keyUp
        /// The user pressed Escape.
        case escape
        /// The OS or app told us the modifier state is stale/unknown (screen lock, app switch,
        /// a `.flagsChanged` that shows our modifier absent while we believed it was held).
        case stateLost
    }

    // MARK: - Outputs

    /// What the `DictationEngine` should do in response to an event.
    public enum Action: Equatable, Sendable {
        case none
        /// Open the microphone and start buffering. Emitted on the very first key-down, before
        /// we know whether this is a tap, a hold, or the first half of a double-tap — buffering
        /// early is what stops the user's first syllable being clipped.
        case startRecording
        /// The gesture resolved to toggle mode; keep recording hands-free.
        case enterToggle
        /// Stop capture and send the buffer to the transcriber.
        case stopAndTranscribe
        /// Stop capture and throw the buffer away (too-short tap, Escape, or lost state).
        case discard
    }

    // MARK: - State

    public enum State: Equatable, Sendable {
        /// Nothing happening.
        case idle
        /// Key is down, but it has not been held long enough to commit to hold-to-talk yet.
        case pendingHold(downAt: TimeInterval)
        /// Held past the threshold: committed to hold-to-talk.
        case holding(startedAt: TimeInterval)
        /// Key was released quickly; waiting to see whether a second press arrives.
        case awaitingSecondTap(upAt: TimeInterval, startedAt: TimeInterval)
        /// Toggle mode: recording continues until the next tap or Escape.
        case toggling(startedAt: TimeInterval)
    }

    // MARK: - Configuration

    public struct Configuration: Equatable, Sendable {
        /// How long the key must be held before we commit to hold-to-talk (PRD §3.2: 400 ms).
        public var holdThreshold: TimeInterval
        /// How long after a quick release we wait for a second press (PRD §3.2: 400 ms).
        public var doubleTapWindow: TimeInterval
        /// Hard ceiling on a single recording; recording auto-stops and transcribes (PRD §3.1).
        public var maxRecordingDuration: TimeInterval

        public init(
            holdThreshold: TimeInterval = 0.4,
            doubleTapWindow: TimeInterval = 0.4,
            maxRecordingDuration: TimeInterval = 300
        ) {
            self.holdThreshold = holdThreshold
            self.doubleTapWindow = doubleTapWindow
            self.maxRecordingDuration = maxRecordingDuration
        }

        public static let `default` = Configuration()
    }

    public private(set) var state: State = .idle
    public var configuration: Configuration

    public init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    // MARK: - Derived state

    /// True whenever audio should be flowing into the buffer.
    public var isCapturing: Bool {
        switch state {
        case .idle: return false
        case .pendingHold, .holding, .awaitingSecondTap, .toggling: return true
        }
    }

    /// True once the gesture has resolved into hands-free toggle mode (drives the HUD's timer).
    public var isToggling: Bool {
        if case .toggling = state { return true }
        return false
    }

    /// When the current capture began, if any. Used for the HUD elapsed timer and the watchdog.
    public var captureStartedAt: TimeInterval? {
        switch state {
        case .idle: return nil
        case .pendingHold(let t): return t
        case .holding(let t): return t
        case .awaitingSecondTap(_, let t): return t
        case .toggling(let t): return t
        }
    }

    // MARK: - Transitions

    /// Feed a raw event in. Returns the action the engine should perform.
    public mutating func handle(_ event: Event, at now: TimeInterval) -> Action {
        switch event {
        case .keyDown: return handleKeyDown(at: now)
        case .keyUp: return handleKeyUp(at: now)
        case .escape: return cancelIfCapturing()
        case .stateLost: return cancelIfCapturing()
        }
    }

    /// Drive time-based transitions. `HotkeyManager` calls this from a repeating timer
    /// (~50 ms is plenty). It is safe — and expected — to call this when nothing is happening.
    ///
    /// This is also the watchdog required by PRD §7.1: if a key-up is ever missed, the
    /// `maxRecordingDuration` branch force-resets the machine instead of recording forever.
    public mutating func tick(at now: TimeInterval) -> Action {
        switch state {
        case .idle:
            return .none

        case .pendingHold(let downAt):
            if now - downAt >= configuration.holdThreshold {
                // Key is still down past the threshold → this is a hold, not a tap.
                state = .holding(startedAt: downAt)
            }
            return .none

        case .holding(let startedAt):
            if now - startedAt >= configuration.maxRecordingDuration {
                state = .idle
                return .stopAndTranscribe
            }
            return .none

        case .awaitingSecondTap(let upAt, _):
            if now - upAt > configuration.doubleTapWindow {
                // No second press arrived: this was an accidental tap.
                state = .idle
                return .discard
            }
            return .none

        case .toggling(let startedAt):
            if now - startedAt >= configuration.maxRecordingDuration {
                state = .idle
                return .stopAndTranscribe
            }
            return .none
        }
    }

    // MARK: - Private

    private mutating func handleKeyDown(at now: TimeInterval) -> Action {
        switch state {
        case .idle:
            state = .pendingHold(downAt: now)
            return .startRecording

        case .awaitingSecondTap(let upAt, let startedAt):
            if now - upAt <= configuration.doubleTapWindow {
                // Second press inside the window → hands-free toggle mode.
                state = .toggling(startedAt: startedAt)
                return .enterToggle
            }
            // Too late to be a double-tap. The stale first tap is discarded and this key-down
            // starts a fresh gesture. (`tick` normally gets here first; this covers the case
            // where events arrive faster than the timer.)
            state = .pendingHold(downAt: now)
            return .startRecording

        case .toggling:
            // A single tap while toggling ends the session.
            state = .idle
            return .stopAndTranscribe

        case .pendingHold, .holding:
            // Auto-repeat or a duplicate down event; ignore.
            return .none
        }
    }

    private mutating func handleKeyUp(at now: TimeInterval) -> Action {
        switch state {
        case .pendingHold(let downAt):
            if now - downAt >= configuration.holdThreshold {
                // Held long enough that this is a hold, even though no tick landed in between.
                state = .idle
                return .stopAndTranscribe
            }
            // Quick release: might be an accidental tap, might be the first half of a double-tap.
            // Keep capturing until the window closes so no speech is lost either way.
            state = .awaitingSecondTap(upAt: now, startedAt: downAt)
            return .none

        case .holding:
            state = .idle
            return .stopAndTranscribe

        case .idle, .awaitingSecondTap, .toggling:
            // In toggle mode the key-up that follows the stopping tap lands here — ignore it.
            return .none
        }
    }

    private mutating func cancelIfCapturing() -> Action {
        guard isCapturing else {
            state = .idle
            return .none
        }
        state = .idle
        return .discard
    }
}
