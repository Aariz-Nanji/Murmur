import XCTest
@testable import MurmurKit

final class AudioBufferTests: XCTestCase {

    // MARK: - Format constants

    // The sample rate used to live on AudioRecorder, which is macOS-only. These pin the value
    // in its new home: a silent change here yields chipmunk audio, not a compile error.

    func testTargetSampleRateIsSixteenKilohertzMono() {
        XCTAssertEqual(AudioFormat.sampleRate, 16_000)
        XCTAssertEqual(AudioFormat.channelCount, 1)
    }

    func testAccumulatorDefaultsToTheSharedSampleRate() {
        let accumulator = SampleAccumulator()
        XCTAssertEqual(accumulator.sampleRate, AudioFormat.sampleRate)
    }

    // MARK: - Level metering

    func testRMSOfSilenceIsZero() {
        XCTAssertEqual(AudioLevelMeter.rms([Float](repeating: 0, count: 1024)), 0, accuracy: 1e-6)
    }

    func testRMSOfEmptyBufferIsZero() {
        XCTAssertEqual(AudioLevelMeter.rms([]), 0)
    }

    func testRMSOfFullScaleSineIsRootHalf() {
        // Split out rather than written inline: the one-liner version pushes the type
        // checker into an exponential search over the numeric literals.
        let sampleRate: Float = 16_000
        let frequency: Float = 440
        let sine: [Float] = (0..<16_000).map { index in
            sinf(2 * Float.pi * frequency * Float(index) / sampleRate)
        }
        XCTAssertEqual(AudioLevelMeter.rms(sine), 0.7071, accuracy: 0.01)
    }

    func testRMSOfDCIsTheDCValue() {
        XCTAssertEqual(AudioLevelMeter.rms([Float](repeating: 0.5, count: 512)), 0.5, accuracy: 1e-5)
    }

    func testNormalizeClampsSilenceToZero() {
        XCTAssertEqual(AudioLevelMeter.normalize(rms: 0), 0)
        // -60 dBFS is the display floor.
        XCTAssertEqual(AudioLevelMeter.normalize(rms: 0.001), 0, accuracy: 1e-6)
    }

    func testNormalizeMapsFullScaleToOne() {
        XCTAssertEqual(AudioLevelMeter.normalize(rms: 1.0), 1.0, accuracy: 1e-6)
    }

    func testNormalizeIsMonotonic() {
        var previous: Float = -1
        for rms in stride(from: Float(0.001), through: 1.0, by: 0.01) {
            let level = AudioLevelMeter.normalize(rms: rms)
            XCTAssertGreaterThanOrEqual(level, previous)
            XCTAssertLessThanOrEqual(level, 1.0)
            previous = level
        }
    }

    func testNormalizeMidScaleLandsInTheUsefulRange() {
        // -20 dBFS — a normal speaking level — should be comfortably visible, not pinned.
        let level = AudioLevelMeter.normalize(rms: 0.1)
        XCTAssertEqual(level, 0.666, accuracy: 0.01)
    }

    func testSmoothingRisesFastAndFallsSlowly() {
        var meter = AudioLevelMeter()
        let loud = [Float](repeating: 0.5, count: 256)
        let silence = [Float](repeating: 0, count: 256)

        var rising: Float = 0
        for _ in 0..<5 {
            rising = loud.withUnsafeBufferPointer { meter.level(for: $0) }
        }
        XCTAssertGreaterThan(rising, 0.5, "attack should reach most of the way in a few blocks")

        let afterOneSilentBlock = silence.withUnsafeBufferPointer { meter.level(for: $0) }
        XCTAssertLessThan(afterOneSilentBlock, rising)
        XCTAssertGreaterThan(afterOneSilentBlock, rising * 0.5, "release should not snap to zero")
    }

    func testResetClearsSmoothing() {
        var meter = AudioLevelMeter()
        let loud = [Float](repeating: 0.9, count: 256)
        _ = loud.withUnsafeBufferPointer { meter.level(for: $0) }
        meter.reset()
        let afterReset = [Float](repeating: 0, count: 256).withUnsafeBufferPointer { meter.level(for: $0) }
        XCTAssertEqual(afterReset, 0, accuracy: 1e-6)
    }

    // MARK: - Sample accumulation

    func testAppendAccumulatesInOrder() {
        let accumulator = SampleAccumulator(sampleRate: 16_000)
        accumulator.prepare(forSeconds: 1)
        let block: [Float] = [0.1, 0.2, 0.3]
        block.withUnsafeBufferPointer { accumulator.append($0.baseAddress!, count: $0.count) }
        block.withUnsafeBufferPointer { accumulator.append($0.baseAddress!, count: $0.count) }
        XCTAssertEqual(accumulator.takeSamples(), [0.1, 0.2, 0.3, 0.1, 0.2, 0.3])
    }

    func testDurationTracksSampleCountAtSampleRate() {
        let accumulator = SampleAccumulator(sampleRate: 16_000)
        accumulator.prepare(forSeconds: 10)
        let block = [Float](repeating: 0, count: 8_000)
        block.withUnsafeBufferPointer { accumulator.append($0.baseAddress!, count: $0.count) }
        XCTAssertEqual(accumulator.duration, 0.5, accuracy: 1e-9)
    }

    func testCapacityIsReservedUpFrontSoAppendDoesNotAllocate() {
        let accumulator = SampleAccumulator(sampleRate: 16_000)
        accumulator.prepare(forSeconds: 2)
        XCTAssertGreaterThanOrEqual(accumulator.samples.capacity, 32_000)
    }

    func testOverflowIsClampedNotGrown() {
        let accumulator = SampleAccumulator(sampleRate: 100)
        accumulator.prepare(forSeconds: 1) // capacity 100 samples
        let block = [Float](repeating: 0.5, count: 150)
        block.withUnsafeBufferPointer { accumulator.append($0.baseAddress!, count: $0.count) }
        XCTAssertTrue(accumulator.didOverflow)
        XCTAssertEqual(accumulator.takeSamples().count, 100)
    }

    func testAppendAfterOverflowIsIgnored() {
        let accumulator = SampleAccumulator(sampleRate: 100)
        accumulator.prepare(forSeconds: 1)
        let block = [Float](repeating: 0.5, count: 200)
        block.withUnsafeBufferPointer { accumulator.append($0.baseAddress!, count: $0.count) }
        block.withUnsafeBufferPointer { accumulator.append($0.baseAddress!, count: $0.count) }
        XCTAssertEqual(accumulator.samples.count, 100)
    }

    func testTakeSamplesEmptiesTheBufferButKeepsCapacity() {
        let accumulator = SampleAccumulator(sampleRate: 16_000)
        accumulator.prepare(forSeconds: 1)
        let block = [Float](repeating: 0.25, count: 1_000)
        block.withUnsafeBufferPointer { accumulator.append($0.baseAddress!, count: $0.count) }
        _ = accumulator.takeSamples()
        XCTAssertEqual(accumulator.samples.count, 0)
        XCTAssertEqual(accumulator.duration, 0)
        XCTAssertGreaterThanOrEqual(accumulator.samples.capacity, 16_000)
    }

    func testPrepareResetsOverflowFlag() {
        let accumulator = SampleAccumulator(sampleRate: 100)
        accumulator.prepare(forSeconds: 1)
        [Float](repeating: 0, count: 200).withUnsafeBufferPointer {
            accumulator.append($0.baseAddress!, count: $0.count)
        }
        XCTAssertTrue(accumulator.didOverflow)
        accumulator.prepare(forSeconds: 1)
        XCTAssertFalse(accumulator.didOverflow)
    }

    func testZeroCountAppendIsIgnored() {
        let accumulator = SampleAccumulator(sampleRate: 16_000)
        accumulator.prepare(forSeconds: 1)
        [Float](repeating: 0, count: 4).withUnsafeBufferPointer {
            accumulator.append($0.baseAddress!, count: 0)
        }
        XCTAssertEqual(accumulator.samples.count, 0)
    }
}
