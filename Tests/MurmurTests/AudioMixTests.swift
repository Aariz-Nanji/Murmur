import XCTest
@testable import MurmurKit

final class AudioMixTests: XCTestCase {

    func testSumsSampleForSample() {
        XCTAssertEqual(AudioMix.sum([0.1, 0.2], [0.3, 0.4]), [0.4, 0.6], accuracy: 0.0001)
    }

    /// The two sources never produce the same number of samples: ScreenCaptureKit and the
    /// microphone are driven by different clocks and start at different moments. Truncating to
    /// the shorter one would silently discard the tail of a lecture.
    func testKeepsTheLongerSourceInFull() {
        XCTAssertEqual(AudioMix.sum([0.1, 0.2, 0.3], [0.1]), [0.2, 0.2, 0.3], accuracy: 0.0001)
        XCTAssertEqual(AudioMix.sum([0.1], [0.1, 0.2, 0.3]), [0.2, 0.2, 0.3], accuracy: 0.0001)
    }

    /// Two loud sources sum past 1.0 and wrap to a scream. Clamping is quieter and audible;
    /// wrapping is not recoverable.
    func testClampsRatherThanWrapping() {
        XCTAssertEqual(AudioMix.sum([0.9], [0.8]), [1.0], accuracy: 0.0001)
        XCTAssertEqual(AudioMix.sum([-0.9], [-0.8]), [-1.0], accuracy: 0.0001)
    }

    func testEmptyInputsAreHandled() {
        XCTAssertEqual(AudioMix.sum([], []), [])
        XCTAssertEqual(AudioMix.sum([0.5], []), [0.5], accuracy: 0.0001)
    }
}

private func XCTAssertEqual(
    _ a: [Float], _ b: [Float], accuracy: Float,
    file: StaticString = #filePath, line: UInt = #line
) {
    XCTAssertEqual(a.count, b.count, "lengths differ", file: file, line: line)
    for (x, y) in zip(a, b) {
        XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line)
    }
}
