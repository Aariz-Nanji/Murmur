import XCTest
@testable import MurmurKit

/// The home pane's words: what fills the Mac library's detail pane with nothing selected.
///
/// Drawn in the Paper file as "Home — detail pane" (`13J-0`), which is newer than the design spec
/// and is the authority for this surface. The wording lives in MurmurKit rather than in the view
/// because a four-branch sentence assembled inside a SwiftUI `body` is a sentence nothing checks —
/// the same argument that moved `CaptureCardText` across the boundary.
///
/// Every clock here is fixed. `eyebrow` answers a question about today, and a test that read the
/// real clock would pass on the day it was written and fail at midnight.
final class HomePaneTextTests: XCTestCase {

    private static let locale = Locale(identifier: "en_GB")

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private static func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private static func capture(
        _ id: String, status: String, hasNotes: Bool, noteSummary: String? = nil,
        folderId: String? = "f_math"
    ) -> CaptureSummary {
        CaptureSummary(
            id: id, type: .lecture, title: "Lecture \(id)", startedAt: at(2026, 10, 17),
            durationSeconds: 5520, status: status, hasNotes: hasNotes,
            noteSummary: noteSummary, folderId: folderId
        )
    }

    // MARK: - The date eyebrow

    /// `SATURDAY · 17 OCTOBER` (17 Oct 2026 is a Saturday; the artboard's Friday was another year's). A template rather than a format string, so the field order
    /// and the month name come from the locale instead of being the British ones for ever.
    func testTheEyebrowNamesTheWeekdayAndTheDate() {
        XCTAssertEqual(
            HomePaneText.eyebrow(
                for: Self.at(2026, 10, 17), calendar: Self.calendar, locale: Self.locale
            ),
            "SATURDAY · 17 OCTOBER"
        )
    }

    // MARK: - Which captures are which

    /// "Still working" is whatever `CaptureBadge` already calls working. One definition, so a
    /// seventh status cannot be known to the badge and unknown to this pane.
    func testStillWorkingIsWhateverTheBadgeCallsWorking() {
        XCTAssertTrue(HomePaneText.isWorking(Self.capture("a", status: "transcribing", hasNotes: false)))
        XCTAssertTrue(HomePaneText.isWorking(Self.capture("b", status: "syncing", hasNotes: false)))
        XCTAssertTrue(HomePaneText.isWorking(Self.capture("c", status: "generating", hasNotes: false)))
        XCTAssertFalse(HomePaneText.isWorking(Self.capture("d", status: "ready", hasNotes: true)))
        XCTAssertFalse(HomePaneText.isWorking(Self.capture("e", status: "failed", hasNotes: false)))
        // Unknown status, nothing happening. Not working, and not an error either.
        XCTAssertFalse(HomePaneText.isWorking(Self.capture("f", status: "archiving", hasNotes: false)))
    }

    /// Recent is "everything else", newest first, three of them — and the order is the server's.
    /// Re-sorting here would be a second opinion about ordering, and the one the reader sees
    /// should be the one the server paginates by.
    func testRecentIsEverythingElseInTheOrderTheServerSentIt() {
        let captures = [
            Self.capture("1", status: "generating", hasNotes: false),
            Self.capture("2", status: "ready", hasNotes: true),
            Self.capture("3", status: "ready", hasNotes: true),
            Self.capture("4", status: "ready", hasNotes: true),
            Self.capture("5", status: "ready", hasNotes: true),
        ]

        XCTAssertEqual(HomePaneText.working(captures).map(\.id), ["1"])
        XCTAssertEqual(HomePaneText.recent(captures).map(\.id), ["2", "3", "4"])
    }

    // MARK: - The headline

    /// The drawn case, word for word.
    func testTwoLecturesStillBeingWrittenUp() {
        let captures = [
            Self.capture("1", status: "transcribing", hasNotes: false),
            Self.capture("2", status: "generating", hasNotes: false),
            Self.capture("3", status: "ready", hasNotes: true),
        ]

        XCTAssertEqual(HomePaneText.headline(captures), "Two lectures are still being written up.")
        XCTAssertEqual(HomePaneText.subhead(captures), "Everything else is ready to read.")
    }

    /// One is not "1 lectures", and it is not "1 lecture" either — the pane is a sentence.
    func testOneLectureIsSpelledAndSingular() {
        let captures = [
            Self.capture("1", status: "generating", hasNotes: false),
            Self.capture("2", status: "ready", hasNotes: true),
        ]

        XCTAssertEqual(HomePaneText.headline(captures), "One lecture is still being written up.")
    }

    /// Words run out. Ten is a number, and a number in a sentence is better than "Seventeen".
    func testPastNineTheCountIsADigit() {
        let captures = (1...12).map { Self.capture("\($0)", status: "generating", hasNotes: false) }

        XCTAssertEqual(HomePaneText.headline(captures), "12 lectures are still being written up.")
    }

    /// Nothing working, and something to read. The drawn subhead said "from this week"; nothing
    /// here is week-scoped, so the clause is dropped rather than asserted falsely.
    func testEverythingWrittenUp() {
        let captures = [Self.capture("1", status: "ready", hasNotes: true)]

        XCTAssertEqual(HomePaneText.headline(captures), "Everything is written up.")
        XCTAssertEqual(HomePaneText.subhead(captures), "Pick a lecture on the left to read it.")
    }

    /// An empty library is not "Everything is written up." — that reads as a claim about nothing.
    func testAnEmptyLibrarySaysSo() {
        XCTAssertEqual(HomePaneText.headline([]), "No lectures yet.")
        XCTAssertEqual(
            HomePaneText.subhead([]),
            "Record one on this Mac or on your phone and it will show up here."
        )
    }

    // MARK: - A working row's line

    /// Folder, then the badge's words. The artboard wrote `Transcribing on this Mac`; there is no
    /// source field on a `CaptureSummary`, so the clause goes and the vocabulary stays the badge's.
    func testAWorkingRowNamesItsFolderAndWhatIsHappening() {
        XCTAssertEqual(
            HomePaneText.workingLine(
                for: Self.capture("1", status: "transcribing", hasNotes: false),
                folderName: "MATH 2010"
            ),
            "MATH 2010 · Transcribing"
        )
    }

    /// Unfiled, and the separator goes with the folder rather than dangling.
    func testAnUnfiledWorkingRowIsJustTheStatus() {
        XCTAssertEqual(
            HomePaneText.workingLine(
                for: Self.capture("1", status: "generating", hasNotes: false, folderId: nil),
                folderName: nil
            ),
            "Making notes…"
        )
    }

    /// A capture that is working but whose badge has no words cannot leave the row empty.
    func testAWorkingRowWithNoBadgeWordsFallsBackToTheStatus() {
        // `isWorking` is false for this one, so the pane would not list it — but `workingLine` is
        // total anyway, because a half-total function is a crash waiting for a new status.
        XCTAssertEqual(
            HomePaneText.workingLine(
                for: Self.capture("1", status: "archiving", hasNotes: false), folderName: nil
            ),
            "archiving"
        )
    }
}
