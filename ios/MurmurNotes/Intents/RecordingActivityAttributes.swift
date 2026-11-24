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
        }

        var status: Status
        /// Seconds of audio captured as of `capturedAt`. Paused and interrupted time excluded,
        /// exactly as `RecordingSession.elapsed(at:)` counts it.
        var elapsedSeconds: TimeInterval
        var capturedAt: Date

        /// The instant the timer would read zero if it had run uninterrupted — what a running
        /// `Text(timerInterval:)` counts up from.
        var timerStart: Date { capturedAt.addingTimeInterval(-elapsedSeconds) }
    }
}
