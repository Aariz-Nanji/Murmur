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
}
