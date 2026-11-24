import AppIntents
import Foundation

/// "Start or Stop Recording" — the Action Button's intent.
///
/// **Compiled into both the app and `MurmurWidgets`,** because the Control Center / Action Button
/// control in the extension has to name it. An intent present in both targets runs in the *app's*
/// process, which is the only process that has the recorder; the extension's copy exists so the
/// control can be declared, and its `perform` is never the one that runs. It is still written to
/// say something true if it ever is.
///
/// On iOS 18 and later this is an `AudioRecordingIntent` (see the extension at the bottom), which
/// is what allows it to open the microphone with the app in the background and the phone locked.
/// On iOS 17 it opens the app first — see `RecordingRemote.run`.
struct ToggleRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Start or Stop Recording"
    static let description = IntentDescription(
        "Starts a Murmur recording, or stops the one in progress and saves it for transcription."
    )
    /// Pressing the Action Button with the phone locked must work without Face ID — that is the
    /// feature. Nothing is revealed by starting or stopping a recording.
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if MURMUR_WIDGET_EXTENSION
        return .result(dialog: "Open Murmur to record.")
        #else
        let dialog = try await RecordingRemote.shared.run(.toggle, continueInForeground: {
            try await requestToContinueInForeground("Murmur opens to start recording.")
        })
        return .result(dialog: dialog)
        #endif
    }
}

/// Used on iOS 17 only, where a background intent cannot open the microphone. App only:
/// `ForegroundContinuableIntent` is unavailable in extensions, and the app's copy is the one that
/// runs.
#if !MURMUR_WIDGET_EXTENSION
extension ToggleRecordingIntent: ForegroundContinuableIntent {}
#endif

@available(iOS 18.0, *)
extension ToggleRecordingIntent: AudioRecordingIntent {}
