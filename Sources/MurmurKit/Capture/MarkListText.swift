import Foundation

/// The words and numbers the recording screen's marks list is made of.
///
/// ### Why there is a marks list at all
///
/// The lower half of the recording screen was emptied when the live transcript preview was
/// removed. Leaving it blank was not an option — a screen that is lit for ninety minutes with a
/// third of it conspicuously unused reads as something failing to load — and filling it with
/// decoration would be worse.
///
/// What went there instead is the one thing the app already knew and had never shown. The Mark
/// button has been on this screen since the first build; tapping it appends a `CaptureBookmark`
/// and produces a haptic, and **that is the entire feedback**. A haptic is nothing at all if the
/// phone is on a desk, in a bag, or being held by someone who has just tapped three times because
/// they were not sure the first two registered. There was no way to find out how many marks a
/// lecture had, or where, until it had been recorded, transcribed, uploaded and opened again.
///
/// So the space now holds the marks, with the time each was made. It costs nothing to keep on
/// screen — the list changes only when the button is tapped, so there is no timer and no
/// animation, which matters on the one screen that has to survive a ninety-minute battery — and
/// it answers the question the button raises.
///
/// ### Why the text is here and not in the view
///
/// Same reason `DiscardRecordingText` is: the iOS target is compiled by neither test runner, so a
/// string built in a SwiftUI view is a string no test can see. The formatting has real edge cases
/// — an hour boundary, a mark at zero, the plural — and each one is a test below rather than an
/// argument.
public enum MarkListText: Sendable {

    /// The heading over the list. Says how many, because the count is the thing a person is
    /// checking when they look.
    public static func heading(count: Int) -> String {
        switch count {
        case ..<1: return "MARKS"
        case 1: return "1 MARK"
        default: return "\(count) MARKS"
        }
    }

    /// What is said when the list is empty and the user has not marked anything yet.
    ///
    /// Present tense and about the button, not about the absence. "No marks yet" describes a state
    /// the user did not ask about; this says what the control next to it is for, which is the only
    /// useful thing to put in an empty list on a screen nobody is reading carefully.
    public static let empty = "Tap Mark to note a moment you want to come back to."

    /// A mark's position in the recording: "4:07", or "1:04:07" once past an hour.
    ///
    /// Not zero-padded on the leading unit, unlike the big timer above it, and the difference is
    /// deliberate. The timer is a fixed-width clock that must not jitter as it counts, so it is
    /// "00:04:07" in tabular figures. These are read as a list of positions, where "4:07" is how a
    /// person writes a timestamp and "00:04:07" is how a machine does.
    public static func timestamp(atMs: Int) -> String {
        let total = max(0, atMs) / 1000
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    /// The same position, said rather than shown.
    ///
    /// VoiceOver reading "four colon zero seven" is not a timestamp, it is a fraction. The big
    /// timer already solved this for itself; a list of ten of them needs it more, not less.
    public static func spokenTimestamp(atMs: Int) -> String {
        let total = max(0, atMs) / 1000
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60

        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) hour\(hours == 1 ? "" : "s")") }
        if minutes > 0 { parts.append("\(minutes) minute\(minutes == 1 ? "" : "s")") }
        if seconds > 0 || parts.isEmpty {
            parts.append("\(seconds) second\(seconds == 1 ? "" : "s")")
        }
        return parts.joined(separator: " ")
    }

    /// How many of the most recent marks the screen shows.
    ///
    /// Four, and the cap is not cosmetic: a two-hour seminar can carry fifty marks, and a column
    /// of fifty `Text` views is a layout pass SwiftUI repeats on every one of the ninety minutes
    /// this screen is on. The older ones are not lost — every mark is in the payload — they are
    /// just not on a screen whose job is the last few minutes.
    public static let visibleMarks = 4

    /// The most recent marks, oldest first, so the array order is the visual order and the newest
    /// sits at the bottom nearest the controls.
    ///
    /// Newest at the bottom for the reason every captioning surface does it: new text arriving
    /// where the eye already is, pushing older text up. Newest-at-top would move the line a person
    /// is reading every time they tapped the button.
    public static func visible(_ bookmarks: [CaptureBookmark]) -> [CaptureBookmark] {
        Array(bookmarks.suffix(visibleMarks))
    }

    /// One line for the whole list, for VoiceOver.
    ///
    /// Combined rather than left as N separate elements: stepping through four timestamps one at a
    /// time on a recording screen is four gestures to learn one fact. The count is said first
    /// because it is the fact.
    public static func accessibilityLabel(_ bookmarks: [CaptureBookmark]) -> String {
        guard !bookmarks.isEmpty else { return empty }
        let shown = visible(bookmarks)
        let times = shown.map { spokenTimestamp(atMs: $0.atMs) }.joined(separator: ", ")
        let head = bookmarks.count == 1 ? "1 mark" : "\(bookmarks.count) marks"
        // Only when the cap actually hid something, so an ordinary lecture does not get a clause
        // explaining a truncation that did not happen.
        let qualifier = bookmarks.count > shown.count ? ", most recent " : " at "
        return "\(head)\(qualifier)\(times)"
    }
}
