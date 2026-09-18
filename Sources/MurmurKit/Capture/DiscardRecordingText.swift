import Foundation

/// What the app says before throwing away a lecture that is still being recorded.
///
/// ### Why the words are a type and not three string literals in a view
///
/// The same reason `CaptureCardText` is: nothing in the iOS target is compiled by either test
/// runner, so a `private var message` inside a SwiftUI `ViewModifier` is untested by construction.
/// That is tolerable for a label on a chip. It is not tolerable here, because the *number in the
/// sentence* is the only thing standing between a user and deleting a ninety-minute lecture they
/// meant to keep — "Discard 2 minutes of recording?" over an hour and a half of audio is a
/// confirmation that actively causes the accident it exists to prevent.
///
/// ### The shape of the dialog, and why it is this way round
///
/// **Stop means save, and there is no Save button.** The default outcome of every failure — a flat
/// battery, a crash, a grabbed phone, a user who simply walks away — must be that the recording is
/// kept, so the only way to lose one is to ask for it and then confirm it. That makes this the one
/// sentence on the recording screen that has to be read rather than dismissed, and it is written
/// the way `DeleteCaptureDialog` is written: name the thing, name what goes with it, promise
/// nothing comes back.
///
/// What is different from the library's delete is what identifies the recording. A capture in the
/// library has a title and the dialog says it. A recording in progress has a suggested title
/// nobody has read yet and only one of it exists on the whole screen, so the title would identify
/// nothing — **what the user is actually about to lose is the elapsed time**, and that is what goes
/// in the title of the dialog.
public enum DiscardRecordingText {

    /// The question, with the loss in it.
    ///
    /// Falls back to the unqualified sentence below one second, rather than offering to discard
    /// "0 seconds" — a duration of zero reads as "there is nothing here", which is exactly the
    /// wrong impression to leave in front of a destructive button.
    public static func title(elapsedSeconds: Int) -> String {
        guard elapsedSeconds >= 1 else { return "Discard this recording?" }
        return "Discard \(spokenDuration(seconds: elapsedSeconds)) of recording?"
    }

    /// Everything that is true about discarding, in the order a person needs it.
    ///
    /// Three claims, and each one is a thing the library's delete dialog cannot say. Nothing was
    /// ever uploaded, so there is no server copy to fall back on and no "on the server and on this
    /// phone" hedge — it is only here, and then it is nowhere. It never reaches the library, which
    /// is the question a user asks next ("will it turn up in the list anyway?"). And there is no
    /// undo, which is the same promise `DeleteCaptureDialog` makes and for the same reason: there
    /// is no soft delete anywhere in this app.
    public static let message = """
    Nothing has been saved yet: the audio is deleted from this phone straight away, nothing is \
    uploaded, and this never appears in your library. Nothing brings it back.
    """

    /// The destructive button. Says what it destroys, in the words the rest of the app uses for a
    /// recording that never reached the server — see `DiscardWaitingDialog`.
    public static let confirm = "Discard recording"

    /// The way out, named for what it does rather than for the dialog it closes.
    ///
    /// **"Keep recording" and not "Cancel", and the double meaning is deliberate and correct**: it
    /// is both "keep this recording" and "carry on recording", and both are exactly what happens.
    /// "Cancel" on a recording screen is the worst available word — it is one letter of context
    /// away from reading as "cancel the recording", which is the thing the button prevents.
    public static let cancel = "Keep recording"

    /// The menu item that raises the dialog. Trailing ellipsis because it asks before it acts,
    /// which is the platform's own convention and the cheapest possible hint that this tap is not
    /// the irreversible one.
    public static let menuItem = "Discard recording…"

    // MARK: - Saying a duration out loud

    /// `43 seconds`, `47 minutes`, `1 hour 5 minutes`.
    ///
    /// Words rather than the `1h 05m` that `CaptureCardText.duration` produces, because this one
    /// goes inside a sentence and is read once, under pressure, rather than scanned in a column of
    /// cards. A clock format is right for a list and wrong in prose.
    ///
    /// **Rounded to the nearest minute, not truncated, and the direction is the point.** Truncating
    /// makes 119 seconds "1 minute", which understates what is about to be destroyed; rounding
    /// makes it "2 minutes", which overstates it by 59 seconds. In front of the only irreversible
    /// button on the screen, overstating the loss is the safe error and understating it is not.
    public static func spokenDuration(seconds: Int) -> String {
        let total = max(0, seconds)
        if total < 60 { return plural(total, "second") }

        // Rounded once, into minutes, and every branch below reads that one number. Working out
        // hours from `total` and minutes from the rounded value would let "1 hour 0 minutes" and
        // "2 hours" disagree about the same instant at the boundary.
        let minutes = Int((Double(total) / 60).rounded())
        if minutes < 60 { return plural(minutes, "minute") }

        let hours = minutes / 60
        let remainder = minutes % 60
        guard remainder > 0 else { return plural(hours, "hour") }
        return "\(plural(hours, "hour")) \(plural(remainder, "minute"))"
    }

    private static func plural(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}
