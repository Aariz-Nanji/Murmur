import Foundation

/// The background task identifiers, in one place so `Info.plist`, the registrations and the test
/// that checks the two agree cannot drift. Compiled into the app and into `MurmurNotesTests`.
enum TranscriptionTaskID {

    /// `BGContinuedProcessingTask` (iOS 26+): Stop, then lock the phone.
    ///
    /// **A wildcard family, where the spec asked for one fixed identifier.** The iOS 26 SDK says a
    /// continued-processing identifier "ought to use wildcard notation": the permitted entry is
    /// `<bundle id>.<context>.*` and each submission is `<bundle id>.<context>.<suffix>`. A launch
    /// handler is registered per submission (continued-processing registrations are exempt from the
    /// register-before-launch-finishes rule) and registering one identifier twice kills the app, so
    /// each submission gets a fresh suffix. What the spec wanted from a single identifier — "is a
    /// run already in progress?" answerable without asking the scheduler — is kept by
    /// `CaptureFinisher`, which never submits while a run is active or pending.
    static let continuedPrefix = "com.aariznanji.murmurnotes.transcribe"
    static let continuedPermitted = continuedPrefix + ".*"

    static func continued(suffix: String = UUID().uuidString.lowercased()) -> String {
        "\(continuedPrefix).\(suffix)"
    }

    /// `BGProcessingTask`, every iOS version: pick up a pass iOS interrupted, at a time the system
    /// chooses — typically charging and idle. Deliberately *not* under the `transcribe.*` wildcard.
    static let resume = "com.aariznanji.murmurnotes.resume-transcription"

    /// Everything `BGTaskSchedulerPermittedIdentifiers` must contain.
    static let permitted = [continuedPermitted, resume]
}
