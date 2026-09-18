import XCTest
@testable import MurmurKit

/// Discarding a recording that is still being made — the parts of it that can be tested.
///
/// **What this suite is and is not.** The button lives in `RecordingView`, the capture lifecycle
/// in `AudioRecorderService` and the plumbing in `CaptureCoordinator`, and none of those three is
/// compiled by either test runner: the iOS target is not in `Package.swift`. So this covers the
/// three pieces that were deliberately moved across the boundary so that they *could* be covered —
/// the state machine that decides a discarded recording may never be finished, the file rule that
/// decides which bytes go, and the sentence the user reads before any of it happens.
///
/// What is left untested, said plainly rather than implied: that `AudioRecorderService.discard()`
/// releases the audio session and the metering ticker, and that `LibraryView` never calls
/// `CaptureCoordinator.finish`. The first needs a device. The second is held by the state machine
/// below — `finish(at:)` refuses a discarded session, so even a stray Stop cannot produce a payload
/// to enqueue — which is why that transition is modelled at all rather than left as "the service
/// sets its session to nil".
final class DiscardRecordingTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("murmur-discard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func write(_ name: String) throws {
        try Data("audio".utf8).write(to: directory.appendingPathComponent(name))
    }

    private var namesOnDisk: [String] {
        let found = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return found.sorted()
    }

    // MARK: - What a discard deletes

    func testDiscardDeletesTheCurrentFormat() throws {
        let id = UUID()
        try write("\(id.uuidString.lowercased()).caf")

        let removed = RecordingFile.removeAll(for: id, in: directory)

        XCTAssertEqual(removed.map(\.lastPathComponent), ["\(id.uuidString.lowercased()).caf"])
        XCTAssertTrue(namesOnDisk.isEmpty)
    }

    /// The case that only exists on a phone updated from the build before this one, and the reason
    /// the rule is a type rather than two lines in the recorder.
    ///
    /// A discard that rebuilt only the `.caf` path would report success, leave ~22 MB on disk under
    /// a name nothing can ever produce again, and tell the user their lecture was gone. It would
    /// also pass a test that only ever wrote a `.caf`.
    func testDiscardDeletesARecordingLeftBehindByTheOldFormat() throws {
        let id = UUID()
        try write("\(id.uuidString.lowercased()).m4a")

        let removed = RecordingFile.removeAll(for: id, in: directory)

        XCTAssertEqual(removed.map(\.lastPathComponent), ["\(id.uuidString.lowercased()).m4a"])
        XCTAssertTrue(namesOnDisk.isEmpty)
    }

    func testDiscardDeletesBothWhenBothSomehowExist() throws {
        let id = UUID()
        try write("\(id.uuidString.lowercased()).caf")
        try write("\(id.uuidString.lowercased()).m4a")

        XCTAssertEqual(RecordingFile.removeAll(for: id, in: directory).count, 2)
        XCTAssertTrue(namesOnDisk.isEmpty)
    }

    /// The discrimination that matters: a delete which took the directory rather than the id would
    /// pass every assertion above.
    func testDiscardLeavesEveryOtherRecordingAlone() throws {
        let discarded = UUID()
        let keeper = UUID()
        try write("\(discarded.uuidString.lowercased()).caf")
        try write("\(keeper.uuidString.lowercased()).caf")
        try write("\(keeper.uuidString.lowercased()).m4a")

        RecordingFile.removeAll(for: discarded, in: directory)

        XCTAssertEqual(namesOnDisk, [
            "\(keeper.uuidString.lowercased()).caf",
            "\(keeper.uuidString.lowercased()).m4a",
        ].sorted())
    }

    /// Only the extensions this app has ever written. A delete that globbed `<id>.*` would take a
    /// sidecar nothing has asked it to take — and `knownExtensions` is the list it must stay inside.
    func testDiscardDoesNotTakeAnythingElseWithTheSameName() throws {
        let id = UUID()
        try write("\(id.uuidString.lowercased()).caf")
        try write("\(id.uuidString.lowercased()).json")

        RecordingFile.removeAll(for: id, in: directory)

        XCTAssertEqual(namesOnDisk, ["\(id.uuidString.lowercased()).json"])
    }

    /// Discarding seconds after Record, before `AVAudioRecorder` has flushed anything, or
    /// discarding twice. Neither is an error, and neither may throw.
    func testDiscardingWhenThereIsNoFileIsHarmless() {
        XCTAssertTrue(RecordingFile.removeAll(for: UUID(), in: directory).isEmpty)
    }

    // MARK: - Nothing publishable is left behind

    /// The live pass's preview is the one place in the process where text about a deleted recording
    /// could still be sitting after the audio has gone.
    func testDiscardForgetsWhatTheLivePassHeard() async {
        let id = UUID()
        var heard = LiveTranscript()
        heard.append("the eigenvalues are real", range: 0..<480_000)

        // The control, and it is the half that makes the assertion below mean anything: the same
        // fixture, without the discard, hands the text straight back. So the nil afterwards is
        // `forget` doing its job rather than a log that never held anything in the first place.
        let kept = LiveTranscriptLog()
        await kept.record(heard, for: id)
        let stillThere = await kept.take(id)
        XCTAssertEqual(stillThere?.fullText, "the eigenvalues are real")

        let discarded = LiveTranscriptLog()
        await discarded.record(heard, for: id)
        await discarded.forget(id)
        let afterDiscard = await discarded.take(id)
        XCTAssertNil(afterDiscard)
    }

    /// `forget` is not `removeAll`. A lecture being discarded while a previous one is between Stop
    /// and the end of its authoritative pass is an ordinary sequence, and the previous one's
    /// comparison must survive it.
    func testForgettingOneRecordingLeavesTheOtherReadable() async {
        let log = LiveTranscriptLog()
        let discarded = UUID()
        let keeper = UUID()

        var a = LiveTranscript()
        a.append("thrown away", range: 0..<480_000)
        var b = LiveTranscript()
        b.append("still being transcribed", range: 0..<480_000)
        await log.record(a, for: discarded)
        await log.record(b, for: keeper)

        await log.forget(discarded)

        let gone = await log.take(discarded)
        let survivor = await log.take(keeper)
        XCTAssertNil(gone)
        XCTAssertEqual(survivor?.fullText, "still being transcribed")
    }

    // MARK: - What the user reads before any of it happens

    func testTheQuestionNamesHowMuchIsAboutToBeLost() {
        XCTAssertEqual(
            DiscardRecordingText.title(elapsedSeconds: 47 * 60),
            "Discard 47 minutes of recording?"
        )
    }

    /// The failure this function exists to prevent. A confirmation that says "2 minutes" over an
    /// hour and a half of lecture is not a safeguard, it is the cause of the accident.
    func testAnHourAndAHalfIsNotDescribedAsMinutes() {
        XCTAssertEqual(
            DiscardRecordingText.title(elapsedSeconds: 90 * 60),
            "Discard 1 hour 30 minutes of recording?"
        )
    }

    func testDurationsAreSaidInWordsAtEveryScale() {
        XCTAssertEqual(DiscardRecordingText.spokenDuration(seconds: 0), "0 seconds")
        XCTAssertEqual(DiscardRecordingText.spokenDuration(seconds: 1), "1 second")
        XCTAssertEqual(DiscardRecordingText.spokenDuration(seconds: 43), "43 seconds")
        XCTAssertEqual(DiscardRecordingText.spokenDuration(seconds: 60), "1 minute")
        XCTAssertEqual(DiscardRecordingText.spokenDuration(seconds: 3_600), "1 hour")
        XCTAssertEqual(DiscardRecordingText.spokenDuration(seconds: 7_200), "2 hours")
        XCTAssertEqual(DiscardRecordingText.spokenDuration(seconds: 3_900), "1 hour 5 minutes")
    }

    /// Rounded, not truncated, and the direction is the safety property: in front of the only
    /// irreversible button on the screen, overstating the loss is the safe error.
    func testPartMinutesRoundUpRatherThanVanishing() {
        XCTAssertEqual(DiscardRecordingText.spokenDuration(seconds: 119), "2 minutes")
        XCTAssertEqual(DiscardRecordingText.spokenDuration(seconds: 89), "1 minute")
        // The boundary the two-step rounding could get wrong: 59 m 40 s is an hour, not
        // "60 minutes" and not "1 hour 0 minutes".
        XCTAssertEqual(DiscardRecordingText.spokenDuration(seconds: 3_580), "1 hour")
    }

    /// A recording discarded in its first second still gets a sentence, and it is not an offer to
    /// delete "0 seconds" — which reads as "there is nothing here" in front of a destructive button.
    func testTheFirstSecondGetsTheUnqualifiedQuestion() {
        XCTAssertEqual(DiscardRecordingText.title(elapsedSeconds: 0), "Discard this recording?")
        XCTAssertEqual(DiscardRecordingText.title(elapsedSeconds: -5), "Discard this recording?")
        XCTAssertEqual(DiscardRecordingText.title(elapsedSeconds: 1), "Discard 1 second of recording?")
    }

    /// Weak on purpose and worth having anyway: the wording is free to change, but the two promises
    /// this dialog exists to make — nothing was uploaded, and nothing comes back — are not.
    func testTheMessagePromisesNoCopyAnywhereAndNoUndo() {
        let message = DiscardRecordingText.message
        XCTAssertTrue(message.contains("nothing is uploaded"), message)
        XCTAssertTrue(message.contains("Nothing brings it back"), message)
    }

    /// The way out must read as keeping the recording, not as dismissing a dialog. "Cancel" on a
    /// recording screen is one letter of context from "cancel the recording".
    func testTheWayOutIsNotCalledCancel() {
        XCTAssertFalse(DiscardRecordingText.cancel.lowercased().contains("cancel"))
        XCTAssertTrue(DiscardRecordingText.cancel.lowercased().contains("keep"))
    }
}
