import Foundation

/// What the Mac library's detail pane says when no lecture is selected.
///
/// Drawn as "Home — detail pane" (`13J-0`) in the Paper file, which is **newer than the design
/// spec and is the authority for this surface** — the spec describes the three panes and does not
/// describe this one at all.
///
/// In MurmurKit rather than in the view for the reason `CaptureCardText` is: the headline has four
/// branches, a count that has to be spelled, and a singular, and all of that inside a SwiftUI
/// `body` is logic no runner compiles. Pure functions over `[CaptureSummary]` instead, which the
/// harness reaches.
///
/// Nothing here reads the clock or the list from anywhere — `now` and the captures are parameters,
/// which is what makes a sentence about today testable on any day.
public enum HomePaneText {

    // MARK: - The date eyebrow

    /// `SATURDAY · 17 OCTOBER`, in tracked small caps above the headline.
    ///
    /// Two templates and not one format string. `setLocalizedDateFormatFromTemplate` asks the
    /// locale which order the fields go in and which separator it uses; `"EEEE"` and `"d MMMM"`
    /// hardcode neither. The weekday and the date are formatted separately because the drawn
    /// separator is a middle dot, which no locale's combined pattern produces.
    ///
    /// Upper case is applied on top of whatever the locale produced, so it is a no-op in scripts
    /// that have no case.
    public static func eyebrow(
        for now: Date,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        func formatted(_ template: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            // From `calendar` and not from the formatter's default, which is the system's. Both
            // formatters here would default to the same zone, so they could not disagree with each
            // other; the risk is the whole eyebrow disagreeing with `calendar`. A caller that
            // hands in a pinned or non-system calendar means that calendar's today, and without
            // this line a late-evening instant names the system's day instead.
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            return formatter.string(from: now)
        }
        return "\(formatted("EEEE")) · \(formatted("dMMMM"))".uppercased(with: locale)
    }

    // MARK: - Which captures go in which group

    /// Whether the server is still working on this one.
    ///
    /// Asks `CaptureBadge` rather than matching status strings. "The server is still working on
    /// this" already has exactly one definition in this codebase, and a second list of strings
    /// here would drift the first time a status was added — the pane would keep a lecture in
    /// "Recent" while its row said "Transcribing".
    public static func isWorking(_ capture: CaptureSummary) -> Bool {
        CaptureBadge.of(capture)?.mark == .working
    }

    /// The "Still working" group, in the order the server sent them.
    public static func working(_ captures: [CaptureSummary]) -> [CaptureSummary] {
        captures.filter(isWorking)
    }

    /// The "Recent" group: everything else, at most `limit` of them.
    ///
    /// **Not re-sorted.** `listCaptures` returns newest first and the server does the ordering;
    /// two sources of truth about order eventually disagree, and the one the reader sees should be
    /// the one the server paginates by.
    public static func recent(
        _ captures: [CaptureSummary], limit: Int = 3
    ) -> [CaptureSummary] {
        Array(captures.filter { !isWorking($0) }.prefix(max(0, limit)))
    }

    // MARK: - The headline and the line under it

    /// The large line at the top of the pane, or nil when there is nothing true to say.
    ///
    /// Four cases, and the empty one is not a rounding of the others: "Everything is written up."
    /// over an empty library is a claim about nothing, and the reader's actual question is where
    /// lectures come from.
    ///
    /// **Nil in, nil out.** `captures` is nil while the lecture list is loading, has failed, or
    /// this Mac is not connected — the states in which nobody knows what is in the library. Saying
    /// "No lectures yet." then would call an offline library empty, while the list pane beside it
    /// correctly says it cannot reach Murmur. The pane draws no headline instead, and leaves the
    /// explaining to the list, which already names the reason and offers Retry.
    public static func headline(_ captures: [CaptureSummary]?) -> String? {
        guard let captures else { return nil }
        if captures.isEmpty { return "No lectures yet." }
        let count = working(captures).count
        switch count {
        case 0: return "Everything is written up."
        case 1: return "One lecture is still being written up."
        default: return "\(spelled(count)) lectures are still being written up."
        }
    }

    /// The muted line under the headline.
    ///
    /// The artboard's "Everything else from this week is ready to read." loses its clause: nothing
    /// in this window is week-scoped — `listCaptures` returns a page of a folder, not a week — and
    /// a sentence that asserts a filter the data does not have is worse than a shorter one.
    ///
    /// Nil for a list that has not arrived, for the reason `headline` gives.
    public static func subhead(_ captures: [CaptureSummary]?) -> String? {
        guard let captures else { return nil }
        if captures.isEmpty {
            return "Record one on this Mac or on your phone and it will show up here."
        }
        return working(captures).isEmpty
            ? "Pick a lecture on the left to read it."
            : "Everything else is ready to read."
    }

    /// `Two`, up to nine; the digits after that.
    ///
    /// Words read as a sentence and digits read as a dashboard, which is why small counts are
    /// spelled — but "Seventeen lectures" is a word nobody scans, so the switch happens where
    /// English stops being short about it.
    private static func spelled(_ count: Int) -> String {
        switch count {
        case 2: return "Two"
        case 3: return "Three"
        case 4: return "Four"
        case 5: return "Five"
        case 6: return "Six"
        case 7: return "Seven"
        case 8: return "Eight"
        case 9: return "Nine"
        default: return String(count)
        }
    }

    // MARK: - A row in the "Still working" group

    /// `MATH 2010 · Transcribing` — the muted line under a working lecture's title.
    ///
    /// The artboard wrote `MATH 2010 · Transcribing on this Mac`. There is no source field on a
    /// `CaptureSummary`, so the clause is dropped for the same reason `RECORDED ON THIS MAC` is
    /// dropped from the note header — and the words come from `CaptureBadge` so this pane and the
    /// list cannot describe the same lecture differently.
    ///
    /// Total, including for a capture `isWorking` would reject: a function that is only defined on
    /// the inputs its one caller passes today is a crash waiting for a new status.
    public static func workingLine(
        for capture: CaptureSummary, folderName: String?
    ) -> String {
        let status = CaptureBadge.of(capture)?.label ?? capture.status
        guard let folderName, !folderName.isEmpty else { return status }
        return "\(folderName) · \(status)"
    }

    /// The line at the foot of the pane, above nothing.
    ///
    /// Static copy and deliberately so: it is the one place in the Mac app that says how a
    /// recording starts, and it is true of this build — the offer is the only way a class begins
    /// recording, and dictation is on the hotkey. Kept verbatim from the artboard.
    public static let footer =
        "Murmur offers to record when it hears a class start on this Mac. "
        + "Dictation is always on the hotkey."
}
