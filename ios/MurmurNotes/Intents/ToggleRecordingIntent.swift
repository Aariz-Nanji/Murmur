import AppIntents
import Foundation

/// "Start or Stop Recording" — the Action Button's intent.
///
/// ## The gesture
///
/// **One activation starts a recording; the recording keeps going after the button is released;
/// the next activation stops it and saves it.** The Action Button's activation is the system's
/// own press-and-hold: iOS waits out the hold and then runs this intent exactly once. Apps get no
/// press-down or release event — there is no API for one — so Murmur does not, and cannot,
/// implement "record only while held", and nothing here stops a recording when the button comes
/// up. Each `perform()` is one discrete toggle; whether Murmur is recording is read from the
/// recorder at that moment (`RecordingRemote.activity`), never from a flag this intent keeps.
///
/// ## Why it is a `LiveActivityIntent` as well as an `AudioRecordingIntent`
///
/// A press usually arrives with Murmur in the background or not running, often on a locked phone.
/// Two things then have to happen inside `perform()`, in this order: a Live Activity is requested,
/// and the microphone opens.
///
/// - `LiveActivityIntent` (iOS 17+) is what lets a background app *request* the Live Activity:
///   while it performs, ActivityKit treats the app as entitled ("targeted by an activity request
///   assertion"). As a bare `AudioRecordingIntent` the request was refused with "Requester is not
///   foreground" — reproduced in the iOS 27.2 simulator — and with no Live Activity the microphone
///   opened but delivered nothing: the recording froze at its header. That was the bug.
///   `LiveActivityIntent` also makes the system run this intent in the app's process even though
///   the control in `MurmurWidgets` compiles it too.
/// - `AudioRecordingIntent` (iOS 18+) is what permits the background microphone start, on the
///   condition that a Live Activity is shown for the length of the recording.
///
/// On iOS 17 there is no background microphone start, so the app copy is also a
/// `ForegroundContinuableIntent` and opens Murmur first — see `RecordingRemote.beginRecording`.
///
/// **Compiled into both the app and `MurmurWidgets`,** because the Control Center / Action Button
/// control in the extension has to name it. The extension's copy exists so the control can be
/// declared; its `perform` is never the one that runs. It is still written to say something true
/// if it ever is.
struct ToggleRecordingIntent: AppIntent, LiveActivityIntent {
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

/// "Mark" — the button on the recording Live Activity (Lock Screen and expanded Dynamic Island).
///
/// Lives in this file because this file is already compiled into both targets: the Live Activity's
/// `Button(intent:)` in `MurmurWidgets` needs the type, and the app's copy is the one that runs —
/// a `LiveActivityIntent` present in the app always performs in the app's process, where the
/// recorder is. Adds a mark at the current moment; never starts or stops anything.
struct MarkRecordingIntent: AppIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Mark the Recording"
    static let description = IntentDescription("Marks this moment in the Murmur recording in progress.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    /// The Live Activity's button, not something to offer in Shortcuts or Spotlight.
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        #if !MURMUR_WIDGET_EXTENSION
        await MainActor.run { _ = RecordingRemote.shared.mark() }
        #endif
        return .result()
    }
}
