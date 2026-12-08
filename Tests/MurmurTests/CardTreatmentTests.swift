import Foundation
import XCTest
@testable import MurmurKit

/// Which of the three card treatments a lecture gets, and where its four stages stand.
///
/// The stage strip is named stages and words only. There is no percentage anywhere in it, by user
/// decision, because no field carries progress.
final class CardTreatmentTests: XCTestCase {

    // MARK: - Fixtures

    private func capture(
        status: String, hasNotes: Bool = false, noteFailure: String? = nil,
        noteSummary: String? = nil
    ) -> CaptureSummary {
        CaptureSummary(
            id: "c_1", type: .lecture, title: "Integration by parts",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000), durationSeconds: 3120,
            status: status, hasNotes: hasNotes, noteFailure: noteFailure, noteSummary: noteSummary
        )
    }

    private func queued(
        needsTranscription: Bool, parked: Bool = false,
        failure: TranscriptionFailureReason? = nil
    ) -> QueuedCapture {
        let payload = CapturePayload(
            clientId: UUID(), type: .lecture, title: "Zoom call",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000), durationSeconds: 600,
            source: .macos,
            transcript: TranscriptPayload(fullText: "", segments: [], engine: "parakeet")
        )
        return QueuedCapture(
            payload: payload, isParked: parked,
            needsTranscription: needsTranscription, transcriptionFailure: failure
        )
    }

    // MARK: - The four stages

    func testTheStagesAreSavedTranscribedUploadedNotesInThatOrder() {
        XCTAssertEqual(PipelineStage.allCases.map(\.label), ["Saved", "Transcribed", "Uploaded", "Notes"])
    }

    func testAStripAlwaysHasFourStages() {
        for status in ["transcribing", "syncing", "generating", "transcript_only", "failed"] {
            XCTAssertEqual(StageStrip.of(capture(status: status))?.stages.count, 4, status)
        }
    }

    // MARK: - A lecture the server has

    func testTranscribingIsOnTheSecondStage() {
        let strip = StageStrip.of(capture(status: "transcribing"))
        XCTAssertEqual(strip?.stages, [.done, .current, .pending, .pending])
        XCTAssertEqual(strip?.activeStage, .transcribed)
        XCTAssertEqual(strip?.words, "Transcribing")
        XCTAssertEqual(strip?.needsAttention, false)
    }

    func testSyncingIsOnTheThirdStage() {
        let strip = StageStrip.of(capture(status: "syncing"))
        XCTAssertEqual(strip?.stages, [.done, .done, .current, .pending])
        XCTAssertEqual(strip?.activeStage, .uploaded)
    }

    func testGeneratingIsOnTheFourthStageAndSaysMakingNotes() {
        let strip = StageStrip.of(capture(status: "generating"))
        XCTAssertEqual(strip?.stages, [.done, .done, .done, .current])
        XCTAssertEqual(strip?.words, "Making notes…")
        XCTAssertEqual(strip?.activeStage, .notes)
    }

    func testNotesReadyHasNoStrip() {
        XCTAssertNil(StageStrip.of(capture(status: "ready", hasNotes: true)))
    }

    func testANewVersionOnItsWayKeepsTheCardFilled() {
        // Older notes are readable, so the card stays filled: no strip.
        XCTAssertNil(StageStrip.of(capture(status: "generating", hasNotes: true)))
    }

    func testAStripNeverCarriesAPercentage() {
        for status in ["transcribing", "syncing", "generating", "transcript_only", "failed"] {
            let strip = StageStrip.of(capture(status: status))
            XCTAssertFalse(strip?.words.contains("%") ?? true, status)
            XCTAssertFalse(strip?.accessibilityLabel.contains("%") ?? true, status)
        }
    }

    func testTheAccessibilityLabelNamesTheStepAndTheWords() {
        let strip = StageStrip.of(capture(status: "generating"))
        XCTAssertEqual(strip?.accessibilityLabel, "Step 4 of 4, Notes. Making notes…")
    }

    // MARK: - A recording still on this device

    func testAnUntranscribedRecordingIsOnTheSecondStage() {
        let strip = StageStrip.of(queued(needsTranscription: true), on: .mac)
        XCTAssertEqual(strip.stages, [.done, .current, .pending, .pending])
        XCTAssertEqual(strip.words, WaitingSectionText.status(for: queued(needsTranscription: true), on: .mac).label)
    }

    func testTranscribingRightNowSaysSoOnEachDevice() {
        let item = queued(needsTranscription: true)
        XCTAssertEqual(StageStrip.of(item, on: .mac, transcribingNow: true).words, "Transcribing here…")
        XCTAssertEqual(StageStrip.of(item, on: .phone, transcribingNow: true).words, "Transcribing on this phone…")
        XCTAssertFalse(StageStrip.of(item, on: .mac, transcribingNow: true).needsAttention)
    }

    func testATranscribedRecordingIsWaitingOnTheThirdStage() {
        let strip = StageStrip.of(queued(needsTranscription: false), on: .mac)
        XCTAssertEqual(strip.stages, [.done, .done, .current, .pending])
        XCTAssertEqual(strip.words, "Waiting to upload")
        XCTAssertFalse(strip.needsAttention)
    }

    func testAParkedUploadNeedsAPerson() {
        let strip = StageStrip.of(queued(needsTranscription: false, parked: true), on: .mac)
        XCTAssertTrue(strip.needsAttention)
        XCTAssertTrue(strip.words.contains("this Mac"))
    }

    // MARK: - Card treatment

    func testNotesReadyIsAFilledCardWithNoChip() {
        XCTAssertEqual(CardTreatment.of(capture(status: "ready", hasNotes: true)), .filled(chip: nil))
    }

    func testBeingWrittenUpIsADashedOutline() {
        for status in ["transcribing", "syncing", "generating"] {
            let treatment = CardTreatment.of(capture(status: status))
            XCTAssertTrue(treatment.isInProgress, status)
        }
    }

    func testANewVersionComingStaysFilledWithNoChip() {
        let treatment = CardTreatment.of(capture(status: "generating", hasNotes: true))
        XCTAssertEqual(treatment, .filled(chip: nil))
        XCTAssertFalse(treatment.isInProgress)
    }

    func testANewVersionFailingKeepsTheCardFilledAndAddsAChip() {
        let treatment = CardTreatment.of(
            capture(status: "ready", hasNotes: true, noteFailure: "The model timed out."))
        XCTAssertEqual(treatment, .filled(chip: "New version failed"))
    }

    func testNotesThatNeverGeneratedAreRimmedWithAnAlert() {
        let treatment = CardTreatment.of(
            capture(status: "transcript_only", noteFailure: "The model timed out."))
        XCTAssertEqual(treatment, .rimmed(chip: "Notes did not generate", showsAlertGlyph: true))
    }

    func testTranscriptOnlyIsRimmedWithoutAnAlert() {
        XCTAssertEqual(
            CardTreatment.of(capture(status: "transcript_only")),
            .rimmed(chip: "Transcript only", showsAlertGlyph: false)
        )
    }

    func testDidNotFinishIsRimmedWithAnAlert() {
        XCTAssertEqual(
            CardTreatment.of(capture(status: "failed")),
            .rimmed(chip: "Did not finish", showsAlertGlyph: true)
        )
    }

    func testAnUnknownStatusWithoutNotesIsFilledRatherThanInvented() {
        XCTAssertEqual(CardTreatment.of(capture(status: "archived")), .filled(chip: nil))
    }

    func testEveryChipIsOneOfTheShippedBadgeLabels() {
        let cases = [
            capture(status: "ready", hasNotes: true, noteFailure: "x"),
            capture(status: "transcript_only", noteFailure: "x"),
            capture(status: "transcript_only"),
            capture(status: "failed"),
        ]
        for item in cases {
            let badge = CaptureBadge.of(item)?.label
            switch CardTreatment.of(item) {
            case .filled(let chip): XCTAssertEqual(chip, badge)
            case .rimmed(let chip, _): XCTAssertEqual(chip, badge)
            case .outline: XCTFail("expected a chip for \(item.status)")
            }
        }
    }

    func testAQueuedRecordingIsAlwaysAnOutline() {
        XCTAssertTrue(CardTreatment.of(queued(needsTranscription: true), on: .mac).isInProgress)
        XCTAssertTrue(CardTreatment.of(queued(needsTranscription: false), on: .mac).isInProgress)
    }

    // MARK: - The wide card

    func testTheFeaturedCardIsTheNewestWithReadableNotesAndASummary() {
        let captures = [
            capture(status: "generating"),
            capture(status: "ready", hasNotes: true, noteSummary: nil),
            capture(status: "ready", hasNotes: true, noteFailure: "x", noteSummary: "Kept."),
            capture(status: "ready", hasNotes: true, noteSummary: "Integration by parts reverses the product rule."),
            capture(status: "ready", hasNotes: true, noteSummary: "Another."),
        ]
        XCTAssertEqual(CardTreatment.featuredIndex(in: captures), 3)
        XCTAssertNil(CardTreatment.featuredIndex(in: [capture(status: "generating")]))
        XCTAssertNil(CardTreatment.featuredIndex(in: []))
    }

    // MARK: - The date line

    func testTheStampIsSentenceCaseWithTheTimeUntouched() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_GB")
        let now = Date(timeIntervalSince1970: 1_700_000_000) // 14 Nov 2023 22:13 UTC
        let earlierToday = now.addingTimeInterval(-3600 * 13) // 09:13
        let stamp = CardMetaText.stamp(for: earlierToday, now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(stamp, "Today, 09:13")

        let yesterday = now.addingTimeInterval(-3600 * 24)
        XCTAssertTrue(
            CardMetaText.stamp(for: yesterday, now: now, calendar: calendar, locale: locale)
                .hasPrefix("Yesterday"))
    }

    func testTheStampKeepsAnAMPMMarkerInCapitals() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let stamp = CardMetaText.stamp(
            for: now.addingTimeInterval(-3600 * 13), now: now, calendar: calendar,
            locale: Locale(identifier: "en_US"))
        XCTAssertTrue(stamp.hasPrefix("Today, "))
        XCTAssertFalse(stamp.contains("Am"), stamp)
        XCTAssertFalse(stamp.contains("Pm"), stamp)
    }

    // MARK: - What VoiceOver reads for a card

    func testACardReadsAsOneSentence() {
        XCTAssertEqual(
            CardMetaText.accessibilityLabel(
                title: "Integration by parts", folderName: "Calculus", stamp: "Today, 09:05",
                durationSeconds: 3120, state: "Notes ready"),
            "Integration by parts, Calculus, Today, 09:05, 52 minutes, Notes ready"
        )
    }

    func testAnUnfiledCardSaysNoFolder() {
        let label = CardMetaText.accessibilityLabel(
            title: "Zoom call", folderName: nil, stamp: "Yesterday", durationSeconds: 3660,
            state: "Making notes…")
        XCTAssertEqual(label, "Zoom call, No folder, Yesterday, 1 hour 1 minute, Making notes…")
    }
}
