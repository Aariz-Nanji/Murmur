import XCTest
@testable import MurmurKit

/// What the Mac's menu-bar popover shows, and when the manual Start recording is offered.
final class MenuBarPopoverTests: XCTestCase {

    private func inputs(
        recording: Bool = false, writeFailure: String? = nil, dictating: Bool = false,
        connected: Bool = true, model: PopoverSpeechModel = .ready,
        waiting: [QueuedCapture] = [], finishing: Bool = false
    ) -> PopoverInputs {
        PopoverInputs(
            isRecordingMeeting: recording, recordingWriteFailure: writeFailure, isDictating: dictating,
            isConnected: connected, speechModel: model, waiting: waiting,
            isFinishingTranscription: finishing
        )
    }

    private func queued(_ title: String = "Zoom call", needsTranscription: Bool = true) -> QueuedCapture {
        QueuedCapture(payload: CapturePayload(
            clientId: UUID(), type: .meeting, title: title,
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 2820,
            transcript: .notYetTranscribed
        ), needsTranscription: needsTranscription)
    }

    // MARK: - Which state

    func testIdleSaysReady() {
        let content = PopoverContent.of(inputs())
        XCTAssertEqual(content, .idle)
        XCTAssertEqual(content.badge, PopoverBadge(text: "Ready", mark: .readyDot))
    }

    func testRecordingWinsOverEverything() {
        let content = PopoverContent.of(
            inputs(recording: true, connected: false, model: .missing, waiting: [queued()])
        )
        XCTAssertEqual(content, .recording(writeFailure: nil))
        XCTAssertEqual(content.badge, PopoverBadge(text: "Recording", mark: .recordingDot))
    }

    /// A disk that stops taking the recording is said in the popover as well as the floating panel.
    func testARecordingThatIsNotReachingTheDiskCarriesTheReason() {
        let content = PopoverContent.of(inputs(recording: true, writeFailure: "The disk is full."))
        XCTAssertEqual(content, .recording(writeFailure: "The disk is full."))
        XCTAssertEqual(content.badge.text, "Recording")
    }

    func testWorkInFlightNamesEveryClassWithItsStages() {
        let content = PopoverContent.of(
            inputs(waiting: [queued("Zoom call"), queued("Teams call", needsTranscription: false)])
        )
        guard case .writingUp(let classes) = content else { return XCTFail("\(content)") }
        XCTAssertEqual(classes.map(\.title), ["Zoom call", "Teams call"])
        XCTAssertEqual(classes[0].strip.stages, [.done, .current, .pending, .pending])
        XCTAssertEqual(classes[1].strip.stages, [.done, .done, .current, .pending])
        XCTAssertEqual(content.badge, PopoverBadge(text: "Writing up 2", mark: .none))
    }

    func testAClassBeingTranscribedRightNowSaysSo() {
        let content = PopoverContent.of(inputs(waiting: [queued()], finishing: true))
        guard case .writingUp(let classes) = content else { return XCTFail("\(content)") }
        XCTAssertEqual(classes[0].strip.words, "Transcribing here…")
        XCTAssertFalse(classes[0].strip.needsAttention)
    }

    func testNotConnectedAndASpeechModelProblemAreSaidInWords() {
        XCTAssertEqual(PopoverContent.of(inputs(connected: false)), .notConnected)
        XCTAssertEqual(
            PopoverContent.notConnected.badge, PopoverBadge(text: "Not connected", mark: .hollowRing)
        )

        XCTAssertEqual(PopoverContent.of(inputs(model: .missing)), .speechModelMissing(reason: nil))
        XCTAssertEqual(
            PopoverContent.of(inputs(model: .failed("No network."))),
            .speechModelMissing(reason: "No network.")
        )
        XCTAssertEqual(
            PopoverContent.speechModelMissing(reason: nil).badge,
            PopoverBadge(text: "Speech model missing", mark: .hollowRing)
        )
    }

    /// Not connected is the thing to fix first: nothing recorded here can be written up without it.
    func testNotConnectedIsSaidBeforeASpeechModelProblem() {
        XCTAssertEqual(PopoverContent.of(inputs(connected: false, model: .missing)), .notConnected)
    }

    func testAModelOnItsWayIsNotAnError() {
        let content = PopoverContent.of(inputs(model: .preparing("Downloading model (3 of 12 files)…")))
        XCTAssertEqual(content, .gettingSpeechModel(detail: "Downloading model (3 of 12 files)…"))
        XCTAssertEqual(content.badge, PopoverBadge(text: "Getting the speech model", mark: .hollowRing))
    }

    // MARK: - The manual start (user decision)

    func testManualStartIsOfferedWheneverNothingIsUsingTheMicrophone() {
        XCTAssertNil(PopoverContent.startRecordingRefusal(inputs()))
        XCTAssertNil(PopoverContent.startRecordingRefusal(inputs(connected: false)), "recordings wait on this Mac")
        XCTAssertNil(PopoverContent.startRecordingRefusal(inputs(model: .missing)), "the recording is still saved")
        XCTAssertNil(PopoverContent.startRecordingRefusal(inputs(waiting: [queued()])))
    }

    func testManualStartIsRefusedWithAReasonWhileRecordingOrDictating() {
        XCTAssertEqual(
            PopoverContent.startRecordingRefusal(inputs(recording: true)), "Murmur is already recording."
        )
        XCTAssertEqual(
            PopoverContent.startRecordingRefusal(inputs(dictating: true)), "Finish dictating first."
        )
    }

    // MARK: - Brand rules in the words

    private var everyString: [String] {
        [
            PopoverText.title, PopoverText.dictationHint(hotkey: "Right ⌥"), PopoverText.dictationDetail,
            PopoverText.offerExplanation, PopoverText.startRecording, PopoverText.startRecordingDetail,
            PopoverText.needsScreenRecording, PopoverText.screenRecordingNeedsRestart,
            PopoverText.recordingSource(appName: "Zoom"), PopoverText.recordingSource(appName: nil),
            PopoverText.recordingInputs, PopoverText.durability, PopoverText.stopAndSave,
            PopoverText.writingUpLead, PopoverText.notConnectedBody, PopoverText.connectThisMac,
            PopoverText.speechModelMissingTitle, PopoverText.speechModelMissingBody(reason: "No network."),
            PopoverText.speechModelMissingBody(reason: nil), PopoverText.tryAgain,
            PopoverText.gettingSpeechModelBody, PopoverText.openLibrary, PopoverText.startRecordingInputs,
            PopoverText.recordingMeta(started: "Started 09:10"), PopoverText.recordingMeta(started: nil),
        ] + [
            PopoverContent.idle, .notConnected, .speechModelMissing(reason: nil),
            .recording(writeFailure: nil), .gettingSpeechModel(detail: ""), .writingUp([]),
        ].map(\.badge.text)
    }

    func testNoPopoverStringMakesAPrivacyPromise() {
        for text in everyString {
            for phrase in PrivacyCopy.bannedPhrases {
                XCTAssertFalse(text.lowercased().contains(phrase), "“\(phrase)” in: \(text)")
            }
        }
    }

    func testNoPopoverStringShowsAPercentage() {
        for text in everyString { XCTAssertFalse(text.contains("%"), text) }
    }

    /// The idle popover is read before anything records, so it must not read as if something is.
    func testTheIdlePopoverDoesNotSayAnythingIsRecording() {
        for text in [PopoverText.offerExplanation, PopoverText.startRecordingDetail, PopoverText.dictationDetail] {
            XCTAssertFalse(text.lowercased().contains("is recording"), text)
            XCTAssertFalse(text.lowercased().contains("recording now"), text)
        }
        XCTAssertTrue(PopoverText.offerExplanation.contains("never starts"), PopoverText.offerExplanation)
    }

    func testTheRecordingStartTimeIsAClockTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let started = Date(timeIntervalSince1970: 9 * 3600 + 5 * 60)
        XCTAssertEqual(
            PopoverText.started(at: started, calendar: calendar, locale: Locale(identifier: "en_GB")),
            "Started 09:05"
        )
    }

    func testTheTimerIsMinutesAndSecondsThenHours() {
        XCTAssertEqual(PopoverText.timer(0), "0:00")
        XCTAssertEqual(PopoverText.timer(83), "1:23")
        XCTAssertEqual(PopoverText.timer(3_725), "1:02:05")
    }

    // MARK: - Recent lectures

    private func capture(
        _ id: String, status: String = "ready", hasNotes: Bool = true, folder: String?
    ) -> CaptureSummary {
        CaptureSummary(
            id: id, type: .lecture, title: "Lecture \(id)",
            startedAt: Date(timeIntervalSince1970: 9 * 3600 + 5 * 60), durationSeconds: 3120,
            status: status, hasNotes: hasNotes, folderId: folder
        )
    }

    /// The folder owns the colour, an unfiled lecture is lilac (`.none`), and only lectures whose
    /// notes can be read are shown: two of them, in the order the server gave.
    func testRecentCardsAreTheFirstTwoReadableLecturesInTheirFoldersColour() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let cards = PopoverRecent.pick(
            from: [
                capture("a", status: "generating", hasNotes: false, folder: "f1"),
                capture("b", folder: "f1"),
                capture("c", folder: nil),
                capture("d", folder: "f1"),
            ],
            folders: [Folder(
                id: "f1", name: "Calculus", tint: .slate, captureCount: 3,
                createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0)
            )],
            now: Date(timeIntervalSince1970: 12 * 3600), calendar: calendar,
            locale: Locale(identifier: "en_GB")
        )
        XCTAssertEqual(cards.map(\.id), ["b", "c"])
        XCTAssertEqual(cards.map(\.tint), [.slate, .none])
        XCTAssertEqual(cards[0].meta, "Today · 09:05 · 52 min")
        XCTAssertEqual(cards[0].metaLines, ["Today · 09:05", "52 min"])
        // The board's card carries when it was and nothing else.
        XCTAssertEqual(cards[0].when, "Today · 09:05")
    }

    // MARK: - The boards' words

    func testTheIdlePopoverSaysAMissedCallCanBeStartedByHand() {
        XCTAssertEqual(
            PopoverText.offerExplanation,
            "Murmur offers to record when a call starts. It never starts on its own. Missed one? Start it yourself."
        )
        XCTAssertEqual(PopoverText.startRecordingInputs, "Mac audio + mic")
    }

    func testTheRecordingPanelSaysWhenItStartedAndWhatItHears() {
        XCTAssertEqual(PopoverText.recordingInputs, "Mac audio and your mic")
        XCTAssertEqual(
            PopoverText.recordingMeta(started: "Started 09:10"), "Started 09:10 · Mac audio and your mic"
        )
        XCTAssertEqual(PopoverText.recordingMeta(started: nil), "Mac audio and your mic")
    }

    func testNotConnectedSaysWhatStillWorks() {
        XCTAssertEqual(
            PopoverText.notConnectedBody,
            "Recordings and dictation work now. Recordings wait safely on this Mac and upload for notes once it's connected."
        )
    }
}
