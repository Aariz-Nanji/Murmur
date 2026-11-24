import Foundation

/// What a press of the Action Button (or a Shortcut, or Siri) should do, decided from what the
/// recorder is doing right now.
///
/// Pure and dependency-free on purpose: this file is compiled into the app **and** into
/// `MurmurNotesTests`, which is a logic-test bundle with no host app, so the rules below are
/// tested without AVFoundation, MurmurKit or a simulator microphone.
enum RecorderActivity: Equatable, Sendable {
    case idle
    /// A start has been asked for and has not finished yet — the app is opening (iOS 17), or the
    /// recorder has been live for less than `RecordingToggle.stopGraceSeconds`.
    case starting
    case recording
    /// Paused by the user from the recording screen.
    case paused
    /// Paused by the system — a phone call, Siri.
    case interrupted
}

enum RecordingCommand: Equatable, Sendable {
    /// One button for both: the Action Button's command.
    case toggle
    case start
    case stop
}

enum RecordingDecision: Equatable, Sendable {
    case start
    case stop
    /// A second press while the first is still starting. Ignored, so one press never makes two
    /// recordings and a double press never stops a lecture a second after it began.
    case alreadyStarting
    /// Start asked for while a recording is already live (recording, paused or interrupted).
    case alreadyRecording
    /// Stop asked for with nothing live.
    case nothingToStop
}

enum RecordingToggle {

    /// How long after a start a *toggle* is still treated as part of that start.
    ///
    /// The Action Button is press-and-hold, so a deliberate second press inside 1.5 s is not a
    /// thing people do; a duplicated delivery of the same press, or a nervous double press, is.
    /// Stopping a lecture one second in costs the lecture, ignoring the press costs nothing.
    /// The explicit Stop command is not subject to this — it says what it means.
    static let stopGraceSeconds: TimeInterval = 1.5

    static func decide(_ command: RecordingCommand, activity: RecorderActivity) -> RecordingDecision {
        switch activity {
        case .starting:
            // Every command, explicit Stop included: during the start window there may be nothing
            // to stop yet (iOS 17 is still opening the app), and the press is far likelier to be a
            // duplicate of the one that started it than a considered "stop".
            return .alreadyStarting

        case .idle:
            return command == .stop ? .nothingToStop : .start

        // Interrupted and paused stop like recording does, and all three keep everything recorded
        // so far: `stop()` closes the file with whatever was written before the call or the
        // pause. A press during a phone call is a person saying "I'm done", and resuming against
        // a call that still owns the microphone would fail anyway.
        case .recording, .paused, .interrupted:
            return command == .start ? .alreadyRecording : .stop
        }
    }

    /// Fold "live, but only just" into `.starting`, so a toggle inside the grace window is ignored.
    static func activity(
        live: RecorderActivity, secondsSinceStart: TimeInterval?
    ) -> RecorderActivity {
        guard live == .recording, let secondsSinceStart, secondsSinceStart < stopGraceSeconds else {
            return live
        }
        return .starting
    }
}

/// The one recorder the app has, seen through the two things a command can ask of it.
///
/// `RecordingRemote` is the real one. Tests use a fake.
@MainActor
protocol RecordingControlling: AnyObject {
    /// What the recorder is doing, *including* the start grace window.
    var activity: RecorderActivity { get }
    /// Start a recording. May suspend — on iOS 17 it waits for the app to come to the front.
    func beginRecording() async throws
    /// Stop and hand the audio to the save → transcribe pipeline. Never discards.
    func endRecording()
}

/// Runs commands against a `RecordingControlling`, and owns the one piece of state that cannot
/// live in the recorder: "a start is in flight".
///
/// That flag is the double-start guard. `beginRecording()` can suspend (the iOS 17 path waits for
/// the app to open), and a second press delivered during that suspension would otherwise see an
/// idle recorder and start again.
@MainActor
final class RecordingCommandRunner {

    private unowned let controller: any RecordingControlling
    private(set) var isStarting = false

    init(controller: any RecordingControlling) {
        self.controller = controller
    }

    var activity: RecorderActivity {
        isStarting ? .starting : controller.activity
    }

    @discardableResult
    func run(_ command: RecordingCommand) async throws -> RecordingDecision {
        let decision = RecordingToggle.decide(command, activity: activity)
        switch decision {
        case .start:
            isStarting = true
            defer { isStarting = false }
            try await controller.beginRecording()
        case .stop:
            controller.endRecording()
        case .alreadyStarting, .alreadyRecording, .nothingToStop:
            break
        }
        return decision
    }
}
