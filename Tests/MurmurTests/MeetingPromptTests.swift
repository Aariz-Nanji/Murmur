import XCTest
@testable import MurmurCore
@testable import MurmurKit

final class MeetingPromptTextTests: XCTestCase {

    func testNamesTheAppSoTheOfferIsRecognisable() {
        XCTAssertEqual(MeetingPromptText.title(for: "us.zoom.xos"), "Zoom meeting started")
        XCTAssertEqual(MeetingPromptText.title(for: "com.microsoft.teams2"), "Teams meeting started")
    }

    func testAnUnknownAppStillGetsAnHonestTitle() {
        XCTAssertEqual(MeetingPromptText.title(for: "com.example.thing"), "Meeting started")
    }

    /// "Never for this app" must name the app, or the user cannot tell what they are turning off.
    func testTheNeverButtonNamesTheApp() {
        XCTAssertEqual(MeetingPromptText.neverButton(for: "us.zoom.xos"), "Never for Zoom")
    }

    /// The offer must not imply anything is being captured. Nothing is, until the click.
    func testNoWordingSuggestsRecordingHasBegun() {
        for id in ["us.zoom.xos", "com.microsoft.teams2", "com.example.thing"] {
            let title = MeetingPromptText.title(for: id).lowercased()
            XCTAssertFalse(title.contains("recording"), id)
            XCTAssertFalse(title.contains("capturing"), id)
        }
    }

    /// Every app the *watcher* can trigger on should have a name here, or the user is told
    /// "Meeting started" by an app they could have named. The reverse — a name for an app the
    /// watcher never triggers on — is dead text.
    func testTheNamedAppsAreExactlyTheAppsThatCanTriggerAnOffer() {
        XCTAssertEqual(Set(MeetingPromptText.knownNames.keys), MeetingSignal.knownMeetingApps)
    }
}

@MainActor
final class MeetingPromptTests: XCTestCase {

    /// Records what the controller asked the rest of the app to do, so "did anything start
    /// recording?" is a question the tests can actually answer.
    private final class Spy {
        var starts = 0
        var stops = 0
        var suppressed: [String] = []
        var recording = false
    }

    private func makeController(
        freeBytes: Int64 = 100_000_000_000,
        spy: Spy
    ) -> MeetingPromptController {
        let controller = MeetingPromptController(diskSpace: {
            DiskSpaceGuard(
                bytesPerSecond: DiskSpaceGuard.meetingBytesPerSecond,
                provider: { freeBytes }
            )
        })
        controller.onStartRecording = { spy.starts += 1 }
        controller.onStopRecording = { spy.stops += 1 }
        controller.onSuppress = { spy.suppressed.append($0) }
        controller.isRecording = { spy.recording }
        return controller
    }

    // MARK: - Nothing starts without a click

    /// The whole sub-project rests on this one. Noticing a meeting must never begin a recording.
    func testTheOfferAloneRecordsNothing() {
        let spy = Spy()
        let controller = makeController(spy: spy)

        controller.offer(bundleID: "us.zoom.xos")

        XCTAssertEqual(spy.starts, 0, "noticing a meeting must never start recording")
        XCTAssertNotNil(controller.presentation)
    }

    /// "Only" in the sense that matters: Record starts, and every other button on the same offer
    /// does not. The timeout is covered separately below.
    func testTheRecordButtonStartsAndNoOtherButtonDoes() {
        let spy = Spy()
        let controller = makeController(spy: spy)

        for action in [MeetingPromptController.Action.notNow, .never(bundleID: "us.zoom.xos"), .dismiss] {
            controller.offer(bundleID: "us.zoom.xos")
            controller.perform(action)
            XCTAssertEqual(spy.starts, 0, "\(action) started a recording")
        }

        controller.offer(bundleID: "us.zoom.xos")
        controller.perform(.record)

        XCTAssertEqual(spy.starts, 1)
        XCTAssertNil(controller.presentation, "the offer goes away once it has been answered")
    }

    /// An untouched offer must expire into nothing at all — not into a recording.
    func testTimingOutDismissesWithoutRecording() {
        let spy = Spy()
        let controller = makeController(spy: spy)

        controller.offer(bundleID: "us.zoom.xos")
        controller.timeoutFired(generation: controller.generation)

        XCTAssertEqual(spy.starts, 0, "a timeout must never start a recording")
        XCTAssertNil(controller.presentation)
    }

    func testNotNowDismissesWithoutRecording() {
        let spy = Spy()
        let controller = makeController(spy: spy)

        controller.offer(bundleID: "us.zoom.xos")
        controller.perform(.notNow)

        XCTAssertEqual(spy.starts, 0)
        XCTAssertNil(controller.presentation)
    }

    func testNeverSuppressesTheAppAndRecordsNothing() {
        let spy = Spy()
        let controller = makeController(spy: spy)

        controller.offer(bundleID: "us.zoom.xos")
        controller.perform(.never(bundleID: "us.zoom.xos"))

        XCTAssertEqual(spy.suppressed, ["us.zoom.xos"])
        XCTAssertEqual(spy.starts, 0)
        XCTAssertNil(controller.presentation)
    }

    /// A click that arrives with nothing on screen — a stale panel, a double click — must not
    /// fabricate a recording of whatever is happening now.
    func testRecordDoesNothingWhenNothingIsBeingOffered() {
        let spy = Spy()
        let controller = makeController(spy: spy)

        controller.perform(.record)

        XCTAssertEqual(spy.starts, 0)
    }

    func testAnOfferIsNotMadeWhileAMeetingIsAlreadyBeingRecorded() {
        let spy = Spy()
        let controller = makeController(spy: spy)
        spy.recording = true

        controller.offer(bundleID: "us.zoom.xos")

        XCTAssertNil(controller.presentation, "we are already recording this class")
        XCTAssertEqual(spy.starts, 0)
    }

    // MARK: - The timeout cannot fire late

    /// The 30-second timer is armed when the offer appears. If it can still fire after the user
    /// has answered, it dismisses whatever came next — including a warning that the recording is
    /// failing, which is the one message that must not disappear on its own.
    func testAStaleTimeoutCannotDismissALaterMessage() {
        let spy = Spy()
        let controller = makeController(spy: spy)

        controller.offer(bundleID: "us.zoom.xos")
        let offerGeneration = controller.generation
        controller.perform(.record)
        spy.recording = true
        controller.showWriteFailure("The disk is full.")

        controller.timeoutFired(generation: offerGeneration)

        XCTAssertNotNil(controller.presentation, "the stale timer dismissed a newer message")
    }

    // MARK: - Disk space

    /// 250 MB free is 50 MB once the reserve is taken off — about 13 minutes at 64 kB/s, and a
    /// class is 90. Starting anyway is a decision the user gets to make; making it silently is
    /// how someone ends up with 13 minutes of a lecture and no idea why.
    func testRecordingIsRefusedWhenThereIsNoRoomForALecture() {
        let spy = Spy()
        let controller = makeController(freeBytes: 250_000_000, spy: spy)

        controller.offer(bundleID: "us.zoom.xos")
        controller.perform(.record)

        XCTAssertEqual(spy.starts, 0, "a lecture that cannot fit must not be started silently")
        let presentation = controller.presentation
        XCTAssertEqual(presentation?.title, MeetingPromptText.noRoomTitle)
        XCTAssertTrue(
            presentation?.body.contains("13") ?? false,
            "the user is told how much room is left so they can act: \(presentation?.body ?? "nil")"
        )
    }

    /// The way past the warning is another deliberate click, not a timer and not a default.
    func testRecordAnywayIsASecondDeliberateClick() {
        let spy = Spy()
        let controller = makeController(freeBytes: 250_000_000, spy: spy)

        controller.offer(bundleID: "us.zoom.xos")
        controller.perform(.record)
        XCTAssertEqual(spy.starts, 0)

        controller.perform(.recordAnyway)

        XCTAssertEqual(spy.starts, 1)
        XCTAssertNil(controller.presentation)
    }

    /// With no room at all there is nothing to override, so the override is not offered.
    func testWithNoRoomAtAllThereIsNothingToOverride() {
        let spy = Spy()
        let controller = makeController(freeBytes: 200_000_000, spy: spy)

        controller.offer(bundleID: "us.zoom.xos")
        controller.perform(.record)

        XCTAssertEqual(controller.presentation?.actions, [.dismiss])
    }

    func testRecordingProceedsWhenThereIsRoomForAFullLecture() {
        let spy = Spy()
        let controller = makeController(freeBytes: 10_000_000_000, spy: spy)

        controller.offer(bundleID: "us.zoom.xos")
        controller.perform(.record)

        XCTAssertEqual(spy.starts, 1)
    }

    // MARK: - Failures while recording

    /// A disk that fills at minute 3 has to be visible at minute 3. Without this the user finds
    /// out at minute 92, when the lecture is already gone.
    func testAWriteFailureIsVisibleWhileTheRecordingIsStillRunning() {
        let spy = Spy()
        let controller = makeController(spy: spy)

        controller.showWriteFailure("The disk is full.")

        let presentation = controller.presentation
        XCTAssertNotNil(presentation)
        XCTAssertTrue(presentation?.actions.contains(.stopRecording) ?? false,
                      "the warning must offer the one action that saves what has been recorded")
        XCTAssertTrue(presentation?.body.contains("The disk is full.") ?? false)
    }

    func testStoppingFromTheWarningStopsTheRecording() {
        let spy = Spy()
        let controller = makeController(spy: spy)
        spy.recording = true
        controller.showWriteFailure("The disk is full.")

        controller.perform(.stopRecording)

        XCTAssertEqual(spy.stops, 1)
        XCTAssertNil(controller.presentation)
    }

    /// A warning about a recording in progress must not vanish by itself the way an offer does —
    /// the user may be looking at the lecture, not at the screen corner.
    func testAWarningDoesNotExpireOnItsOwn() {
        let spy = Spy()
        let controller = makeController(spy: spy)
        spy.recording = true

        controller.showWriteFailure("The disk is full.")
        controller.timeoutFired(generation: controller.generation)

        XCTAssertNotNil(controller.presentation)
    }

    // MARK: - Wording

    /// Not just the title: every word on the offer, buttons included, is read at a moment when
    /// nothing has been captured.
    func testNothingOnTheOfferClaimsCaptureHasBegun() {
        let spy = Spy()
        let controller = makeController(spy: spy)
        controller.offer(bundleID: "us.zoom.xos")

        guard let presentation = controller.presentation else {
            return XCTFail("no offer was presented")
        }
        for phrase in presentation.allText {
            let text = phrase.lowercased()
            XCTAssertFalse(text.contains("recording"), phrase)
            XCTAssertFalse(text.contains("capturing"), phrase)
            XCTAssertFalse(text.contains("is being"), phrase)
        }
    }
}
