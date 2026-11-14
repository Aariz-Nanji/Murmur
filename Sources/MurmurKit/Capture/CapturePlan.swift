import Foundation

/// What was decided about a recording *before* the microphone opened: what to call it, and where
/// it belongs.
///
/// This type exists because both of those decisions used to be made at the wrong moment, in two
/// different ways.
///
/// The title was computed twice — once when Record was tapped, once again when Stop was, from a
/// second `Date()` — and only the second one survived, because `AudioRecorderService.start` took
/// a `title` and never used it. A ninety-minute lecture was therefore named for the moment it
/// *ended*: "Lecture — 17 Sep 2025 at 16:00" over a nine o'clock lecture. Deciding once, up
/// front, and carrying the decision is the fix, and it is also what makes naming-before-recording
/// possible at all: there has to be a place for the answer to live between the tap and the sync.
///
/// The filing had no home whatsoever. Recording from inside a folder is a decision made at the
/// moment of the tap, and the capture it applies to does not exist on the server until
/// transcription has finished and the outbox has drained — minutes later, across a process that
/// may well have died in between. A `@State` variable on the screen that started the recording
/// cannot survive that; this can, because it is carried into the queue entry and written to disk
/// with the payload. See `QueuedCapture.filing`.
///
/// `filing` is `CaptureUpdate.Filing` and not `String?` on purpose. Absent and null are different
/// instructions to the server, an `Optional` cannot tell them apart, and the one place a plain
/// optional would have been convenient is the one place it silently unfiles a term of lectures.
public struct CapturePlan: Equatable, Sendable {

    /// What the recording will be called. Never blank — see `named(_:)`.
    public let title: String

    /// Where it will be filed once it exists on the server. `.unchanged` for a recording started
    /// from the library at large, which is the overwhelming majority of them.
    public let filing: CaptureUpdate.Filing

    public init(title: String, filing: CaptureUpdate.Filing = .unchanged) {
        self.title = title
        self.filing = filing
    }

    /// The same plan under a name the user typed.
    ///
    /// Goes through `CaptureUpdate.rename(to:)` rather than trimming here, so that the name a
    /// recording is *born* with is checked by exactly the same code as the name it is later
    /// renamed to. A second implementation of "is this blank?" is a second thing that can drift,
    /// and a whitespace-only title is the case that actually happens — a suggestion selected,
    /// deleted, and a space left behind.
    ///
    /// Throws rather than falling back to the suggestion, so a caller has to decide what to do
    /// about it. Every caller in the app decides the same way — keep the plan as it was — but
    /// making that a decision rather than a default is what stops a blank name reaching the wire.
    public func named(_ newTitle: String) throws -> CapturePlan {
        let update = try CaptureUpdate.rename(to: newTitle)
        // `rename(to:)` only ever returns a non-nil title; the `?? title` is unreachable and
        // exists so that a future change to that type cannot silently produce a blank plan here.
        return CapturePlan(title: update.title ?? title, filing: filing)
    }
}

/// What to call a recording that has not been named yet.
///
/// Its own namespace rather than a method on a screen because it is the one piece of the naming
/// feature that can be tested: the iOS app target is in neither test runner, MurmurKit is in both.
public enum CaptureNaming {

    /// The name a recording gets if the user says nothing — and, when the pre-naming setting is
    /// on, the text the field is pre-filled with.
    ///
    /// **One function for both**, which is the whole point. If the suggestion and the silent
    /// default were computed in two places they would drift, and the drift would only ever be
    /// visible to a user who turned the setting off again and wondered why their lectures had
    /// started being called something else.
    ///
    /// Inside a folder the folder's name leads: "Physics — 17 Sep" is what a person would write,
    /// and it is already most of the way to the name they want, which is what makes it worth
    /// selecting in the field rather than making them start from an empty one. Outside a folder
    /// there is nothing better to say than what the app has always said, so the existing format
    /// is kept exactly — a recording made today must not be named differently from one made last
    /// week for no reason the user can see.
    ///
    /// The folder form deliberately drops the time, and so two lectures in the same folder on the
    /// same day get the same name. That is survivable in the way the library's existing duplicate
    /// names are survivable — the row can be renamed from the library or the detail screen — and
    /// the alternative, "Physics — 17 Sep 2025 at 14:30", is long enough to be truncated in the
    /// row it is meant to identify.
    ///
    /// `locale` and `timeZone` are parameters and not `.current` reads, because a test that
    /// asserts on "17 Sep" is otherwise asserting on whatever the machine running it is set to.
    public static func suggestedTitle(
        folderName: String?,
        at date: Date,
        locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone

        // A folder whose name is nothing but whitespace names the recording nothing at all, so it
        // falls through to the general form rather than producing " — 17 Sep".
        let trimmed = (folderName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return titled("Lecture", at: date, locale: locale, timeZone: timeZone)
        }

        let dayAndMonth = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
            .day().month(.abbreviated)
        return trimmed + " — " + date.formatted(dayAndMonth)
    }

    /// "<kind> — 17 Sep 2025 at 16:00", the format this app has always named an unnamed recording
    /// with.
    ///
    /// Extracted from the function above rather than copied, because a second recording kind now
    /// needs it: a meeting captured on the Mac is not a "Lecture", and writing the date style out
    /// again there would be two opinions about how a Murmur recording is named, drifting the first
    /// time one of them is adjusted. The lecture wording is byte-for-byte what
    /// `LibraryView.defaultTitle()` produced before any of this existed — changing it would rename
    /// nothing already recorded but would put a visible seam through the middle of a user's
    /// library.
    public static func titled(
        _ kind: String,
        at date: Date,
        locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        let style = Date.FormatStyle(
            date: .abbreviated, time: .shortened,
            locale: locale, calendar: calendar, timeZone: timeZone
        )
        return kind + " — " + date.formatted(style)
    }
}
