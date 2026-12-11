import AVFoundation
import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// Where the tests keep their recordings: a temporary directory, never the installed app's.
///
/// `MeetingAudioFile.directory()` is the folder the real Murmur adopts orphans from at launch, so
/// a fixture left there by a test that hung is an empty class in someone's library.
enum TestRecordings {
    static let directory: URL = {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MurmurTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    static func url(for id: UUID = UUID()) -> URL {
        MeetingAudioFile.url(for: id, in: directory)
    }
}

/// The guard on the installed app's recordings folder is armed in this process, and the fixtures
/// are nowhere near it.
final class TestRecordingsIsolationTests: XCTestCase {

    /// `MeetingAudioFile.directory()` traps when this is true, before creating anything: a test
    /// that reaches the real folder stops the run instead of writing beside real recordings.
    func testResolvingTheInstalledAppsFolderIsRefusedUnderTest() {
        XCTAssertTrue(MeetingAudioFile.isRunningUnderXCTest)
    }

    func testFixturesAreOutsideTheInstalledAppsFolder() {
        let production = MeetingAudioFile.productionDirectory.standardizedFileURL.path
        let applicationSupport = (production as NSString).deletingLastPathComponent
        let fixture = TestRecordings.url().standardizedFileURL.path
        XCTAssertFalse(fixture.hasPrefix(applicationSupport + "/"), fixture)
    }

    /// A recorder under test is given its folder; it does not go and find the real one, even on
    /// the path where it really starts.
    @MainActor
    func testATestRecorderWritesWhereItIsTold() async throws {
        final class SilentSystemAudio: MeetingSystemAudio, @unchecked Sendable {
            var onSamples: (([Float]) -> Void)?
            func start() async throws {}
            func stop() async {}
        }
        let recorder = MeetingRecorder(
            makeSystemAudio: { SilentSystemAudio() },
            recordingsDirectory: { TestRecordings.directory }
        )
        try await recorder.start(captureMicrophone: false)
        let stopped = await recorder.stop()
        let url = try XCTUnwrap(stopped)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path,
                       TestRecordings.directory.standardizedFileURL.path)
    }
}

final class MeetingRecorderTests: XCTestCase {

    // MARK: - The file on disk

    /// A 92-minute lecture is ~176 MB of 16 kHz Float32. Dictation accumulates in memory because
    /// it is capped at five minutes; a meeting cannot.
    ///
    /// Each append is checked against a *separate* reader opened while the writer is still live,
    /// so the assertion is about audio having reached the disk at that moment — not merely about
    /// the total that shows up once everything is over. An implementation that buffered in memory
    /// and wrote on close would read back 0 on the first check.
    func testWritesToDiskAsItGoesRatherThanAccumulating() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let file = try MeetingAudioFile.open(at: url)
        try file.append([Float](repeating: 0.5, count: 16_000))
        XCTAssertEqual(try AVAudioFile(forReading: url).length, 16_000,
                       "the first second must be on disk before the second one is handed over")

        try file.append([Float](repeating: 0.25, count: 16_000))
        XCTAssertEqual(try AVAudioFile(forReading: url).length, 32_000)

        file.close()

        let read = try AVAudioFile(forReading: url)
        XCTAssertEqual(read.length, 32_000)
        XCTAssertEqual(read.processingFormat.sampleRate, AudioFormat.sampleRate)
        XCTAssertEqual(read.processingFormat.channelCount, 1)
    }

    /// The whole point of the format. An unfinished .m4a has no moov atom and decodes to
    /// nothing, which is how the iPhone lost four lectures.
    func testAFileIsReadableBeforeItIsClosed() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let file = try MeetingAudioFile.open(at: url)
        try file.append([Float](repeating: 0.5, count: 16_000))
        // Deliberately NOT closed — this is the crash case.

        let read = try AVAudioFile(forReading: url)
        XCTAssertGreaterThan(read.length, 0, "a killed recording must still be readable")
        file.close()
    }

    /// `close()` is the durability boundary, so it has to be safe to call from teardown paths
    /// that cannot know whether it already ran.
    func testClosingTwiceIsHarmlessAndAppendingAfterwardsIsRefused() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let file = try MeetingAudioFile.open(at: url)
        try file.append([Float](repeating: 0.5, count: 800))
        file.close()
        file.close()

        XCTAssertThrowsError(try file.append([Float](repeating: 0.5, count: 800)),
                             "a closed file must refuse audio rather than lose it silently")
        XCTAssertEqual(try AVAudioFile(forReading: url).length, 800)
    }

    func testTheExtensionIsCaf() {
        XCTAssertEqual(TestRecordings.url().pathExtension, "caf")
    }

    // MARK: - Aligning two live sources

    /// The core of the problem. ScreenCaptureKit and the microphone tap deliver on different
    /// threads, at different cadences, in different chunk sizes. Summing whatever two chunks
    /// happen to be in hand writes the system's chunk unmixed and then the microphone's chunks
    /// after it — 2,000 frames of smeared audio where there should be 1,000 aligned ones.
    func testChunksOfDifferentSizesStaySampleAligned() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: true)
        mixer.appendSystem([Float](repeating: 0.5, count: 1_000))
        mixer.waitForPendingWrites()
        mixer.appendMicrophone([Float](repeating: 0.25, count: 500))
        mixer.waitForPendingWrites()
        mixer.appendMicrophone([Float](repeating: 0.25, count: 500))
        try mixer.finish()

        let samples = try Self.samples(of: url)
        XCTAssertEqual(samples.count, 1_000)
        for (index, sample) in samples.enumerated() {
            XCTAssertEqual(sample, 0.75, accuracy: 0.0001, "frame \(index)")
        }
    }

    /// Nothing is written until both sources have covered it, so a microphone chunk that arrives
    /// late still lands under the system audio it was spoken over rather than after it.
    func testSystemAudioIsHeldUntilTheMicrophoneHasCoveredIt() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: true)
        mixer.appendSystem([Float](repeating: 0.5, count: 400))
        mixer.waitForPendingWrites()
        XCTAssertEqual(mixer.framesWritten, 0, "there is no microphone audio to mix it with yet")

        mixer.appendMicrophone([Float](repeating: 0.25, count: 100))
        mixer.waitForPendingWrites()
        XCTAssertEqual(mixer.framesWritten, 100)

        try mixer.finish()
        XCTAssertEqual(try Self.samples(of: url).count, 400)
    }

    /// The case that decides whether a stall costs alignment permanently.
    ///
    /// The microphone delivers a little, then stalls long enough to overflow the lead tolerance
    /// — so some of its span is written with silence standing in for it — and then comes back.
    /// Its returning audio must land at the position the padding advanced the timeline to. If a
    /// stall left the two streams offset from each other, every later sample would sit at the
    /// wrong moment and a second stall would double the error.
    func testAudioAfterAStallLandsWhereTheSilenceLeftOff() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: true)
        let stall = MeetingMixer.maxLeadFrames
        let before = 100

        // 100 frames of microphone, then three seconds of system audio with nothing to mix into
        // most of it.
        mixer.appendMicrophone([Float](repeating: 0.25, count: before))
        mixer.appendSystem([Float](repeating: 0.5, count: 48_000))
        mixer.waitForPendingWrites()

        // Everything past the tolerance is released: mixed where the microphone reached, system
        // alone after that.
        let released = 48_000 - stall
        XCTAssertEqual(mixer.framesWritten, released)

        // The microphone returns and covers the rest.
        mixer.appendMicrophone([Float](repeating: 0.25, count: 48_000 - released))
        try mixer.finish()

        let samples = try Self.samples(of: url)
        XCTAssertEqual(samples.count, 48_000)
        XCTAssertEqual(samples[0], 0.75, accuracy: 0.0001, "the microphone was present here")
        XCTAssertEqual(samples[before - 1], 0.75, accuracy: 0.0001)
        XCTAssertEqual(samples[before], 0.5, accuracy: 0.0001, "the stall starts here")
        XCTAssertEqual(samples[released - 1], 0.5, accuracy: 0.0001, "the stall ends here")
        XCTAssertEqual(samples[released], 0.75, accuracy: 0.0001,
                       "returning microphone audio must resume exactly where the silence ended")
        XCTAssertEqual(samples[47_999], 0.75, accuracy: 0.0001)
    }

    /// Repeated stalls must not compound. If each one left a residual offset, the third would be
    /// three times as wrong as the first.
    func testRepeatedStallsDoNotCompound() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: true)
        for round in 1...3 {
            mixer.appendMicrophone([Float](repeating: 0.25, count: 100))
            mixer.appendSystem([Float](repeating: 0.5, count: 48_000))
            mixer.waitForPendingWrites()

            // The lag behind the leading source is a *constant* — one tolerance, never one per
            // stall. A residual offset left by each stall would show up here as a shortfall
            // growing by the same amount every round.
            XCTAssertEqual(mixer.framesWritten, round * 48_000 - MeetingMixer.maxLeadFrames,
                           "stall \(round) left the streams further apart than stall \(round - 1)")
        }
        try mixer.finish()

        // Three seconds of system audio three times over, nothing gained and nothing lost.
        XCTAssertEqual(try Self.samples(of: url).count, 3 * 48_000)
    }

    /// A source that stops delivering must not hold the recording hostage, and must not let the
    /// other source's backlog grow without bound — 90 minutes of held-back audio is the very
    /// in-memory accumulation this recorder exists to avoid.
    func testAStalledSourceDoesNotStallTheRecording() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: true)
        let seconds = 3
        let total = Int(AudioFormat.sampleRate) * seconds
        mixer.appendSystem([Float](repeating: 0.5, count: total))
        mixer.waitForPendingWrites()

        XCTAssertEqual(mixer.framesWritten, total - MeetingMixer.maxLeadFrames,
                       "everything beyond the stall tolerance should already be on disk")

        try mixer.finish()
        let samples = try Self.samples(of: url)
        XCTAssertEqual(samples.count, total, "the tail is flushed, silence standing in for the mic")
        XCTAssertEqual(samples.first ?? 0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(samples.last ?? 0, 0.5, accuracy: 0.0001)
    }

    /// With the setting off there is no second source to wait for, so system audio goes straight
    /// through. Waiting for a microphone that will never speak would delay every write by the
    /// full stall tolerance.
    func testWithoutTheMicrophoneSystemAudioIsWrittenImmediately() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: false)
        mixer.appendSystem([Float](repeating: 0.5, count: 320))
        mixer.waitForPendingWrites()
        XCTAssertEqual(mixer.framesWritten, 320)

        try mixer.finish()
        XCTAssertEqual(try Self.samples(of: url), [Float](repeating: 0.5, count: 320))
    }

    /// Writing the microphone off must not throw away what it already delivered. Up to the full
    /// stall tolerance can be sitting in its buffer at that moment — two seconds of the user's
    /// question, discarded at the exact moment the app decides the microphone is gone.
    func testWritingOffTheMicrophoneKeepsTheAudioItAlreadyDelivered() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: true)
        mixer.appendMicrophone([Float](repeating: 0.25, count: 100))
        mixer.appendSystem([Float](repeating: 0.5, count: 50))
        mixer.waitForPendingWrites()
        XCTAssertEqual(mixer.framesWritten, 50, "only the span the system has covered so far")

        mixer.microphoneWillNotArrive()
        try mixer.finish()

        let samples = try Self.samples(of: url)
        XCTAssertEqual(samples.count, 100, "the microphone's remaining 50 frames were dropped")
        XCTAssertEqual(samples[0], 0.75, accuracy: 0.0001)
        XCTAssertEqual(samples[49], 0.75, accuracy: 0.0001)
        XCTAssertEqual(samples[50], 0.25, accuracy: 0.0001, "microphone alone past the system's end")
        XCTAssertEqual(samples[99], 0.25, accuracy: 0.0001)
    }

    /// A microphone written off after one failed device change can come back on the next one.
    ///
    /// If being written off were a one-way latch, the revived tap would feed a buffer the drain
    /// no longer reads: ~345 MB of growth over 90 minutes *and* the user's voice silently absent
    /// from the whole lecture. While it is out of the mix its audio is dropped, not queued.
    func testAMicrophoneThatComesBackIsMixedAgain() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: true)
        mixer.appendMicrophone([Float](repeating: 0.25, count: 100))
        mixer.appendSystem([Float](repeating: 0.5, count: 100))
        mixer.waitForPendingWrites()
        XCTAssertEqual(mixer.framesWritten, 100)

        mixer.microphoneWillNotArrive()
        // A tap still firing after it was written off. Deliberately a different amplitude: if it
        // were queued rather than dropped it would resurface later as 0.5 + 0.5 clamped to 1.0.
        mixer.appendMicrophone([Float](repeating: 0.5, count: 200))
        mixer.appendSystem([Float](repeating: 0.5, count: 200))
        mixer.waitForPendingWrites()
        XCTAssertEqual(mixer.framesWritten, 300, "system audio must not wait for a dead microphone")

        mixer.microphoneDidResume()
        mixer.appendSystem([Float](repeating: 0.5, count: 300))
        mixer.appendMicrophone([Float](repeating: 0.25, count: 300))
        try mixer.finish()

        let samples = try Self.samples(of: url)
        XCTAssertEqual(samples.count, 600)
        XCTAssertEqual(samples[0], 0.75, accuracy: 0.0001, "mixed before the microphone died")
        XCTAssertEqual(samples[100], 0.5, accuracy: 0.0001, "system alone while it was gone")
        XCTAssertEqual(samples[299], 0.5, accuracy: 0.0001)
        XCTAssertEqual(samples[300], 0.75, accuracy: 0.0001,
                       "mixed again once it came back, and not against stale audio")
        XCTAssertEqual(samples[599], 0.75, accuracy: 0.0001)
    }

    /// Summing two loud sources exceeds 1.0 constantly; a wrapped sample is a click the
    /// recogniser hears as a consonant. `AudioMix.sum` clamps, and the mixer must be using it
    /// rather than adding the two streams itself.
    func testLoudSourcesAreClampedNotWrapped() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: true)
        mixer.appendSystem([Float](repeating: 0.9, count: 256))
        mixer.appendMicrophone([Float](repeating: 0.8, count: 256))
        try mixer.finish()

        XCTAssertEqual(try Self.samples(of: url), [Float](repeating: 1.0, count: 256))
    }

    /// Two threads, one file. The point of the serial queue underneath is that this cannot
    /// interleave into a corrupt write or a lost chunk.
    func testConcurrentDeliveryFromBothSourcesLosesNothing() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: true)
        // 100 × 160 frames is one second per source, comfortably inside the stall tolerance, so
        // however unevenly the two threads are scheduled neither can ever get far enough ahead
        // to have silence written for the other. Every frame must therefore be a true mix.
        let chunks = 100
        let chunk = 160
        let group = DispatchGroup()
        for source in 0..<2 {
            DispatchQueue.global().async(group: group) {
                for _ in 0..<chunks {
                    if source == 0 {
                        mixer.appendSystem([Float](repeating: 0.5, count: chunk))
                    } else {
                        mixer.appendMicrophone([Float](repeating: 0.25, count: chunk))
                    }
                }
            }
        }
        group.wait()
        try mixer.finish()

        let samples = try Self.samples(of: url)
        XCTAssertEqual(samples.count, chunks * chunk)
        XCTAssertEqual(samples.allSatisfy { abs($0 - 0.75) < 0.0001 }, true,
                       "every frame should be a mix of both sources, whatever order they arrived in")
    }

    /// The HUD reads seconds, and the number has to come from audio that actually reached the
    /// file rather than from a wall clock that keeps ticking after capture has died.
    func testElapsedCountsWhatWasWritten() throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: false)
        mixer.appendSystem([Float](repeating: 0, count: 8_000))
        mixer.waitForPendingWrites()
        XCTAssertEqual(mixer.elapsed, 0.5, accuracy: 0.0001)
        try mixer.finish()
    }

    // MARK: - Helpers

    /// Reads the whole file back.
    ///
    /// The loop is not decoration. `AVAudioFile.read(into:)` fills *at most* one internal block
    /// however large the buffer is, so a single call silently truncates anything past ~1,024
    /// frames — which reads as "the recorder dropped audio" when nothing of the sort happened.
    private static func samples(of url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_192)
        else { return [] }

        var result: [Float] = []
        result.reserveCapacity(Int(file.length))
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { break }
            result.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        return result
    }
}

/// `MeetingRecorder` itself needs a microphone and Screen Recording access, so what can be
/// checked without them is its resting state — which matters more than it sounds. Murmur must
/// never start a recording on its own; constructing the recorder is not consent.
@MainActor
final class MeetingRecorderStateTests: XCTestCase {

    func testANewRecorderIsNotRecording() {
        let recorder = MeetingRecorder()
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(recorder.elapsed, 0)
        XCTAssertEqual(recorder.level, 0)
    }

    /// Stopping something that was never started is what a stale menu item or a double-press
    /// does. It must not throw, and it must not leave a zero-length file behind claiming to be
    /// a lecture.
    func testStoppingWithoutStartingReturnsNothing() async {
        let recorder = MeetingRecorder()
        let url = await recorder.stop()
        XCTAssertNil(url)
    }
}
