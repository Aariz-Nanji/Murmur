import Foundation

/// The words on the offer.
///
/// Separated from the view because the wording carries a promise — that nothing has been
/// captured yet — and a promise is worth a test.
public enum MeetingPromptText {

    /// The app names shown in the offer.
    ///
    /// Deliberately the same set as `MeetingSignal.knownMeetingApps`, and pinned to it by a test:
    /// a name for an app the watcher never triggers on is text nobody can ever read, and an app
    /// the watcher *does* trigger on with no name here says "Meeting started" when it could have
    /// said which app. Browsers are in the set because Google Meet has no app of its own — which
    /// also means any website holding the microphone can raise this offer. That is Task 1's
    /// trade, made knowingly: one dismissal against a missed lecture.
    public static let knownNames: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Teams",
        "com.microsoft.teams": "Teams",
        "com.cisco.webexmeetingsapp": "Webex",
        "com.google.Chrome": "Chrome",
        "com.apple.Safari": "Safari",
        "org.mozilla.firefox": "Firefox",
        "company.thebrowser.Browser": "Arc",
    ]

    public static func title(for bundleID: String) -> String {
        if let name = knownNames[bundleID] { return "\(name) meeting started" }
        return "Meeting started"
    }

    public static func neverButton(for bundleID: String) -> String {
        if let name = knownNames[bundleID] { return "Never for \(name)" }
        return "Never for this app"
    }

    /// Says what will happen, not what has happened.
    public static let body = "Record it and write up notes?"
    public static let record = "Record"
    public static let notNow = "Not now"

    // MARK: - Not enough room

    public static let noRoomTitle = "Not enough disk space"
    public static let recordAnyway = "Start anyway"
    public static let dismiss = "Dismiss"

    /// Names the number of minutes, because "not enough space" alone leaves the user with no way
    /// to judge whether deleting one file is enough or the lecture is simply not going to fit.
    public static func noRoomBody(minutes: Int) -> String {
        guard minutes > 0 else {
            return "There is no room left for a recording. Free up space and start again."
        }
        return "There is room for about \(minutes) min, and a class usually needs 90. "
            + "Free up space, or start anyway and keep what fits."
    }

    /// Read after a click, so naming the recording is a statement about what was attempted
    /// rather than a claim that anything was captured.
    public static let startFailedTitle = "Could not start recording"

    // MARK: - A recording that is failing

    /// Unlike the offer, this one is read while a recording really is running, so naming it is
    /// honest rather than a false claim.
    public static let writeFailureTitle = "This recording is not reaching the disk"
    public static let stopRecording = "Stop and keep what was saved"

    public static func writeFailureBody(_ detail: String) -> String {
        "\(detail) Everything up to this point is still on disk; stopping keeps it."
    }

    // MARK: - After the recording, on the way to the server

    /// Shown once a class has been recorded on a Mac that has never been registered.
    ///
    /// **Said at Stop rather than logged**, because this is the one state the durable outbox
    /// cannot rescue: with no device key there is no outbox to write to, so the recording is a
    /// file and nothing else until the Mac is connected. It is not lost — connecting picks it up
    /// on the next launch — and saying both halves is the point.
    public static let notConnectedTitle = "This Mac is not connected to Murmur yet"
    public static let notConnectedBody =
        "The recording is saved on this Mac, but it cannot be written up until this Mac is "
        + "connected to your account. Open Settings → Sync & Drive to connect it, and this class will "
        + "be picked up."

    // MARK: - The permission the lecture actually needs

    /// Said at the click, not written to a log nobody reads.
    ///
    /// System audio capture is the lecture — without Screen Recording there is nothing worth
    /// keeping — and this is the only sentence that ever tells the user so. The flow behind it
    /// (`PermissionsManager.requestScreenRecording`) existed from Task 4 with **no call sites at
    /// all**, so a user whose permission was missing got a `CaptureError` in a panel that the next
    /// five-second poll replaced with another offer to record.
    public static let noScreenRecordingTitle = "Murmur needs permission to hear the call"

    /// Names the relaunch, because macOS does not apply this grant to a running app and a user who
    /// grants it and clicks Record again would otherwise be refused a second time with no idea why.
    public static let noScreenRecordingBody =
        "Recording a class means capturing what your Mac is playing, which macOS calls Screen "
        + "Recording. Turn Murmur on in System Settings → Privacy & Security → Screen Recording, "
        + "then quit and reopen Murmur. Nothing has been recorded."

    /// Every message about a failed transcription ends by saying the recording is safe, because
    /// after this change it always is — that is what the outbox entry written at Stop guarantees,
    /// and it is the one thing a user needs to know when transcription fails.
    public static let transcriptionFailedTitle = "This class has not been written up yet"
}
