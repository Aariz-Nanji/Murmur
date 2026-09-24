import AVFoundation
import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// Both capture paths depend on this, and the bug it exists to prevent is invisible: a discarded
/// channel produces no error, the right number of frames, and a silent lecturer.
final class AudioDownmixTests: XCTestCase {

    func testMonoPassesThroughUnchanged() throws {
        let buffer = try Self.buffer(channels: [[0.1, 0.2, 0.3, 0.4]])
        XCTAssertEqual(try XCTUnwrap(AudioDownmix.monoSamples(of: buffer)), [0.1, 0.2, 0.3, 0.4])
    }

    /// The regression. Each channel carried alone must survive, at the same level either way —
    /// keeping channel 0 and dropping the rest passes the first case and silences the second.
    func testAHardPannedChannelSurvivesOnEitherSide() throws {
        let left = try XCTUnwrap(AudioDownmix.monoSamples(
            of: try Self.buffer(channels: [[0.5, 0.5], [0, 0]])))
        let right = try XCTUnwrap(AudioDownmix.monoSamples(
            of: try Self.buffer(channels: [[0, 0], [0.5, 0.5]])))

        XCTAssertEqual(left, [0.25, 0.25])
        XCTAssertEqual(right, [0.25, 0.25], "the second channel was discarded rather than mixed")
    }

    /// Averaged, not summed: a speaker centred in the stereo field is the same signal twice and
    /// must not come out twice as loud, clipping every syllable.
    func testCentredAudioKeepsItsLevel() throws {
        let buffer = try Self.buffer(channels: [[0.8, -0.8], [0.8, -0.8]])
        XCTAssertEqual(try XCTUnwrap(AudioDownmix.monoSamples(of: buffer)), [0.8, -0.8])
    }

    func testMoreThanTwoChannelsAreAveragedToo() throws {
        let buffer = try Self.buffer(channels: [[1.0], [0.0], [0.0], [0.0]])
        XCTAssertEqual(try XCTUnwrap(AudioDownmix.monoSamples(of: buffer)), [0.25])
    }

    func testAnEmptyBufferHasNothingToDownmix() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128))
        buffer.frameLength = 0
        XCTAssertNil(AudioDownmix.monoSamples(of: buffer))
    }

    private static func buffer(channels: [[Float]]) throws -> AVAudioPCMBuffer {
        let frames = channels[0].count
        // Above two channels AVAudioFormat needs an explicit layout — both the `standardFormat`
        // and the plain `channels:` initialisers return nil without one.
        let layout = try XCTUnwrap(AVAudioChannelLayout(
            layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels.count)))
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
            interleaved: false, channelLayout: layout)
        let buffer = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let data = try XCTUnwrap(buffer.floatChannelData)
        for (index, samples) in channels.enumerated() {
            for (frame, sample) in samples.enumerated() { data[index][frame] = sample }
        }
        return buffer
    }
}
