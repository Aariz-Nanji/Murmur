import ActivityKit
import Foundation

/// The recording Live Activity's data. Compiled into the app (which starts, updates and ends it)
/// and into `MurmurWidgets` (which draws it).
///
/// **Carries no lecture name, folder or anything else about the lecture.** The Lock Screen is
/// Private by default (Design D, "Lock Screen & widgets"), and the setting that would allow a
/// name does not exist yet. When it does, the name belongs in `ContentState` as an optional, so
/// turning the setting on mid-lecture is an update rather than a new activity.
struct RecordingActivityAttributes: ActivityAttributes {

    struct ContentState: Codable, Hashable, Sendable {
        enum Status: String, Codable, Hashable, Sendable {
            case recording
            case paused
            case interrupted
            /// The recording has stopped and the activity now follows what happens to it:
            /// "Saved · Transcribing on this iPhone" → "Writing notes" → "Notes ready". The words
            /// are in `detail`, chosen by `AfterStopPhase` in MurmurKit (which this extension does
            /// not link), so the copy lives where a test can read it.
            case afterStop
        }

        var status: Status
        /// Seconds of audio captured as of `capturedAt`. Paused and interrupted time excluded,
        /// exactly as `RecordingSession.elapsed(at:)` counts it.
        var elapsedSeconds: TimeInterval
        var capturedAt: Date
        /// How many marks the lecture has, so a Mark pressed on the Lock Screen visibly lands.
        /// A count only — never a mark's label, which could say what the lecture is about.
        /// Optional so an activity encoded before this field existed still decodes.
        var marks: Int?
        /// After Stop only. The name line — "Your recording" while the Lock Screen is Private,
        /// which is the only mode there is today. Optional so older encodings still decode.
        var headline: String?
        /// After Stop only. The state words, e.g. "Saved · Transcribing on this iPhone".
        var detail: String?

        /// The instant the timer would read zero if it had run uninterrupted — what a running
        /// `Text(timerInterval:)` counts up from.
        var timerStart: Date { capturedAt.addingTimeInterval(-elapsedSeconds) }
    }
}
