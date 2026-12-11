import AppIntents
import Foundation

/// "Start Recording" — for a Shortcut or Siri phrase that should only ever start.
///
/// A start while something is already recording does nothing, rather than marking it: that is
/// the difference between this and `RecordOrMarkIntent`. `LiveActivityIntent` for the same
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

// There is deliberately no "Stop Recording" intent. DESIGN.md: nothing on the Action Button stops
// a recording, and whatever an intent can do, a person can assign to the Action Button (Settings ›
// Action Button › Shortcut) or say to Siri by accident. Stopping is the app's Stop button. A
// hidden intent would not do: a Shortcut someone built with it before would keep working.

/// What makes the two intents appear in Shortcuts, Spotlight, Siri and Settings › Action Button
/// › Shortcut › Murmur on a fresh install, with no setup.
struct MurmurShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RecordOrMarkIntent(),
            phrases: [
                // Every phrase says "record": when nothing is recording, this starts the
                // microphone, so a phrase that promised only a mark would mislead.
                "Record or mark in \(.applicationName)",
                "\(.applicationName) record",
            ],
            shortTitle: "Record or Mark",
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
    }
}
