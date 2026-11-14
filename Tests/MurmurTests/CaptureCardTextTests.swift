import XCTest
@testable import MurmurKit

/// What a library card says about a recording.
///
/// These exist because the redesigned library draws every recording twice over — one full-width
/// card for the newest, small tinted cards for the rest — and the wording has to be the same
/// answer arrived at once. While this logic lived inside the SwiftUI row it could not be tested
/// at all: the iOS target is not in `Package.swift`, so neither `swift test` nor the bundled
/// harness compiles a line of it, and every branch below was unverified code that looked verified.
///
/// Everything here pins a *fixed* clock, calendar and locale. That is not tidiness — `stamp`
/// answers "is this today?", which is a question about the clock, and a test that used the real
/// one would pass on the day it was written and start failing at midnight, in a time zone
/// somebody else lives in, on the first of January.
final class CaptureCardTextTests: XCTestCase {

    // MARK: - The date stamp

    /// The full-width card names the day *and* the time when the day is one word, because the
    /// newest recording is usually today's and "TODAY" alone would be the least informative thing
    /// on the screen.
    func testTodayOnTheFullCardCarriesTheTime() {
        let stamp = CaptureCardText.stamp(
            for: Self.at(2026, 9, 17, 9, 15), now: Self.at(2026, 9, 17, 18, 0),
            style: .full, calendar: Self.calendar, locale: Self.locale
        )

        XCTAssertEqual(stamp, "TODAY · 09:15")
    }

    /// The grid card has one line of room and the date is what tells two cards apart. The minute
    /// a lecture started is not, so it is the half that goes.
    func testTodayOnAGridCardIsJustTheDay() {
        let stamp = CaptureCardText.stamp(
            for: Self.at(2026, 9, 17, 9, 15), now: Self.at(2026, 9, 17, 18, 0),
            style: .compact, calendar: Self.calendar, locale: Self.locale
        )

        XCTAssertEqual(stamp, "TODAY")
    }

    /// "Today" is about the calendar day, not about twenty-four hours having passed. A lecture at
    /// 09:15 read at 23:59 is still today's; the same gap across midnight is not.
    ///
    /// The discriminating pair: `isDate(_:inSameDayAs:)` passes both of these, and a
    /// `now.timeIntervalSince(date) < 86_400` written instead would pass the first and call the
    /// second "TODAY" as well.
    func testTodayIsACalendarDayAndNotADurationSinceTheRecording() {
        let sameDay = CaptureCardText.stamp(
            for: Self.at(2026, 9, 17, 9, 15), now: Self.at(2026, 9, 17, 23, 59),
            style: .compact, calendar: Self.calendar, locale: Self.locale
        )
        let acrossMidnight = CaptureCardText.stamp(
            for: Self.at(2026, 9, 17, 23, 30), now: Self.at(2026, 9, 18, 0, 10),
            style: .compact, calendar: Self.calendar, locale: Self.locale
        )

        XCTAssertEqual(sameDay, "TODAY")
        XCTAssertEqual(acrossMidnight, "YESTERDAY", "forty minutes ago, and not today")
    }

    /// Yesterday is the last day that gets a word. "2 DAYS AGO" and the rest are harder to scan
    /// than a date — by Wednesday the user thinks of Monday's lecture as Monday's.
    func testTheDayBeforeYesterdayIsADate() {
        let stamp = CaptureCardText.stamp(
            for: Self.at(2026, 9, 15, 14, 0), now: Self.at(2026, 9, 17, 18, 0),
            style: .compact, calendar: Self.calendar, locale: Self.locale
        )

        XCTAssertEqual(stamp, "15 SEP")
    }

    /// A date carries no time even on the full card. Against `16 SEP` the minute is noise; it
    /// earns its room only against a day named in one word.
    func testAnOlderRecordingGetsNoTimeOnEitherCard() {
        let full = CaptureCardText.stamp(
            for: Self.at(2026, 9, 15, 14, 0), now: Self.at(2026, 9, 17, 18, 0),
            style: .full, calendar: Self.calendar, locale: Self.locale
        )

        XCTAssertEqual(full, "15 SEP")
    }

    /// The year appears once it stops being obvious — and "obvious" is the calendar year, not
    /// twelve months. Read in January, last December's lecture is three weeks old and still needs
    /// its year, because a library that also holds this December's makes "16 DEC" ambiguous in
    /// exactly the way a date is supposed to resolve.
    ///
    /// The discriminating pair: an age test (`now - date > 365 days`) passes the first assertion
    /// and fails the second, which is the case that actually bites.
    func testTheYearAppearsAcrossACalendarBoundaryRatherThanAfterTwelveMonths() {
        let longAgo = CaptureCardText.stamp(
            for: Self.at(2024, 3, 4, 10, 0), now: Self.at(2026, 9, 17, 18, 0),
            style: .compact, calendar: Self.calendar, locale: Self.locale
        )
        let threeWeeksAgoButLastYear = CaptureCardText.stamp(
            for: Self.at(2025, 12, 16, 10, 0), now: Self.at(2026, 1, 6, 18, 0),
            style: .compact, calendar: Self.calendar, locale: Self.locale
        )
        let elevenMonthsAgoSameYear = CaptureCardText.stamp(
            for: Self.at(2026, 1, 6, 10, 0), now: Self.at(2026, 12, 2, 18, 0),
            style: .compact, calendar: Self.calendar, locale: Self.locale
        )

        XCTAssertEqual(longAgo, "4 MAR 2024")
        XCTAssertEqual(threeWeeksAgoButLastYear, "16 DEC 2025")
        XCTAssertEqual(elevenMonthsAgoSameYear, "6 JAN", "same year, so the year says nothing")
    }

    /// The field order follows the locale rather than a hardcoded format string. `16 SEP` is
    /// `SEP 16` in en_US, and a screen that printed the British order at American users would be
    /// an English-only screen dressed up as a neutral one.
    ///
    /// Asserted on the *order* rather than on the exact abbreviation, because ICU has changed
    /// "Sep" to "Sept" in en_GB once already and that is not the property being defended.
    func testTheDateFollowsTheLocalesFieldOrder() {
        let british = CaptureCardText.stamp(
            for: Self.at(2026, 9, 15, 14, 0), now: Self.at(2026, 9, 17, 18, 0),
            style: .compact, calendar: Self.calendar, locale: Locale(identifier: "en_GB")
        )
        let american = CaptureCardText.stamp(
            for: Self.at(2026, 9, 15, 14, 0), now: Self.at(2026, 9, 17, 18, 0),
            style: .compact, calendar: Self.calendar, locale: Locale(identifier: "en_US")
        )

        XCTAssertTrue(british.hasPrefix("15"), "en_GB puts the day first, got \(british)")
        XCTAssertTrue(american.hasPrefix("SEP"), "en_US puts the month first, got \(american)")
        XCTAssertEqual(british.uppercased(), british, "the stamp is set in capitals")
    }

    // MARK: - Duration

    /// Seconds below a minute, whole minutes below an hour, `1h 05m` above.
    ///
    /// The boundaries are the point. Rounding to minutes everywhere makes every short voice memo
    /// read "1 min"; leaving minutes on above an hour reports a lecture as "80 min", which is a
    /// number the reader has to divide.
    func testDurationChangesUnitAtTheRightBoundaries() {
        XCTAssertEqual(CaptureCardText.duration(seconds: 0), "0s")
        XCTAssertEqual(CaptureCardText.duration(seconds: 40), "40s")
        XCTAssertEqual(CaptureCardText.duration(seconds: 59), "59s")
        XCTAssertEqual(CaptureCardText.duration(seconds: 60), "1 min")
        XCTAssertEqual(CaptureCardText.duration(seconds: 119), "1 min", "truncates, never rounds up")
        XCTAssertEqual(CaptureCardText.duration(seconds: 3_120), "52 min")
        XCTAssertEqual(CaptureCardText.duration(seconds: 3_599), "59 min")
        XCTAssertEqual(CaptureCardText.duration(seconds: 3_600), "1h 00m")
        XCTAssertEqual(CaptureCardText.duration(seconds: 3_900), "1h 05m", "zero-padded")
        XCTAssertEqual(CaptureCardText.duration(seconds: 7_380), "2h 03m")
    }

    /// A negative duration is clamped rather than formatted. Nothing should ever send one, and if
    /// something does the card says `0s` instead of `-1h -30m`, which is what the format string
    /// produces if it is handed the number.
    func testANegativeDurationIsClampedRatherThanPrinted() {
        XCTAssertEqual(CaptureCardText.duration(seconds: -90), "0s")
    }

    // MARK: - The footer

    /// The folder rides after the duration when there is one to name.
    func testTheFooterNamesTheFolderWhenThereIsOne() {
        XCTAssertEqual(
            CaptureCardText.footer(seconds: 3_120, folderName: "Physics"), "52 min · Physics"
        )
    }

    /// Nil folder and empty-string folder are the same answer, and the empty string is the one
    /// that matters: the server permits a folder name to be whitespace-trimmed to nothing, and
    /// `"52 min · "` is a card with a trailing separator pointing at nothing.
    func testTheFooterIsJustTheDurationWhenThereIsNoFolderToName() {
        XCTAssertEqual(CaptureCardText.footer(seconds: 1_260, folderName: nil), "21 min")
        XCTAssertEqual(CaptureCardText.footer(seconds: 1_260, folderName: ""), "21 min")
    }

    // MARK: - The status pill

    /// Finished notes get the tick.
    func testReadyWithNotesIsTheDoneMark() {
        XCTAssertEqual(
            CaptureBadge.of(summary(status: "ready", hasNotes: true)),
            CaptureBadge(mark: .done, label: "Notes ready")
        )
    }

    /// Nothing to say gets no pill at all, rather than a pill saying "Ready". The card already
    /// shows a title and a date; a badge that is true of most of the library is decoration.
    func testReadyWithoutNotesGetsNoPill() {
        XCTAssertNil(CaptureBadge.of(summary(status: "ready", hasNotes: false)))
    }

    /// Work in progress spins.
    func testGeneratingIsTheWorkingMark() {
        XCTAssertEqual(
            CaptureBadge.of(summary(status: "generating", hasNotes: false)),
            CaptureBadge(mark: .working, label: "Making notes…")
        )
    }

    /// A regeneration says so. The existing notes are not about to vanish and the card must not
    /// imply that they are — which is what "Making notes…" over a capture that already has notes
    /// reads as.
    func testRegeneratingSaysASecondVersionIsComing() {
        XCTAssertEqual(
            CaptureBadge.of(summary(status: "generating", hasNotes: true)),
            CaptureBadge(mark: .working, label: "New version coming")
        )
    }

    /// A failure outranks the status, and this is the case it was written for: a regeneration
    /// that failed leaves the capture back at `ready` with its old notes intact, so every
    /// status-derived label says exactly what it said before the button was pressed. The failure
    /// is the only thing that changed, so it is the thing the card leads with.
    ///
    /// The discriminating pair: a `switch` on `status` with the failure checked afterwards
    /// returns `Notes ready` here and `attention` never appears.
    func testAFailedRegenerationOutranksAReadyStatus() {
        let capture = summary(status: "ready", hasNotes: true, noteFailure: "The model refused.")

        XCTAssertEqual(
            CaptureBadge.of(capture), CaptureBadge(mark: .attention, label: "New version failed")
        )
    }

    /// The same failure on a capture that never had notes is a different sentence, because a
    /// different thing is true of it: there is nothing to read rather than an older version to
    /// fall back on.
    func testAFirstFailureSaysTheNotesNeverGenerated() {
        let capture = summary(status: "ready", hasNotes: false, noteFailure: "No API key.")

        XCTAssertEqual(
            CaptureBadge.of(capture),
            CaptureBadge(mark: .attention, label: "Notes did not generate")
        )
    }

    /// A queue-wide blockage outranks "Making notes…", which is true and useless when the server
    /// has no key — it is what the row said for a whole session while every nudge was refused,
    /// and it is what made that problem take a debugging session to find.
    func testAQueueBlockageOutranksTheGeneratingLabel() {
        let capture = summary(status: "generating", hasNotes: false)

        XCTAssertEqual(
            CaptureBadge.of(capture, queueNote: "Notes are paused — no API key"),
            CaptureBadge(mark: .attention, label: "Notes are paused — no API key")
        )
    }

    /// …but only for a capture that is actually waiting on the queue. A `ready` capture is not
    /// waiting for anything, so a missing API key is not its problem, and putting the line on its
    /// card would make the whole library look broken over one lecture that cannot generate.
    ///
    /// This is the discriminating half of the test above: an implementation that applied
    /// `queueNote` unconditionally passes that one and fails this one.
    func testAQueueBlockageIsSilentOnACaptureThatIsNotWaitingOnTheQueue() {
        let ready = summary(status: "ready", hasNotes: true)

        XCTAssertEqual(
            CaptureBadge.of(ready, queueNote: "Notes are paused — no API key"),
            CaptureBadge(mark: .done, label: "Notes ready"),
            "a finished capture is not waiting on the note queue"
        )
    }

    /// A capture whose notes were made but whose status never caught up reads as ready, not as
    /// "Transcript only" — which over a readable set of notes is a card telling the user not to
    /// tap it.
    func testTranscriptOnlyWithNotesReadsAsReady() {
        XCTAssertEqual(
            CaptureBadge.of(summary(status: "transcript_only", hasNotes: true)),
            CaptureBadge(mark: .done, label: "Notes ready")
        )
        XCTAssertEqual(
            CaptureBadge.of(summary(status: "transcript_only", hasNotes: false)),
            CaptureBadge(mark: .plain, label: "Transcript only")
        )
    }

    func testFailedIsTheAttentionMark() {
        XCTAssertEqual(
            CaptureBadge.of(summary(status: "failed", hasNotes: false)),
            CaptureBadge(mark: .attention, label: "Did not finish")
        )
    }

    /// **The one that keeps an old build usable.** The server owns this vocabulary and will add
    /// to it; a status this build has never heard of is not an error and must not render as one.
    /// The card falls back to what it knows for certain — whether there are notes — and stays
    /// perfectly tappable.
    func testAnUnknownStatusIsNotAnError() {
        XCTAssertNil(CaptureBadge.of(summary(status: "reticulating_splines", hasNotes: false)))
        XCTAssertEqual(
            CaptureBadge.of(summary(status: "reticulating_splines", hasNotes: true)),
            CaptureBadge(mark: .done, label: "Notes ready"),
            "an unknown status must not take away notes the capture demonstrably has"
        )
    }

    /// An empty failure string is not a failure. The server derives `noteFailure` from a closed
    /// set of sentences, but an empty string decodes as non-nil, and `if let` alone would put a
    /// blank attention pill on the card — a mark with nothing beside it, which reads as a bug.
    func testAnEmptyFailureStringIsNotTreatedAsAFailure() {
        XCTAssertEqual(
            CaptureBadge.of(summary(status: "ready", hasNotes: true, noteFailure: "")),
            CaptureBadge(mark: .done, label: "Notes ready")
        )
    }

    /// Every pill this type can produce has words in it. A mark drawn beside an empty label is a
    /// tick floating in a capsule, and the check is cheap enough to run over the whole vocabulary
    /// rather than trusting each branch to have been written with a string in it.
    func testNoBadgeIsEverBlank() {
        let statuses = [
            "ready", "generating", "transcribing", "syncing", "transcript_only", "failed",
            "something_new",
        ]
        for status in statuses {
            for hasNotes in [true, false] {
                for failure in [nil, "The model refused."] as [String?] {
                    let capture = summary(status: status, hasNotes: hasNotes, noteFailure: failure)
                    guard let badge = CaptureBadge.of(capture, queueNote: nil) else { continue }
                    XCTAssertFalse(
                        badge.label.isEmpty,
                        "\(status)/notes=\(hasNotes)/failure=\(failure ?? "nil") produced a blank pill"
                    )
                }
            }
        }
    }

    // MARK: - Fixtures

    // MARK: - The line under a lecture title

    private static func capture(
        status: String, hasNotes: Bool, noteSummary: String? = nil, noteFailure: String? = nil
    ) -> CaptureSummary {
        CaptureSummary(
            id: "cap_1", type: .lecture, title: "Radians and the unit circle",
            startedAt: at(2026, 10, 17, 9, 5), durationSeconds: 5520,
            status: status, hasNotes: hasNotes, noteFailure: noteFailure,
            noteSummary: noteSummary, folderId: "f_math"
        )
    }

    /// The common case once a note exists: the note's own opening line, which arrived with the
    /// list and cost no second call.
    func testTheSummaryIsTheSubtitleWhenThereIsOne() {
        let subtitle = CaptureCardText.subtitle(for: Self.capture(
            status: "ready", hasNotes: true,
            noteSummary: "Arc length, the radian definition, and why 2π shows up everywhere."
        ))

        XCTAssertEqual(
            subtitle, "Arc length, the radian definition, and why 2π shows up everywhere."
        )
    }

    /// The common case for a lecture that finished a minute ago, and the line most rows draw
    /// first. **Nil is not a blank line** — a gap where a sentence is going to appear says
    /// nothing, where "Making notes…" says exactly what is happening.
    func testNoSummaryFallsBackToTheStatusWording() {
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(status: "generating", hasNotes: false)),
            "Making notes…"
        )
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(status: "transcribing", hasNotes: false)),
            "Transcribing"
        )
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(status: "transcript_only", hasNotes: false)),
            "Transcript only"
        )
    }

    /// A failed generation leads, because it is the only thing that changed. The row must not
    /// claim the capture is fine just because its status went back to `ready`.
    func testAFailureBeatsTheStatusInTheSubtitle() {
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(
                status: "ready", hasNotes: true,
                noteFailure: "Note generation did not succeed after several attempts."
            )),
            "New version failed"
        )
    }

    /// The server owns the status vocabulary. A word this build has never seen is shown verbatim
    /// rather than swallowed — a row with no sentence and no words is the one outcome that tells
    /// the reader nothing at all.
    func testAnUnrecognisedStatusWithNothingElseIsShownVerbatim() {
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(status: "archiving", hasNotes: false)),
            "archiving"
        )
    }

    /// Defensive, and cheap. The server promises nil rather than `""`, and if it ever breaks that
    /// promise the row must still say something.
    func testAnEmptySummaryIsTreatedAsNoSummary() {
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(
                status: "generating", hasNotes: false, noteSummary: ""
            )),
            "Making notes…"
        )
    }

    // MARK: - The line above a note title

    /// Folder, stamp, duration, upper case — and **no source clause**. The artboard drew
    /// `RECORDED ON THIS MAC`; `CaptureDetail` has `type` and no `source`, so the clause is
    /// dropped rather than guessed at. This test is where that stays dropped.
    func testTheEyebrowNamesTheFolderTheDayAndTheLength() {
        let eyebrow = CaptureCardText.eyebrow(
            folderName: "MATH 2010", stamp: "TODAY", durationSeconds: 5520, locale: Self.locale
        )

        XCTAssertEqual(eyebrow, "MATH 2010 · TODAY · 1H 32M")
    }

    /// Unfiled: the separator goes with the folder rather than leaving a leading `· `.
    func testTheEyebrowOfAnUnfiledLectureStartsAtTheDay() {
        XCTAssertEqual(
            CaptureCardText.eyebrow(
                folderName: nil, stamp: "16 SEP", durationSeconds: 3120, locale: Self.locale
            ),
            "16 SEP · 52 MIN"
        )
        // An empty name is the same situation as no name, and a server that sends one must not
        // produce a dangling separator.
        XCTAssertEqual(
            CaptureCardText.eyebrow(
                folderName: "", stamp: "16 SEP", durationSeconds: 3120, locale: Self.locale
            ),
            "16 SEP · 52 MIN"
        )
    }

    /// Fixed so the tests are about the words rather than about the clock. UTC because a calendar
    /// day is what `stamp` is deciding, and a floating time zone would make "is this today?"
    /// depend on where the test is run.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }()

    private static let locale = Locale(identifier: "en_GB")

    private static func at(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int
    ) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return calendar.date(from: components)!
    }

    private func summary(
        status: String, hasNotes: Bool, noteFailure: String? = nil
    ) -> CaptureSummary {
        CaptureSummary(
            id: "c1",
            type: .lecture,
            title: "Thermodynamics",
            startedAt: Self.at(2026, 9, 17, 9, 15),
            durationSeconds: 3_120,
            status: status,
            hasNotes: hasNotes,
            noteFailure: noteFailure
        )
    }

    // MARK: - An outline item's timestamp

    /// `mm:ss`, zero-padded, so a column of them lines up — the outline's marker lane.
    func testATimestampIsMinutesAndSeconds() {
        XCTAssertEqual(CaptureCardText.timestamp(ms: 250_000), "04:10")
        XCTAssertEqual(CaptureCardText.timestamp(ms: 0), "00:00")
        XCTAssertEqual(CaptureCardText.timestamp(ms: 2_822_000), "47:02")
    }

    /// Past an hour it grows a field rather than reporting `91:05`, which is a number the reader
    /// has to divide — the same argument `duration(seconds:)` makes.
    func testATimestampPastAnHourGrowsAField() {
        XCTAssertEqual(CaptureCardText.timestamp(ms: 3_661_000), "1:01:01")
    }

    /// Guarded rather than trusted, exactly as `duration(seconds:)` is: a negative `startMs` would
    /// otherwise print `-1:-10` once the format string got hold of it.
    func testANegativeTimestampIsZero() {
        XCTAssertEqual(CaptureCardText.timestamp(ms: -5_000), "00:00")
    }

}
