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
        XCTAssertEqual(failure.title, "This Mac is not connected to Murmur")
        XCTAssertEqual(failure.action, "Connect this Mac…")
        XCTAssertTrue(failure.body.contains("Register it in Settings"))
        XCTAssertTrue(failure.detail?.contains("wait on this Mac") ?? false)
        XCTAssertNil(failure.secondaryAction)
    }

    func testAnOfflineMacSaysOfflineAndWhatStillWorks() {
        let failure = LibraryStateText.failure(
            message: "Could not reach the server: The Internet connection appears to be offline.",
            isNotConnected: false)
        XCTAssertEqual(failure.kind, .offline)
        XCTAssertEqual(failure.title, "You're offline.")
        XCTAssertEqual(
            failure.body,
            "New notes, transcripts and Regenerate come back when you reconnect. "
                + "Recording and dictation work as usual.")
        XCTAssertEqual(failure.action, "Try again")
    }

    func testAnyOtherFailureCannotReachMurmurAndKeepsTheReason() {
        let failure = LibraryStateText.failure(
            message: "The server had a problem (HTTP 503). It will retry.", isNotConnected: false)
        XCTAssertEqual(failure.kind, .unreachable)
        XCTAssertEqual(failure.title, "Can't reach Murmur")
        XCTAssertEqual(failure.body, "The server had a problem (HTTP 503). It will retry.")
        XCTAssertEqual(failure.action, "Retry")
        XCTAssertEqual(failure.secondaryAction, "Open Settings › Sync & Drive")
        XCTAssertTrue(failure.detail?.contains("Recording and dictation still work") ?? false)
    }

    func testALectureThatWouldNotOpenIsNamedAsThat() {
        let message = "The server had a problem (HTTP 500). It will retry."
        let failure = LibraryStateText.lectureFailure(message: message, isNotConnected: false)
        XCTAssertEqual(failure.title, "Couldn't open this lecture")
        XCTAssertTrue(failure.body.hasPrefix(message))
        XCTAssertTrue(failure.body.contains("only this note couldn't be fetched"))
        XCTAssertEqual(failure.action, "Retry")

        let named = LibraryStateText.lectureFailure(
            message: message, isNotConnected: false, title: "Integration by parts")
        XCTAssertEqual(named.title, "Couldn't open \u{201C}Integration by parts\u{201D}")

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

    // MARK: - Wording taken from the boards

    func testTheSidebarStatusNamesWhatIsWrongAndIsReadyOtherwise() {
        let ready = LibraryStateText.sidebarStatus(nil, privacyLine: "Transcribed on this Mac.")
        XCTAssertEqual(ready.title, "Ready")
        XCTAssertEqual(ready.detail, "Transcribed on this Mac.")
        XCTAssertTrue(ready.isReady)

        let titles: [(LibraryStateText.Failure.Kind, String)] = [
            (.offline, "Offline"), (.notConnected, "Not connected"), (.unreachable, "Can't reach Murmur"),
        ]
        for (kind, title) in titles {
            let status = LibraryStateText.sidebarStatus(kind, privacyLine: "x")
            XCTAssertEqual(status.title, title)
            XCTAssertEqual(status.detail, "Classes wait on this Mac.")
            XCTAssertFalse(status.isReady)
        }
    }

    func testAFolderListThatDidNotLoadSaysWhyAndThatAllLecturesStillWorks() {
        let notConnected = LibraryStateText.foldersFailure(message: "x", isNotConnected: true)
        XCTAssertEqual(notConnected.title, "No folders yet")
        XCTAssertFalse(notConnected.showsRetry)

        let slow = LibraryStateText.foldersFailure(
            message: "The server took too long to answer", isNotConnected: false)
        XCTAssertEqual(slow.title, "Couldn't load folders")
        XCTAssertEqual(slow.body, "The server took too long to answer. All lectures still works.")
        XCTAssertTrue(slow.showsRetry)
    }

    func testAStripCardSaysWhenTheTranscriptCanAlreadyBeRead() {
        XCTAssertEqual(
            LibraryStateText.stripLine(words: "Making notes…", transcriptReady: true),
            "Making notes… The transcript is ready to read now.")
        XCTAssertEqual(LibraryStateText.stripLine(words: "Syncing", transcriptReady: false), "Syncing")
        XCTAssertEqual(
            LibraryStateText.localStripLine(words: "Transcribing here…"),
            "Saved on this Mac · transcribing here…")
    }

    func testThePendingCardsSayWhatToExpect() {
        XCTAssertEqual(
            LibraryStateText.notesPending(transcriptReady: true).title, "Notes haven't been written yet")
        XCTAssertEqual(
            LibraryStateText.notesPending(transcriptReady: false).title, "Not on your Murmur server yet")
        let coming = LibraryStateText.newVersionComing(keptNoteStamp: "today, 09:05")
        XCTAssertEqual(coming.title, "A new version is coming.")
        XCTAssertTrue(coming.body.hasPrefix("You're reading the notes from today, 09:05. They stay here"))
        XCTAssertTrue(LibraryStateText.newVersionComing(keptNoteStamp: nil).body.hasPrefix("They stay here"))
    }

    func testNoneOfTheNewWordingIsAPromise() {
        let lines = [
            LibraryStateText.failure(message: "x", isNotConnected: true).body,
            LibraryStateText.failure(message: "x", isNotConnected: true).detail ?? "",
            LibraryStateText.failure(message: "x", isNotConnected: false).detail ?? "",
            LibraryStateText.notesPending(transcriptReady: true).body,
            LibraryStateText.notesPending(transcriptReady: false).body,
            LibraryStateText.sidebarStatus(.offline, privacyLine: "").detail,
            LibraryStateText.firstRunOffer, LibraryStateText.firstRunManual,
        ]
        for line in lines {
            for phrase in PrivacyCopy.bannedPhrases {
                XCTAssertFalse(line.localizedCaseInsensitiveContains(phrase), "\(line) says \(phrase)")
            }
        }
    }
}
