import AppIntents
import Foundation

/// "Start Recording" — for a Shortcut or Siri phrase that should only ever start.
///
/// A start while something is already recording does nothing, rather than stopping it: that is
/// the difference between this and `ToggleRecordingIntent`. `LiveActivityIntent` for the same
/// reason as there: it is what lets a background start put the Live Activity up.
struct StartRecordingIntent: AppIntent, LiveActivityIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Start Recording"
    static let description = IntentDescription("Starts a Murmur recording.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let dialog = try await RecordingRemote.shared.run(.start, continueInForeground: {
            try await requestToContinueInForeground("Murmur opens to start recording.")
        })
        return .result(dialog: dialog)
    }
}

@available(iOS 18.0, *)
extension StartRecordingIntent: AudioRecordingIntent {}

/// "Stop Recording" — stops and saves. Never discards: the audio goes into the same save →
/// transcribe pipeline as the Stop button. `LiveActivityIntent` so it always runs in the app's
/// process, where the recorder is, and may end the Live Activity from the background.
struct StopRecordingIntent: AppIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Recording"
    static let description = IntentDescription(
        "Stops the Murmur recording in progress and saves it for transcription."
    )
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    func perform() async throws -> some IntentResult & ProvidesDialog {
        // Stopping never needs the app in front, on any iOS version, so no foreground hop.
        let dialog = try await RecordingRemote.shared.run(.stop, continueInForeground: {})
        return .result(dialog: dialog)
    }
}

@available(iOS 18.0, *)
extension StopRecordingIntent: AudioRecordingIntent {}

/// What makes the three intents appear in Shortcuts, Spotlight, Siri and Settings › Action Button
/// › Shortcut › Murmur on a fresh install, with no setup.
struct MurmurShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleRecordingIntent(),
            phrases: [
                "Start or stop recording in \(.applicationName)",
                "Toggle recording in \(.applicationName)",
                "\(.applicationName) record",
            ],
            shortTitle: "Start or Stop Recording",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: StartRecordingIntent(),
            phrases: [
                "Start recording in \(.applicationName)",
                "Record a lecture in \(.applicationName)",
                "Start a \(.applicationName) recording",
            ],
            shortTitle: "Start Recording",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: StopRecordingIntent(),
            phrases: [
                "Stop recording in \(.applicationName)",
                "Stop the \(.applicationName) recording",
            ],
            shortTitle: "Stop Recording",
            systemImageName: "stop.circle"
        )
    }
}
