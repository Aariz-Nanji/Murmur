import Foundation

// MARK: - The gesture, stated once
//
// **One activation starts. While recording, the next activation adds a mark. Releasing the
// button does nothing. Nothing on the Action Button or the Control Center tile stops a
// recording** (DESIGN.md, "Action Button and recording intents"): a pocket press, or a student
// reaching for a bookmark, must never end the lecture. Stopping is the app's Stop button. No
// intent sends `.stop` (anything an intent does can be put on the Action Button); the command
// and its rules stay here so the decision table is complete and tested.
//
// The Action Button's activation *is* the system's press-and-hold: iOS waits for the hold, fires
// the assigned intent exactly once, and tells the app nothing else — not when the finger lands,
// not how long it stays, not when it lifts. There is no API for a release event, so "record only
// while the button is held" (walkie-talkie style) cannot be built, and Murmur deliberately does
// not try to approximate it. A recording that stopped when the button came up would also be the
// wrong product: a lecture is an hour long and the phone goes back in a pocket.
//
// So every command here is a discrete, one-shot event, and the recording's state lives in the
// recorder, not in the button.

/// What a press of the Action Button (or a Shortcut, or Siri) should do, decided from what the
/// recorder is doing right now.
///
/// Pure and dependency-free on purpose: this file is compiled into the app **and** into
/// `MurmurNotesTests`, which is a logic-test bundle with no host app, so the rules below are
/// tested without AVFoundation, MurmurKit or a simulator microphone.
enum RecorderActivity: Equatable, Sendable {
    case idle
    /// A start has been asked for and has not finished yet — the app is opening (iOS 17), or the
    /// recorder has been live for less than `RecordingToggle.debounceSeconds`.
    case starting
    /// A recording was stopped less than `RecordingToggle.debounceSeconds` ago.
    case justStopped
    case recording
    /// Paused by the user from the recording screen.
    case paused
    /// Paused by the system — a phone call, Siri.
    case interrupted
    /// A recording was running in a process that is gone — iOS killed Murmur mid-lecture, or it
    /// crashed — and this process has no recorder for it. Its audio is on disk (the CAF survives a
    /// kill) and its Live Activity is still on the Lock Screen saying "Recording". An explicit
    /// Stop saves it; an Action Button press records again, so the rest of the lecture is kept.
    case orphaned
}

enum RecordingCommand: Equatable, Sendable {
    /// The Action Button's and the Control Center tile's command: start when idle, mark while
    /// recording. Never stops.
    case recordOrMark
    case start
    case stop
}

enum RecordingDecision: Equatable, Sendable {
    case start
    /// Stop the live recording and hand it to the normal save → outbox → transcribe path.
    case stop
    /// Take down the orphaned recording's Live Activity and save its audio from disk through the
    /// same outbox. What a stop means when the process that was recording has died.
    case recoverOrphan
    /// A second press while the first is still starting. Ignored, so one press never makes two
    /// recordings and a double press never stops a lecture a second after it began.
    case alreadyStarting
    /// Add a mark at this moment to the recording in progress. The recording carries on.
    case mark
    /// A press while the recording is paused or interrupted. Nothing is being captured, so there
    /// is no moment to mark; the press neither marks, resumes nor stops.
    case notMarkedWhilePaused
    /// A press right after a stop. Ignored, so a stop and a press a moment later never start an
    /// empty recording.
    case alreadyStopped
    /// Start asked for while a recording is already live (recording, paused or interrupted).
    case alreadyRecording
    /// Stop asked for with nothing live.
    case nothingToStop
}

enum RecordingToggle {

    /// How long after a start or a stop a *press* is still treated as part of that press.
    ///
    /// The Action Button is press-and-hold, so a deliberate second activation inside 1.5 s is not
    /// a thing people do; a duplicated delivery of the same activation, or a nervous double press,
    /// is. A mark one second into a lecture marks nothing useful; ignoring the press costs
    /// nothing. The explicit Start and Stop commands are not subject to this.
    static let debounceSeconds: TimeInterval = 1.5

    static func decide(_ command: RecordingCommand, activity: RecorderActivity) -> RecordingDecision {
        switch activity {
        case .starting:
            // Every command, explicit Stop included: during the start window there may be nothing
            // to stop yet (iOS 17 is still opening the app), and the press is far likelier to be a
            // duplicate of the one that started it than a considered "stop".
            return .alreadyStarting

        case .justStopped:
            switch command {
            case .recordOrMark: return .alreadyStopped
            case .start: return .start
            case .stop: return .nothingToStop
            }

        case .idle:
            return command == .stop ? .nothingToStop : .start

        case .orphaned:
            // Only an explicit Stop is about the dead recording the Lock Screen still shows; it is
            // saved from disk. A press — like an explicit Start — records again: the person thinks
            // Murmur is recording, and starting is what keeps the rest of the lecture. The orphan
            // is saved from disk either way, by the library's next refresh.
            return command == .stop ? .recoverOrphan : .start

        case .recording:
            switch command {
            case .recordOrMark: return .mark
            case .start: return .alreadyRecording
            case .stop: return .stop
            }

        // An explicit Stop keeps everything recorded so far: `stop()` closes the file with
        // whatever was written before the pause or the call. A press does nothing — there is no
        // live moment to mark, and resuming against a call that still owns the microphone would
        // fail anyway.
        case .paused, .interrupted:
            switch command {
            case .recordOrMark: return .notMarkedWhilePaused
            case .start: return .alreadyRecording
            case .stop: return .stop
            }
        }
    }

    /// What the recorder is doing, as a command should see it.
    ///
    /// - `live` is read from the recorder itself, never from a flag of our own, so a second press
    ///   always sees the recording the first one started — whichever screen, intent or relaunch
    ///   started it.
    /// - `orphanedRecording` is true when the recorder is idle but a recording from a dead process
    ///   is still showing (see `RecorderActivity.orphaned`).
    /// - A recording live for less than the debounce window is `.starting`; an idle recorder that
    ///   stopped inside it is `.justStopped`.
    static func activity(
        live: RecorderActivity,
        secondsSinceStart: TimeInterval?,
        secondsSinceStop: TimeInterval? = nil,
        orphanedRecording: Bool = false
    ) -> RecorderActivity {
        switch live {
        case .recording:
            if let secondsSinceStart, secondsSinceStart >= 0, secondsSinceStart < debounceSeconds {
                return .starting
            }
            return .recording
        case .idle:
            if orphanedRecording { return .orphaned }
            if let secondsSinceStop, secondsSinceStop >= 0, secondsSinceStop < debounceSeconds {
                return .justStopped
            }
            return .idle
        default:
            return live
        }
    }
}

/// The one recorder the app has, seen through the things a command can ask of it.
///
/// `RecordingRemote` is the real one. Tests use a fake.
@MainActor
protocol RecordingControlling: AnyObject {
    /// What the recorder is doing, *including* the debounce windows and an orphan.
    var activity: RecorderActivity { get }
    /// Start a recording. May suspend — on iOS 17 it waits for the app to come to the front.
    func beginRecording() async throws
    /// Stop and hand the audio to the save → transcribe pipeline. Never discards.
    func endRecording()
    /// Add a mark at this moment to the recording in progress.
    func markRecording()
    /// Save a recording whose process died (see `RecorderActivity.orphaned`) and take its Live
    /// Activity down. Never discards.
    func recoverOrphanedRecording() async
}

/// Runs commands against a `RecordingControlling`, and owns the one piece of state that cannot
/// live in the recorder: "a start is in flight".
///
/// That flag is the double-start guard. `beginRecording()` can suspend (the iOS 17 path waits for
/// the app to open), and a second press delivered during that suspension would otherwise see an
/// idle recorder and start again. Everything else — recording or not — is read from the recorder
/// at the moment of the press.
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
        case .mark:
            controller.markRecording()
        case .recoverOrphan:
            await controller.recoverOrphanedRecording()
        case .alreadyStarting, .alreadyStopped, .alreadyRecording, .nothingToStop, .notMarkedWhilePaused:
            break
        }
        return decision
    }
}

// MARK: - Microphone permission

/// The microphone permission as this file sees it, so the rule below is testable without
/// AVFoundation. `AudioRecorderService` and `RecordingRemote` map `AVAudioApplication`'s value in.
enum MicrophoneAccess: Equatable, Sendable {
    case granted
    case denied
    case undetermined
}

/// Whether a recording may start, as far as the microphone permission goes.
enum MicrophoneGate {
    enum Refusal: Equatable, Sendable {
        /// Turned off in Settings (or by Screen Time). Starting would record silence; the UI
        /// shows the recovery screen instead.
        case denied
        /// Never asked, and the system prompt cannot be shown here (the app is not in front).
        case notAskedYet
    }

    /// - Parameter canAsk: whether the system permission prompt can appear now, which needs the
    ///   app in front. An unasked permission with the app in front is not refused: starting the
    ///   audio session is what raises the prompt.
    static func refusal(for access: MicrophoneAccess, canAsk: Bool) -> Refusal? {
        switch access {
        case .granted: return nil
        case .denied: return .denied
        case .undetermined: return canAsk ? nil : .notAskedYet
        }
    }
}
