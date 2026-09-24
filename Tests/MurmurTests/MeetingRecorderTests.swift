import AVFoundation
import XCTest
@testable import MurmurCore
@testable import MurmurKit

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
        let url = MeetingAudioFile.url(for: UUID())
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
        let url = MeetingAudioFile.url(for: UUID())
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
        let url = MeetingAudioFile.url(for: UUID())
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
        XCTAssertEqual(MeetingAudioFile.url(for: UUID()).pathExtension, "caf")
    }

    // MARK: - Aligning two live sources

    /// The core of the problem. ScreenCaptureKit and the microphone tap deliver on different
    /// threads, at different cadences, in different chunk sizes. Summing whatever two chunks
    /// happen to be in hand writes the system's chunk unmixed and then the microphone's chunks
    /// after it — 2,000 frames of smeared audio where there should be 1,000 aligned ones.
    func testChunksOfDifferentSizesStaySampleAligned() throws {
        let url = MeetingAudioFile.url(for: UUID())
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
        let url = MeetingAudioFile.url(for: UUID())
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

    /// A source that stops delivering must not hold the recording hostage, and must not let the
    /// other source's backlog grow without bound — 90 minutes of held-back audio is the very
    /// in-memory accumulation this recorder exists to avoid.
    func testAStalledSourceDoesNotStallTheRecording() throws {
        let url = MeetingAudioFile.url(for: UUID())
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
        let url = MeetingAudioFile.url(for: UUID())
        defer { try? FileManager.default.removeItem(at: url) }

        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: false)
        mixer.appendSystem([Float](repeating: 0.5, count: 320))
        mixer.waitForPendingWrites()
        XCTAssertEqual(mixer.framesWritten, 320)

        try mixer.finish()
        XCTAssertEqual(try Self.samples(of: url), [Float](repeating: 0.5, count: 320))
    }

    /// Summing two loud sources exceeds 1.0 constantly; a wrapped sample is a click the
    /// recogniser hears as a consonant. `AudioMix.sum` clamps, and the mixer must be using it
    /// rather than adding the two streams itself.
    func testLoudSourcesAreClampedNotWrapped() throws {
        let url = MeetingAudioFile.url(for: UUID())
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
        let url = MeetingAudioFile.url(for: UUID())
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
        let url = MeetingAudioFile.url(for: UUID())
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
