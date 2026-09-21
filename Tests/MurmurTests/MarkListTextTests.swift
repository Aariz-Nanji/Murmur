import XCTest
@testable import MurmurKit

/// The marks list that now occupies the lower half of the recording screen.
///
/// The panel itself is in `RecordingView`, which neither test runner compiles. The formatting is
/// here for the same reason `DiscardRecordingText` is: a string built inside a SwiftUI view is a
/// string no test can see, and these have real edge cases — the hour boundary, the plural, the
/// truncation — that are worth an assertion rather than an argument.
final class MarkListTextTests: XCTestCase {

    // MARK: - The heading

    func testTheHeadingCountsTheMarks() {
        XCTAssertEqual(MarkListText.heading(count: 0), "MARKS")
        XCTAssertEqual(MarkListText.heading(count: 1), "1 MARK")
        XCTAssertEqual(MarkListText.heading(count: 2), "2 MARKS")
        XCTAssertEqual(MarkListText.heading(count: 17), "17 MARKS")
    }

    /// The empty state says what the *button* is for rather than describing an absence. "No marks
    /// yet" answers a question nobody asked; this tells a person what the control next to it does,
    /// which is the only useful thing to put in an empty list on a screen nobody is reading
    /// carefully.
    func testTheEmptyStateNamesTheButton() {
        XCTAssertTrue(MarkListText.empty.contains("Mark"), MarkListText.empty)
    }

    // MARK: - Timestamps

    func testTimestampsReadTheWayAPersonWritesThem() {
        XCTAssertEqual(MarkListText.timestamp(atMs: 0), "0:00")
        XCTAssertEqual(MarkListText.timestamp(atMs: 7_000), "0:07")
        XCTAssertEqual(MarkListText.timestamp(atMs: 247_000), "4:07")
        XCTAssertEqual(MarkListText.timestamp(atMs: 59_000), "0:59")
    }

    /// The hour boundary, which is where a minutes-only formatter silently starts lying: a mark at
    /// one hour four minutes must not read as "4:07" and send the user to the wrong place.
    func testPastAnHourTheHourIsShown() {
        XCTAssertEqual(MarkListText.timestamp(atMs: 3_600_000), "1:00:00")
        XCTAssertEqual(MarkListText.timestamp(atMs: 3_847_000), "1:04:07")
        XCTAssertEqual(MarkListText.timestamp(atMs: 7_200_000), "2:00:00")
    }

    /// A negative position is impossible and must not produce "-1:-5" in front of the user.
    func testANegativePositionIsClampedRatherThanPrinted() {
        XCTAssertEqual(MarkListText.timestamp(atMs: -5_000), "0:00")
    }

    /// VoiceOver reading "four colon zero seven" is a fraction, not a timestamp.
    func testTimestampsAreSaidInWords() {
        XCTAssertEqual(MarkListText.spokenTimestamp(atMs: 0), "0 seconds")
        XCTAssertEqual(MarkListText.spokenTimestamp(atMs: 1_000), "1 second")
        XCTAssertEqual(MarkListText.spokenTimestamp(atMs: 247_000), "4 minutes 7 seconds")
        XCTAssertEqual(MarkListText.spokenTimestamp(atMs: 3_600_000), "1 hour")
        XCTAssertEqual(MarkListText.spokenTimestamp(atMs: 3_847_000), "1 hour 4 minutes 7 seconds")
    }

    // MARK: - Which marks are on screen

    /// The cap is not cosmetic. A two-hour seminar can carry fifty marks, and fifty `Text` views
    /// is a layout pass SwiftUI repeats on every one of the ninety minutes this screen is lit.
    func testOnlyTheMostRecentMarksAreShown() {
        let many = (0..<20).map { CaptureBookmark(atMs: $0 * 60_000) }
        let shown = MarkListText.visible(many)
        XCTAssertEqual(shown.count, MarkListText.visibleMarks)
        // The most recent ones, and in order, so the newest ends up at the bottom nearest the
        // controls without the view needing a `reversed()`.
        XCTAssertEqual(shown.map(\.atMs), [16, 17, 18, 19].map { $0 * 60_000 })
    }

    func testAShortListIsShownWhole() {
        let two = [CaptureBookmark(atMs: 1_000), CaptureBookmark(atMs: 2_000)]
        XCTAssertEqual(MarkListText.visible(two).map(\.atMs), [1_000, 2_000])
        XCTAssertTrue(MarkListText.visible([]).isEmpty)
    }

    // MARK: - VoiceOver

    func testTheSpokenLabelLeadsWithTheCount() {
        let label = MarkListText.accessibilityLabel([
            CaptureBookmark(atMs: 60_000),
            CaptureBookmark(atMs: 247_000),
        ])
        XCTAssertTrue(label.hasPrefix("2 marks at "), label)
        XCTAssertTrue(label.contains("1 minute"), label)
        XCTAssertTrue(label.contains("4 minutes 7 seconds"), label)
    }

    func testOneMarkIsSaidInTheSingular() {
        let label = MarkListText.accessibilityLabel([CaptureBookmark(atMs: 60_000)])
        XCTAssertTrue(label.hasPrefix("1 mark at "), label)
    }

    /// The truncation is only mentioned when it actually happened. An ordinary lecture must not
    /// get a clause explaining a cap that did not apply.
    func testTheTruncationIsOnlyMentionedWhenSomethingWasHidden() {
        let few = (0..<3).map { CaptureBookmark(atMs: $0 * 60_000) }
        XCTAssertFalse(MarkListText.accessibilityLabel(few).contains("most recent"))

        let many = (0..<9).map { CaptureBookmark(atMs: $0 * 60_000) }
        let label = MarkListText.accessibilityLabel(many)
        XCTAssertTrue(label.contains("most recent"), label)
        XCTAssertTrue(label.hasPrefix("9 marks"), label)
    }

    func testAnEmptyListFallsBackToTheSentenceOnScreen() {
        XCTAssertEqual(MarkListText.accessibilityLabel([]), MarkListText.empty)
    }
}
