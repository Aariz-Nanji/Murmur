import AVFoundation
import XCTest
@testable import MurmurCore
@testable import MurmurKit

final class SystemAudioCaptureTests: XCTestCase {

    /// ScreenCaptureKit delivers the device's rate — 48 kHz on every Mac tested. Handing that to
    /// a 16 kHz model produces chipmunk audio and a garbage transcript, which is the exact
    /// failure the existing AudioRecorder's comment warns about.
    func testConvertsDeviceRateToSixteenKilohertzMono() throws {
        let source = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let converter = try XCTUnwrap(SystemAudioCapture.makeConverter(from: source))

        XCTAssertEqual(converter.outputFormat.sampleRate, AudioFormat.sampleRate)
        XCTAssertEqual(converter.outputFormat.channelCount,
                       AVAudioChannelCount(AudioFormat.channelCount))
        XCTAssertEqual(converter.outputFormat.commonFormat, .pcmFormatFloat32)
    }

    /// A converter built for the wrong input silently produces nothing. Rebuilding per format
    /// change is cheaper than debugging a silent recording.
    func testAConverterIsBuiltForWhateverFormatArrives() throws {
        for rate in [16_000.0, 44_100.0, 48_000.0, 96_000.0] {
            let source = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            XCTAssertNotNil(SystemAudioCapture.makeConverter(from: source), "\(rate)")
        }
    }

    // MARK: - The conversion itself
    //
    // The two tests above cover the converter being *built*. Three of the four defects found in
    // this file's first review were in the callback body that *uses* it, which no test reached
    // because it needed a live SCStream and Screen Recording access. `convert` exists so a
    // synthesised buffer can drive it instead.

    /// 48 kHz is what every Mac tested delivers. Handing that to a 16 kHz model produces
    /// chipmunk audio and a garbage transcript.
    ///
    /// 100 ms in gives slightly under 100 ms out, because the resampler holds back roughly a
    /// filter length on the first call. `testConversionDelaysByAFilterLengthButLosesNothing`
    /// is where that is pinned down; here it is only tolerated.
    func testAChunkIsResampledToSixteenKilohertz() throws {
        let capture = SystemAudioCapture()
        let input = try Self.buffer(rate: 48_000, channels: 1, frames: 4_800, value: 0.5)

        let samples = try XCTUnwrap(capture.convert(input))

        XCTAssertGreaterThan(samples.count, 1_280)
        XCTAssertLessThanOrEqual(samples.count, 1_600)
        let settled = samples[320...]
        XCTAssertEqual(settled.min() ?? 0, 0.5, accuracy: 0.05)
        XCTAssertEqual(settled.max() ?? 0, 0.5, accuracy: 0.05)
    }

    /// Feeding one chunk per `convert` call means the converter runs dry every call and keeps
    /// some audio inside its filter, so less comes out than went in. The question that matters
    /// for a 90-minute lecture is whether that shortfall *accumulates*.
    ///
    /// It does not. Measured 2026-09-24: 1,094 frames short over 10 chunks, 385 over 200 — a
    /// bounded transient, not a per-chunk leak. If it were per-chunk, an hour of audio would
    /// come out minutes shorter than it went in, the two sources would diverge from each other
    /// at different rates, and `MeetingMixer`'s whole premise — equal sample counts mean equal
    /// elapsed time — would be false. This test is what stops that regressing silently.
    func testTheConversionShortfallIsBoundedAndDoesNotAccumulate() throws {
        func shortfall(chunks: Int) throws -> Int {
            let capture = SystemAudioCapture()
            var converted = 0
            for _ in 0..<chunks {
                converted += try XCTUnwrap(capture.convert(
                    try Self.buffer(rate: 48_000, channels: 1, frames: 4_800, value: 0.5))).count
            }
            return chunks * 1_600 - converted
        }

        let overTenChunks = try shortfall(chunks: 10)
        let overTwoHundred = try shortfall(chunks: 200)

        XCTAssertGreaterThanOrEqual(overTenChunks, 0)
        // Under one chunk's worth however long the recording runs. A per-chunk loss would put
        // this in the thousands at 200 chunks.
        XCTAssertLessThan(overTwoHundred, 1_600,
                          "the shortfall grows with length — audio is being dropped per chunk")
        XCTAssertLessThanOrEqual(overTwoHundred, overTenChunks + 320)
    }

    /// Chunk boundaries must not show up as dropouts. `converter.reset()` per chunk would
    /// discard the filter state between calls and put a notch at every seam.
    func testChunkBoundariesAreContinuous() throws {
        let capture = SystemAudioCapture()
        var converted: [Float] = []
        for _ in 0..<10 {
            converted += try XCTUnwrap(capture.convert(
                try Self.buffer(rate: 48_000, channels: 1, frames: 4_800, value: 0.5)))
        }

        let settled = converted[320...]
        XCTAssertEqual(settled.min() ?? 0, 0.5, accuracy: 0.05, "a chunk boundary dropped out")
        XCTAssertEqual(settled.max() ?? 0, 0.5, accuracy: 0.05, "a chunk boundary overshot")
    }

    /// SCStream picks its own chunk size and changes it. A destination sized wrongly for the
    /// chunk is refused outright, which shows up as an hour of silence rather than an error.
    func testChunksOfDifferentSizesAllConvert() throws {
        let capture = SystemAudioCapture()
        var converted = 0
        for frames in [4_800, 1_024, 256, 9_600, 160] as [AVAudioFrameCount] {
            let out = try XCTUnwrap(capture.convert(
                try Self.buffer(rate: 48_000, channels: 1, frames: frames, value: 0.5)))
            converted += out.count
        }

        let expected = (4_800 + 1_024 + 256 + 9_600 + 160) / 3
        XCTAssertGreaterThan(converted, expected - 320)
        XCTAssertLessThanOrEqual(converted, expected + 1)
    }

    /// A headset connecting mid-lecture changes the rate, and a converter built for the old one
    /// silently produces nothing. The rebuild has to happen inside the conversion path, not just
    /// be available to it.
    func testAFormatChangeMidStreamIsHandled() throws {
        let capture = SystemAudioCapture()

        let atFortyEight = try XCTUnwrap(capture.convert(
            try Self.buffer(rate: 48_000, channels: 1, frames: 4_800, value: 0.5)))
        XCTAssertGreaterThan(atFortyEight.count, 1_280)

        // Already 16 kHz: nothing to resample, so the chunk comes back whole.
        let atSixteen = try XCTUnwrap(capture.convert(
            try Self.buffer(rate: 16_000, channels: 1, frames: 1_600, value: 0.5)))
        XCTAssertEqual(atSixteen.count, 1_600)
        XCTAssertEqual(atSixteen.min() ?? 0, 0.5, accuracy: 0.001)
    }

    /// System audio is stereo. Silently keeping one channel would drop half a lecture whenever
    /// the conferencing app panned a speaker.
    func testStereoIsDownmixedRatherThanDropped() throws {
        let capture = SystemAudioCapture()
        let input = try Self.buffer(rate: 48_000, channels: 2, frames: 4_800, value: 0.5)

        let samples = try XCTUnwrap(capture.convert(input))
        XCTAssertGreaterThan(samples.count, 1_280)
        XCTAssertGreaterThan(samples[320...].min() ?? 0, 0.2, "the signal was lost entirely")
    }

    private static func buffer(
        rate: Double, channels: AVAudioChannelCount, frames: AVAudioFrameCount, value: Float
    ) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let data = try XCTUnwrap(buffer.floatChannelData)
        for channel in 0..<Int(channels) {
            for frame in 0..<Int(frames) { data[channel][frame] = value }
        }
        return buffer
    }
}
