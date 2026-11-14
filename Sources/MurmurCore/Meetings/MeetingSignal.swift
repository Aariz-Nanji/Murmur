import Foundation

/// Decides whether to *offer* to record. Never decides to record.
///
/// Split from the APIs that feed it — CoreAudio and `NSWorkspace` — because a decision that can
/// only be exercised by joining a real call is a decision nobody can test.
///
/// **The microphone is the signal; the app list only removes false positives.** Another process
/// holding the input device is the strongest available evidence that a call is happening *now*,
/// and it is app-agnostic, so a class in a browser tab is caught as readily as one in Zoom. The
/// alternatives were considered and rejected in the design: a running meeting app is no evidence
/// at all (Teams is always running), calendar events cost a permission this app otherwise avoids
/// and are useless to someone who keeps no calendar, and waiting for audio to play misses a
/// class joined muted.
public enum MeetingSignal {

    /// Bundle identifiers that make a held microphone likely to be a meeting.
    ///
    /// Browsers are here because Google Meet has no app. That widens the net — a browser playing
    /// a video while something else holds the mic could qualify — and that is the right trade
    /// when the cost of a false positive is one dismissal and the cost of a false negative is a
    /// lecture.
    public static let knownMeetingApps: Set<String> = [
        "us.zoom.xos",
        "com.microsoft.teams2",
        "com.microsoft.teams",
        "com.cisco.webexmeetingsapp",
        "com.google.Chrome",
        "com.apple.Safari",
        "org.mozilla.firefox",
        "company.thebrowser.Browser",
    ]

    /// The subset of `knownMeetingApps` that are browsers.
    ///
    /// Additive: nothing about *whether* to offer depends on it. It exists so the offer can name
    /// the right app — a browser is the weakest evidence of which call is happening, because it
    /// is always running and usually holding the microphone for something else entirely. See
    /// `MeetingWatcher.trigger`.
    public static let browserApps: Set<String> = [
        "com.google.Chrome",
        "com.apple.Safari",
        "org.mozilla.firefox",
        "company.thebrowser.Browser",
    ]

    public static func shouldOffer(
        microphoneInUse: Bool,
        runningBundleIDs: Set<String>,
        ourOwnDictationActive: Bool,
        suppressed: Set<String>
    ) -> Bool {
        // Dictation holds the microphone every single time it runs. Checked first because it is
        // the one false positive that would fire daily.
        guard !ourOwnDictationActive else { return false }
        guard microphoneInUse else { return false }

        let candidates = runningBundleIDs
            .intersection(knownMeetingApps)
            .subtracting(suppressed)
        return !candidates.isEmpty
    }
}
