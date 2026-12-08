import Foundation
import XCTest
@testable import MurmurKit

/// What the Library says when it is not simply showing lectures: empty, unreachable, not
/// connected, a note that failed. Words carry every state in D, so the words are tested.
final class LibraryStateTextTests: XCTestCase {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    // MARK: - Counts and headings

    func testLectureCountIsSingularForOne() {
        XCTAssertEqual(LibraryStateText.lectureCount(0), "No lectures")
        XCTAssertEqual(LibraryStateText.lectureCount(1), "1 lecture")
        XCTAssertEqual(LibraryStateText.lectureCount(14), "14 lectures")
    }

    func testTheHomeTitleIsLecturesUnlessAFolderIsOpen() {
        XCTAssertEqual(LibraryStateText.homeTitle(folderName: nil), "Lectures")
        XCTAssertEqual(LibraryStateText.homeTitle(folderName: ""), "Lectures")
        XCTAssertEqual(LibraryStateText.homeTitle(folderName: "Calculus"), "Calculus")
    }

    func testTheInProgressHeadingCountsWhatIsStillBeingWrittenUp() {
        XCTAssertNil(LibraryStateText.inProgressHeading(count: 0))
        XCTAssertEqual(LibraryStateText.inProgressHeading(count: 1), "Still being written up")
        XCTAssertEqual(LibraryStateText.inProgressHeading(count: 3), "Still being written up · 3")
    }

    // MARK: - Empty

    func testAnEmptyLibrarySaysSoAndWhereALectureWillComeFrom() {
        XCTAssertEqual(LibraryStateText.emptyTitle(folderName: nil), "No lectures yet.")
        XCTAssertEqual(
            LibraryStateText.emptyBody,
            "Record one on this Mac or on your phone and it will show up here."
        )
    }

    func testAnEmptyFolderIsNamed() {
        XCTAssertEqual(LibraryStateText.emptyTitle(folderName: "Calculus"), "No lectures in Calculus yet.")
    }

    func testTheEmptyWordsMatchTheHomePaneVocabulary() {
        XCTAssertEqual(LibraryStateText.emptyTitle(folderName: nil), HomePaneText.headline([]))
        XCTAssertEqual(LibraryStateText.emptyBody, HomePaneText.subhead([]))
    }

    // MARK: - When the list did not load

    func testAMacThatIsNotConnectedSaysSoAndOffersToConnect() {
        let failure = LibraryStateText.failure(message: "anything", isNotConnected: true)
        XCTAssertEqual(failure.kind, .notConnected)
        XCTAssertEqual(failure.title, "This Mac is not connected to Murmur yet")
        XCTAssertEqual(failure.action, "Connect this Mac…")
        XCTAssertTrue(failure.body.contains("wait on this Mac"))
    }

    func testAnOfflineMacSaysOfflineAndThatThingsWait() {
        let failure = LibraryStateText.failure(
            message: "Could not reach the server: The Internet connection appears to be offline.",
            isNotConnected: false)
        XCTAssertEqual(failure.kind, .offline)
        XCTAssertEqual(failure.title, "You're offline.")
        XCTAssertEqual(failure.body, "Uploads and new notes wait until you're back.")
        XCTAssertEqual(failure.action, "Try again")
    }

    func testAnyOtherFailureCannotReachMurmurAndKeepsTheReason() {
        let failure = LibraryStateText.failure(
            message: "The server had a problem (HTTP 503). It will retry.", isNotConnected: false)
        XCTAssertEqual(failure.kind, .unreachable)
        XCTAssertEqual(failure.title, "Can't reach Murmur")
        XCTAssertEqual(failure.body, "The server had a problem (HTTP 503). It will retry.")
        XCTAssertEqual(failure.action, "Try again")
    }

    func testALectureThatWouldNotOpenIsNamedAsThat() {
        let failure = LibraryStateText.lectureFailure(
            message: "The server had a problem (HTTP 500). It will retry.", isNotConnected: false)
        XCTAssertEqual(failure.title, "Couldn't open this lecture")
        XCTAssertEqual(failure.body, "The server had a problem (HTTP 500). It will retry.")
        XCTAssertEqual(failure.action, "Try again")

        let notConnected = LibraryStateText.lectureFailure(message: "x", isNotConnected: true)
        XCTAssertEqual(notConnected.kind, .notConnected)
        XCTAssertEqual(notConnected.action, "Connect this Mac…")
    }

    // MARK: - A note that failed

    func testANewVersionThatFailedNamesTheKeptNoteAndTheTranscript() {
        let kept = Date(timeIntervalSince1970: 1_699_000_000) // 3 Nov 2023
        let banner = LibraryStateText.noteFailure(
            reason: "The model took too long.", hasNotes: true, keptNoteDate: kept,
            hasTranscript: true, calendar: calendar, locale: Locale(identifier: "en_GB"))
        XCTAssertEqual(banner.title, "The new version of these notes didn't generate.")
        XCTAssertEqual(
            banner.body,
            "The model took too long. These are the notes from 3 November, and the transcript is safe."
        )
    }

    func testAReasonWithoutAFullStopStillReadsAsTwoSentences() {
        let banner = LibraryStateText.noteFailure(
            reason: "The model took too long", hasNotes: false, keptNoteDate: nil,
            hasTranscript: true, calendar: calendar, locale: Locale(identifier: "en_GB"))
        XCTAssertEqual(banner.title, "The notes for this lecture didn't generate.")
        XCTAssertEqual(banner.body, "The model took too long. The transcript is safe.")
    }

    func testNoTranscriptMeansNoPromiseAboutOne() {
        let banner = LibraryStateText.noteFailure(
            reason: "The model took too long.", hasNotes: false, keptNoteDate: nil,
            hasTranscript: false, calendar: calendar, locale: Locale(identifier: "en_GB"))
        XCTAssertEqual(banner.body, "The model took too long.")
    }

    // MARK: - Regenerate

    func testRegenerateNamesWhatIsAlreadyHappening() {
        XCTAssertEqual(LibraryStateText.regenerateTitle(isRunning: false, hasNotes: true), "Regenerate")
        XCTAssertEqual(LibraryStateText.regenerateTitle(isRunning: false, hasNotes: false), "Regenerate")
        XCTAssertEqual(LibraryStateText.regenerateTitle(isRunning: true, hasNotes: true), "Already regenerating")
        XCTAssertEqual(LibraryStateText.regenerateTitle(isRunning: true, hasNotes: false), "Already writing notes")
    }

    // MARK: - Notes not written yet

    func testNotesNotWrittenYet() {
        XCTAssertEqual(LibraryStateText.notesNotWritten, "Notes haven't been written yet.")
    }

    // MARK: - Nothing here makes a privacy promise

    func testNoBannedPrivacyPhrases() {
        let banned = ["never leaves", "never uploaded", "nothing leaves", "never sent", "always stays"]
        let strings = [
            LibraryStateText.emptyBody,
            LibraryStateText.failure(message: "", isNotConnected: true).body,
            LibraryStateText.failure(message: "appears to be offline", isNotConnected: false).body,
            LibraryStateText.notesNotWritten,
        ]
        for string in strings {
            for phrase in banned {
                XCTAssertFalse(string.lowercased().contains(phrase), string)
            }
        }
    }
}
