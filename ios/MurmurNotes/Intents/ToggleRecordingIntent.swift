import AppIntents
import Foundation

/// "Record or Mark" — the Action Button's and the Control Center tile's intent.
///
/// ## The gesture
///
/// **One activation starts a recording; the recording keeps going after the button is released;
/// while it records, the next activation adds a mark. Nothing here stops a recording**
/// (DESIGN.md, "Action Button and recording intents"). The Action Button's activation is the
/// system's own press-and-hold: iOS waits out the hold and then runs this intent exactly once.
/// Apps get no press-down or release event — there is no API for one — so Murmur does not, and
/// cannot, implement "record only while held". Each `perform()` is one discrete press; whether
/// Murmur is recording is read from the recorder at that moment (`RecordingRemote.activity`),
/// never from a flag this intent keeps.
///
/// Stopping is the app's Stop button, or the explicit `StopRecordingIntent` ("Stop Recording"),
/// which someone has to choose by name.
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
/// A mark needs no foreground hop on any version.
///
/// **Compiled into both the app and `MurmurWidgets`,** because the Control Center / Action Button
/// control in the extension has to name it. The extension's copy exists so the control can be
/// declared; its `perform` is never the one that runs. It is still written to say something true
/// if it ever is.
struct RecordOrMarkIntent: AppIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Record or Mark"
    static let description = IntentDescription(
        "Starts a Murmur recording. While one is recording, marks this moment in it. Never stops a recording."
    )
    /// Pressing the Action Button with the phone locked must work without Face ID — that is the
    /// feature. Nothing is revealed by starting a recording or marking one.
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if MURMUR_WIDGET_EXTENSION
        return .result(dialog: "Open Murmur to record.")
        #else
        let dialog = try await RecordingRemote.shared.run(.recordOrMark, continueInForeground: {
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
extension RecordOrMarkIntent: ForegroundContinuableIntent {}
#endif

@available(iOS 18.0, *)
extension RecordOrMarkIntent: AudioRecordingIntent {}

/// The intent the Action Button and Shortcuts were given before Record or Mark, under its old
/// type name, so a Shortcut or an Action Button set up with it keeps working. It used to stop a
/// recording on the second press; it now does exactly what `RecordOrMarkIntent` does, so an old
/// setup can no longer end a lecture. Hidden: new setups get `RecordOrMarkIntent`.
struct ToggleRecordingIntent: AppIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Record or Mark"
    static let description = IntentDescription(
        "Starts a Murmur recording. While one is recording, marks this moment in it. Never stops a recording."
    )
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if MURMUR_WIDGET_EXTENSION
        return .result(dialog: "Open Murmur to record.")
        #else
        let dialog = try await RecordingRemote.shared.run(.recordOrMark, continueInForeground: {
            try await requestToContinueInForeground("Murmur opens to start recording.")
        })
        return .result(dialog: dialog)
        #endif
    }
}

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
