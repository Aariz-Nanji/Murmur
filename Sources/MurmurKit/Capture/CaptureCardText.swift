import Foundation

/// The words a library card puts on screen, worked out once for both card sizes.
///
/// The redesigned library draws the same recording two ways — one full-width card for the newest,
/// small tinted cards for the rest — and both have to say the same things about it. Left in the
/// views that would be two copies of "what does `status == \"generating\"` mean", and the copies
/// would drift the first time a status was added: one card would learn the new word and the other
/// would keep saying nothing about it. The bug that produces is silent, because both cards still
/// render perfectly.
///
/// It is here rather than in the app for a second reason: none of it can be tested there. The
/// iOS target is not in `Package.swift` — neither `swift test` nor the bundled harness compiles a
/// line of it — so a `private var statusNote` inside a SwiftUI view is, by construction, untested
/// code. Moved across the boundary it is ordinary pure functions over a `CaptureSummary`.
public enum CaptureCardText {

    // MARK: - The date stamp above the title

    /// How much of the date a card has room for.
    public enum StampStyle: Equatable, Sendable {
        /// The full-width card: the day *and* the time, because the newest recording is usually
        /// today's and "TODAY" on its own would be the least informative thing on the screen.
        case full
        /// A grid card: the day alone. There is one line of room and the date is what
        /// distinguishes two cards side by side; the minute it started is not.
        case compact
    }

    /// The line above a card's title — `TODAY · 09:15`, `YESTERDAY`, `16 SEP`, `16 SEP 2025`.
    ///
    /// `now` is a parameter rather than `Date()` read inside, and that is the only reason this is
    /// testable at all: "is this today?" is a question about the clock, and a function that reads
    /// the clock itself can only be tested on the day it was written.
    ///
    /// `calendar` and `locale` likewise. Month order and the abbreviation both move with the
    /// locale — `16 SEP` is `SEP 16` in en_US and `9月16日` in ja — so hardcoding a format string
    /// would be an English-only screen dressed up as a neutral one. Uppercasing is applied on top
    /// of whatever the locale produced, which is a no-op in scripts that have no case.
    public static func stamp(
        for date: Date,
        now: Date,
        style: StampStyle,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let day = relativeDay(for: date, now: now, calendar: calendar)

        switch style {
        case .compact:
            return day ?? absoluteDay(for: date, now: now, calendar: calendar, locale: locale)
        case .full:
            // The time is only worth the room when the day is one word. Against `16 SEP` it adds
            // a minute nobody is looking for; against `TODAY` it is the whole of what separates
            // this morning's lecture from this afternoon's.
            guard let day else {
                return absoluteDay(for: date, now: now, calendar: calendar, locale: locale)
            }
            return "\(day) · \(time(for: date, calendar: calendar, locale: locale))"
        }
    }

    /// `TODAY` or `YESTERDAY`, or nil for anything older.
    ///
    /// Stops at yesterday deliberately. "2 DAYS AGO" and the rest are harder to scan than a date —
    /// the user is looking for a particular lecture, and by Wednesday they think of Monday's as
    /// Monday's rather than as two days ago.
    private static func relativeDay(for date: Date, now: Date, calendar: Calendar) -> String? {
        if calendar.isDate(date, inSameDayAs: now) { return "TODAY" }
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now) else { return nil }
        return calendar.isDate(date, inSameDayAs: yesterday) ? "YESTERDAY" : nil
    }

    /// `16 SEP`, or `16 SEP 2025` once the year stops being obvious.
    ///
    /// The year appears only when the recording is from a different calendar year than `now`, not
    /// when it is more than twelve months old: in January, a lecture from last December is three
    /// weeks ago and still wants its year said, because "16 DEC" in a library that also holds this
    /// December's is ambiguous in exactly the way a date is supposed to resolve.
    private static func absoluteDay(
        for date: Date, now: Date, calendar: Calendar, locale: Locale
    ) -> String {
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        // A template, not a format string. `setLocalizedDateFormatFromTemplate` asks the locale
        // which order these fields go in and which separator it uses; `"d MMM"` would hardcode the
        // British one and print `16 Sep` at American users for ever.
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "dMMM" : "dMMMy")
        return formatter.string(from: date).uppercased(with: locale)
    }

    /// `09:15`, in the same time zone the day was decided in.
    ///
    /// The time zone comes from `calendar` and not from `DateFormatter`'s default, which is the
    /// system's. In production those are the same object and it makes no difference; the moment
    /// they are not — a test pinning UTC, or anything that ever hands this a fixed calendar — the
    /// two halves of `TODAY · 09:15` get computed against different clocks, and the stamp says
    /// "TODAY" beside a time four hours out. Caught by `testTodayOnTheFullCardCarriesTheTime`,
    /// which is the whole reason the calendar is a parameter.
    private static func time(for date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: date)
    }

    // MARK: - The footer under the title

    /// `52 min` — how long the recording is.
    ///
    /// Seconds below a minute, whole minutes below an hour, `1h 05m` above. Rounding a
    /// forty-second voice memo to "1 min" would make every short recording look identical, and an
    /// eighty-minute lecture reported as "80 min" is a number the reader has to divide.
    public static func duration(seconds: Int) -> String {
        // Guarded rather than trusted. A server that ever sends a negative duration would
        // otherwise print `-3s`, and `-1h -30m` once the format string got hold of it.
        let total = max(0, seconds)
        if total < 60 { return "\(total)s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) min" }
        return String(format: "%dh %02dm", minutes / 60, minutes % 60)
    }

    /// `52 min · Physics`, or `52 min` when there is nothing useful to add.
    ///
    /// `folderName` is nil in two different situations that want the same answer: the recording is
    /// unfiled, and the library is already showing one folder's worth. Repeating "Physics" on
    /// every card in the Physics view says nothing, and the caller is the only thing that knows
    /// which case it is in — so the decision stays there and this only has to render.
    public static func footer(seconds: Int, folderName: String?) -> String {
        guard let folderName, !folderName.isEmpty else { return duration(seconds: seconds) }
        return "\(duration(seconds: seconds)) · \(folderName)"
    }

    /// The one line under a lecture title in the Mac library's list.
    ///
    /// **`noteSummary` first, because it arrived with the list.** It is the opening of the newest
    /// note's summary, clipped server-side, and one `listCaptures` fills every row with it. The
    /// other route to the same sentence is `NoteSections.summary` through `fetchCapture(id:)` —
    /// one call per row, nine round trips and nine transcripts to draw nine lines of text.
    ///
    /// **Nil is not a blank line.** Nil covers every "nothing to say" case the server has: a
    /// lecture recorded four minutes ago, a note whose template wrote no summary, a generation
    /// that failed. All three fall back to the words the badge already produces, so the row says
    /// *Making notes…* or *Transcript only* rather than leaving a gap where a sentence is about to
    /// appear. That also means a failure leads, because `CaptureBadge.of` puts it first — which is
    /// correct: after a failed regeneration the failure is the only thing that changed.
    ///
    /// The last resort is the raw `status`. The server owns that vocabulary and a word this build
    /// has never seen must not render as an empty row; see `CaptureBadge.of`'s `default` arm,
    /// which answers nil for an unknown status with no notes.
    ///
    /// Here rather than in the row for the reason this whole type is here: the iOS target is in no
    /// test runner and `MurmurCore`'s views are not harness-compiled, so this is the only place a
    /// test can reach it — and it is what stops the phone and the Mac from disagreeing about what
    /// a row with no summary says.
    public static func subtitle(for capture: CaptureSummary) -> String {
        if let summary = capture.noteSummary, !summary.isEmpty { return summary }
        return CaptureBadge.of(capture)?.label ?? capture.status
    }

    /// The tracked small-caps line above a note's 42pt title: `MATH 2010 · TODAY · 1H 32M`.
    ///
    /// **No source clause.** The artboard drew `RECORDED ON THIS MAC` as a fourth component and
    /// there is no field behind it: `CaptureDetail` carries `type`, and `CaptureSource` lives on
    /// the upload payload, not on anything the detail endpoint returns. Inventing it would be a
    /// guess presented as a fact about where a recording came from.
    ///
    /// `stamp` is passed in rather than computed, because computing it needs `now` and this
    /// function has no business reading the clock — `stamp(for:now:style:)` takes `now` for the
    /// same reason.
    ///
    /// The separator travels with the folder name, so an unfiled lecture reads `TODAY · 1H 32M`
    /// and not `· TODAY · 1H 32M`. `locale` because the case mapping is `uppercased(with:)`, which
    /// applies that locale's rules (Turkish `i` → `İ`); plain `uppercased()` takes no locale. Either
    /// is a no-op in scripts with no case.
    public static func eyebrow(
        folderName: String?,
        stamp: String,
        durationSeconds: Int,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        var parts: [String] = []
        if let folderName, !folderName.isEmpty { parts.append(folderName) }
        parts.append(stamp)
        parts.append(duration(seconds: durationSeconds))
        return parts.joined(separator: " · ").uppercased(with: locale)
    }

    // MARK: - Where an outline item begins

    /// `04:10` — where in the recording an outline item begins.
    ///
    /// Zero-padded minutes so a column of these lines up in the outline's marker lane; tabular
    /// figures do the rest. Past an hour it grows a field rather than reporting `91:05`, which is
    /// a number the reader has to divide — the same argument `duration(seconds:)` makes about
    /// `80 min`.
    ///
    /// Guarded, for `duration(seconds:)`'s reason: `OutlineItem.startMs` is optional and
    /// server-supplied, and a negative value would otherwise print `-1:-10`.
    public static func timestamp(ms: Int) -> String {
        let total = max(0, ms) / 1000
        let minutes = total / 60
        let seconds = total % 60
        if minutes < 60 { return String(format: "%02d:%02d", minutes, seconds) }
        return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, seconds)
    }

}

/// The pill on a card: what is happening to this recording, in two or three words.
///
/// One value carrying both the words and which of four marks goes beside them, rather than a
/// string and a separate "is this bad?" flag. The pair is decided by one `switch` here, so a card
/// cannot end up drawing a tick beside "Did not finish" — which is precisely what two independent
/// computed properties on a view eventually do.
public struct CaptureBadge: Equatable, Sendable {

    /// What to draw beside the words. Named for the meaning, not the glyph: `done` is a tick
    /// today and the view is free to change that without this type learning about it.
    public enum Mark: Equatable, Sendable {
        /// Finished, and there is something to read.
        case done
        /// The server is still working. The view spins this one.
        case working
        /// Something needs a person — a failed generation, or a queue that cannot move.
        case attention
        /// True, finished, and not an achievement. No glyph.
        case plain
    }

    public let mark: Mark
    public let label: String

    public init(mark: Mark, label: String) {
        self.mark = mark
        self.label = label
    }

    /// What this capture's pill says, or nil when there is nothing worth a pill.
    ///
    /// The order of the checks is the design, and two of them were bugs once:
    ///
    /// 1. `noteFailure` goes first. A regeneration that failed leaves the capture back at `ready`
    ///    with its old notes intact, so every status-derived label says exactly what it said
    ///    before the button was pressed — the failure is the only thing that changed, so it is the
    ///    thing the card leads with.
    /// 2. `queueNote` goes ahead of the status, because "Making notes…" is true and useless when
    ///    the server has no API key: it is what the row said for a whole session while every nudge
    ///    was being refused, and it is what made the problem take a debugging session to find.
    /// 3. The status is matched positively, with `default` saying the same as `ready`. The server
    ///    owns this vocabulary; a value this build has never seen is not an error and must not
    ///    render as one.
    public static func of(_ capture: CaptureSummary, queueNote: String? = nil) -> CaptureBadge? {
        if let failure = capture.noteFailure, !failure.isEmpty {
            return CaptureBadge(
                mark: .attention,
                label: capture.hasNotes ? "New version failed" : "Notes did not generate"
            )
        }
        if capture.status == "generating", let queueNote {
            return CaptureBadge(mark: .attention, label: queueNote)
        }

        switch capture.status {
        case "generating":
            // With notes already present this is a regeneration, and saying so matters — the
            // existing notes are not about to vanish, a second version is on its way.
            return CaptureBadge(
                mark: .working, label: capture.hasNotes ? "New version coming" : "Making notes…"
            )
        case "transcribing":
            return CaptureBadge(mark: .working, label: "Transcribing")
        case "syncing":
            return CaptureBadge(mark: .working, label: "Syncing")
        case "transcript_only":
            // Notes that exist beat the status: `transcript_only` with notes is a capture whose
            // notes were made and whose status never caught up, and "Transcript only" over a
            // readable set of notes is a card telling the user not to tap it.
            return capture.hasNotes
                ? CaptureBadge(mark: .done, label: "Notes ready")
                : CaptureBadge(mark: .plain, label: "Transcript only")
        case "failed":
            return CaptureBadge(mark: .attention, label: "Did not finish")
        default:
            return capture.hasNotes ? CaptureBadge(mark: .done, label: "Notes ready") : nil
        }
    }
}
