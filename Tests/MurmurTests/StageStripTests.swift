import XCTest
@testable import MurmurKit

/// Where a lecture is, in four named stages and no percentage (user decision).
final class StageStripTests: XCTestCase {

    private func payload() -> CapturePayload {
        CapturePayload(
            clientId: UUID(), type: .lecture, title: "Thermodynamics",
            startedAt: Date(timeIntervalSince1970: 1_000), durationSeconds: 5_400,
            transcript: .notYetTranscribed
        )
    }

    private func summary(status: String, hasNotes: Bool, noteFailure: String? = nil) -> CaptureSummary {
        CaptureSummary(
            id: "cap_1", type: .lecture, title: "Riemann sums",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 3000,
            status: status, hasNotes: hasNotes, noteFailure: noteFailure, folderId: "f_1"
        )
    }

    func testStageLabelsAreTheFourNamedStages() {
        XCTAssertEqual(PipelineStage.allCases.map(\.label), ["Saved", "Transcribed", "Uploaded", "Notes"])
    }

    func testARecordingStillOwingATranscriptIsOnTranscribed() {
        let strip = StageStrip.of(QueuedCapture(payload: payload(), needsTranscription: true), on: .mac)
        XCTAssertEqual(strip.stages, [.done, .current, .pending, .pending])
        XCTAssertEqual(strip.activeStage, .transcribed)
        XCTAssertEqual(strip.words, "Not transcribed yet")
        XCTAssertTrue(strip.needsAttention)
    }

    func testAMissingSpeechModelSaysSoInTheDevicesWords() {
        let item = QueuedCapture(
            payload: payload(), needsTranscription: true, transcriptionFailure: .speechModelUnavailable
        )
        XCTAssertEqual(
            StageStrip.of(item, on: .mac).words, "Not transcribed — the speech model is not on this Mac"
        )
    }

    /// The one fact the outbox does not hold: that this device is transcribing right now.
    func testTranscribingNowIsSaidInTheDevicesWordsAndNeedsNobody() {
        let item = QueuedCapture(payload: payload(), needsTranscription: true)
        let mac = StageStrip.of(item, on: .mac, transcribingNow: true)
        XCTAssertEqual(mac.words, "Transcribing here…")
        XCTAssertFalse(mac.needsAttention)
        XCTAssertEqual(
            StageStrip.of(item, on: .phone, transcribingNow: true).words, "Transcribing on this phone…"
        )
    }

    func testATranscribedRecordingWaitingToUploadIsOnUploaded() {
        let strip = StageStrip.of(QueuedCapture(payload: payload()), on: .phone)
        XCTAssertEqual(strip.stages, [.done, .done, .current, .pending])
        XCTAssertEqual(strip.words, "Waiting to upload")
        XCTAssertFalse(strip.needsAttention)
    }

    func testMakingNotesIsOnNotes() throws {
        let strip = try XCTUnwrap(StageStrip.of(summary(status: "generating", hasNotes: false)))
        XCTAssertEqual(strip.stages, [.done, .done, .done, .current])
        XCTAssertEqual(strip.words, "Making notes…")
    }

    func testNotesThatDidNotGenerateFailTheLastStage() throws {
        let strip = try XCTUnwrap(StageStrip.of(
            summary(status: "ready", hasNotes: false, noteFailure: "The notes model didn't answer.")
        ))
        XCTAssertEqual(strip.stages, [.done, .done, .done, .failed])
        XCTAssertEqual(strip.words, "Notes did not generate")
        XCTAssertTrue(strip.needsAttention)
    }

    func testAReadyLectureHasNoStrip() {
        XCTAssertNil(StageStrip.of(summary(status: "ready", hasNotes: true)))
    }

    /// A regeneration keeps the old notes readable, so the card stays filled and carries no strip.
    func testANewVersionComingHasNoStrip() {
        XCTAssertNil(StageStrip.of(summary(status: "generating", hasNotes: true)))
    }

    func testVoiceOverReadsTheStepAndTheWords() throws {
        let strip = try XCTUnwrap(StageStrip.of(summary(status: "generating", hasNotes: false)))
        XCTAssertEqual(strip.accessibilityLabel, "Step 4 of 4, Notes. Making notes…")
    }

    func testNoStageWordContainsAPercentage() {
        let owing = QueuedCapture(payload: payload(), needsTranscription: true)
        let strips = [
            StageStrip.of(owing, on: .phone),
            StageStrip.of(owing, on: .mac, transcribingNow: true),
            StageStrip.of(QueuedCapture(payload: payload()), on: .phone),
        ] + ["transcribing", "syncing", "generating", "transcript_only", "failed"].compactMap {
            StageStrip.of(summary(status: $0, hasNotes: false))
        }
        for strip in strips { XCTAssertFalse(strip.words.contains("%"), strip.words) }
    }
}
