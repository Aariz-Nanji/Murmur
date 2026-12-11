import Foundation
import XCTest
@testable import MurmurCore
@testable import MurmurKit

@MainActor
final class LibraryWindowUITests: XCTestCase {

    // MARK: - Finding 3: Narrow Library window & pane collapse

    func testMinimumSizeAllowsHalfScreenStudy() {
        XCTAssertEqual(LibraryPaneLayout.minimumSize.width, 820)
        XCTAssertEqual(LibraryPaneLayout.minimumSize.height, 600)
    }

    func testHomeAlwaysShowsSidebarAndNeverCardColumn() {
        for width in [CGFloat(820), 1000, 1280] {
            for expanded in [false, true] {
                let layout = LibraryPaneLayout.resolve(
                    windowWidth: width, hasSelection: false, isReadingExpanded: expanded
                )
                XCTAssertTrue(layout.showsSidebar)
                XCTAssertFalse(layout.showsCardColumn)
                XCTAssertFalse(layout.cardColumnAutoCollapsed)
            }
        }
    }

    func testWideReadingShowsThreePanesByDefault() {
        let layout = LibraryPaneLayout.resolve(
            windowWidth: 1280, hasSelection: true, isReadingExpanded: false
        )
        XCTAssertTrue(layout.showsSidebar)
        XCTAssertTrue(layout.showsCardColumn)
        XCTAssertFalse(layout.cardColumnAutoCollapsed)
    }

    func testNarrowReadingAutoCollapsesCardColumnBelowThreshold() {
        let layout = LibraryPaneLayout.resolve(
            windowWidth: 960, hasSelection: true, isReadingExpanded: false
        )
        XCTAssertTrue(layout.showsSidebar)
        XCTAssertFalse(layout.showsCardColumn)
        XCTAssertTrue(layout.cardColumnAutoCollapsed)
    }

    func testExpandedReadingHidesBothSidebarAndCardColumn() {
        for width in [CGFloat(820), 1280] {
            let layout = LibraryPaneLayout.resolve(
                windowWidth: width, hasSelection: true, isReadingExpanded: true
            )
            XCTAssertFalse(layout.showsSidebar)
            XCTAssertFalse(layout.showsCardColumn)
        }
    }

    // MARK: - Finding 11: Marks match transcript segments and quotes

    func testTranscriptMarkMatcherFindsContainingAndNearestSegments() {
        let segments = [
            TranscriptSegment(text: "First point about radians.", startMs: 10_000, endMs: 20_000),
            TranscriptSegment(text: "   \n  ", startMs: 21_000, endMs: 25_000),
            TranscriptSegment(text: "This will be on the exam.", startMs: 30_000, endMs: 40_000),
            TranscriptSegment(text: "Closing remarks.", startMs: 60_000, endMs: 70_000),
        ]
        let body = CaptureDetail.TranscriptBody(fullText: "", segments: segments, engine: "parakeet")
        let filtered = TranscriptMarkMatcher.nonEmptySegments(in: body)
        XCTAssertEqual(filtered.count, 3)

        // Exact containment.
        XCTAssertEqual(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 35_000, in: filtered), 1)
        XCTAssertEqual(
            TranscriptMarkMatcher.spokenQuote(atMs: 35_000, in: filtered),
            "This will be on the exam."
        )

        // Midpoint tie between [10_000, 20_000] and [30_000, 40_000] breaks toward earlier segment.
        XCTAssertEqual(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 25_000, in: filtered), 0)

        // Closer to the second segment.
        XCTAssertEqual(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 28_000, in: filtered), 1)

        // Before first and after last.
        XCTAssertEqual(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 0, in: filtered), 0)
        XCTAssertEqual(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 99_000, in: filtered), 2)

        // Empty transcript yields nil.
        XCTAssertNil(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 10_000, in: []))
        XCTAssertNil(TranscriptMarkMatcher.spokenQuote(atMs: 10_000, in: []))
    }

    // MARK: - Finding 16: Folder subject in subtitle and reading-pane header

    func testFolderSubtitleIncludesSubjectWhenPresent() {
        XCTAssertEqual(CardColumn.subtitleText(count: 14, subject: nil), "14 lectures")
        XCTAssertEqual(
            CardColumn.subtitleText(count: 14, subject: .maths),
            "14 lectures · notes shaped for maths"
        )
        XCTAssertEqual(
            CardColumn.subtitleText(count: 1, subject: .computerScience),
            "1 lecture · notes shaped for computer science"
        )
    }

    func testReadingPaneMetadataIncludesSubjectWhenPresent() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let startedAt = now.addingTimeInterval(-3600)
        let plain = ReadingPaneMetadata.line(
            startedAt: startedAt, durationSeconds: 52 * 60, subject: nil, now: now
        )
        let withSubject = ReadingPaneMetadata.line(
            startedAt: startedAt, durationSeconds: 52 * 60, subject: .maths, now: now
        )
        XCTAssertFalse(plain.contains("notes"))
        XCTAssertEqual(withSubject, "\(plain) · maths notes")
    }

    // MARK: - Finding 20: Segmented control height & deduped regeneration copy

    func testSegmentedControlMatchesToolbarControlHeight() {
        XCTAssertEqual(LibrarySegmentedControl.outerHeight, PastelChrome.controlSize)
    }

    func testRegenerationNoteIsSuppressedWhenNewVersionBannerIsVisible() throws {
        let sections = try JSONDecoder().decode(
            NoteSections.self,
            from: Data(#"{"summary": "Kept summary."}"#.utf8)
        )
        let note = NoteVersion(id: "n1", sections: sections, model: "premium", generatedAt: Date())
        let generating = CaptureDetail(
            id: "c1", type: .lecture, title: "Radians", startedAt: Date(),
            durationSeconds: 3000, status: "generating", hasNotes: true,
            noteFailure: nil, folderId: nil, transcript: nil, bookmarks: [], notes: [note]
        )

        // Dashed "A new version is coming." card is visible on the Note tab: suppress duplicate line.
        XCTAssertFalse(ReadingPaneMetadata.showsRegenerationNote(
            detail: generating, isShowingTranscript: false, regenerationNote: "A new version is coming."
        ))

        // On the Transcript tab the dashed card is hidden: keep the inline line.
        XCTAssertTrue(ReadingPaneMetadata.showsRegenerationNote(
            detail: generating, isShowingTranscript: true, regenerationNote: "A new version is coming."
        ))

        // When status is not generating (e.g. a regeneration error), keep the inline line.
        let ready = CaptureDetail(
            id: "c1", type: .lecture, title: "Radians", startedAt: Date(),
            durationSeconds: 3000, status: "ready", hasNotes: true,
            noteFailure: nil, folderId: nil, transcript: nil, bookmarks: [], notes: [note]
        )
        XCTAssertTrue(ReadingPaneMetadata.showsRegenerationNote(
            detail: ready, isShowingTranscript: false, regenerationNote: "Could not reach server."
        ))
        XCTAssertFalse(ReadingPaneMetadata.showsRegenerationNote(
            detail: ready, isShowingTranscript: false, regenerationNote: nil
        ))
    }
}
