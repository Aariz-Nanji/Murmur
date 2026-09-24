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
}
