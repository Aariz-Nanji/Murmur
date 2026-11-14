import XCTest
@testable import MurmurKit

final class WaveformTraceTests: XCTestCase {

    func testStartsAtFullWidthAndSilent() {
        let trace = WaveformTrace(barCount: 6)
        XCTAssertEqual(trace.barCount, 6)
        XCTAssertEqual(trace.bars, [0, 0, 0, 0, 0, 0])
    }

    func testNewestSampleIsTheLastBar() {
        var trace = WaveformTrace(barCount: 4)
        trace.append(0.25)
        // Oldest first: three silent bars scrolled along, the new reading at the end. Drawn the
        // other way round the waveform would grow from the right edge backwards.
        XCTAssertEqual(trace.bars, [0, 0, 0, 0.25])
        XCTAssertEqual(trace.newest, 0.25)
    }

    func testFillingKeepsTheOrderTheyArrivedIn() {
        var trace = WaveformTrace(barCount: 4)
        for value in [Float(0.1), 0.2, 0.3, 0.4] { trace.append(value) }
        XCTAssertEqual(trace.bars, [0.1, 0.2, 0.3, 0.4])
    }

    func testTheOldestBarFallsOffTheFrontOnceFull() {
        var trace = WaveformTrace(barCount: 4)
        for value in [Float(0.1), 0.2, 0.3, 0.4, 0.5] { trace.append(value) }
        XCTAssertEqual(trace.bars, [0.2, 0.3, 0.4, 0.5])
    }

    func testWrappingRepeatedlyStillReadsOldestToNewest() {
        var trace = WaveformTrace(barCount: 4)
        // Nine appends into a four-bar ring: two full laps and one over, which is where an
        // off-by-one in the cursor shows up as a rotated waveform rather than a scrolled one.
        //
        // Written out rather than produced by `stride(by: 0.1)`, which in `Float` accumulates
        // enough error to drop its own last value — the first version of this test asserted
        // against nine appends and got eight.
        let values: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9]
        XCTAssertEqual(values.count, 9)
        for value in values { trace.append(value) }
        XCTAssertEqual(trace.bars.count, 4)
        for (index, expected) in [Float(0.6), 0.7, 0.8, 0.9].enumerated() {
            XCTAssertEqual(trace.bars[index], expected, accuracy: 0.0001)
            XCTAssertEqual(trace[index], expected, accuracy: 0.0001)
        }
        XCTAssertEqual(trace.newest, 0.9, accuracy: 0.0001)
    }

    func testLevelsOutsideTheBandAreClamped() {
        var trace = WaveformTrace(barCount: 3)
        trace.append(-0.5)
        trace.append(1.8)
        trace.append(0.5)
        XCTAssertEqual(trace.bars, [0, 1, 0.5])
    }

    func testSilenceThatArrivesAsNaNDrawsAsNothing() {
        var trace = WaveformTrace(barCount: 3)
        trace.append(0.4)
        // `averagePower` reports -inf for true digital silence, and the dBFS mapping turns that
        // into a NaN. A NaN bar height reaching Canvas is a rectangle with no defined position.
        trace.append(Float.nan)
        trace.append(Float.infinity)
        XCTAssertEqual(trace.bars, [0.4, 0, 0])
        XCTAssertFalse(trace.bars.contains { $0.isNaN })
    }

    func testResetSilencesEverythingAndKeepsTheWidth() {
        var trace = WaveformTrace(barCount: 5)
        for value in [Float(0.1), 0.9, 0.4, 0.8] { trace.append(value) }
        trace.reset()
        XCTAssertEqual(trace.barCount, 5)
        XCTAssertEqual(trace.bars, [0, 0, 0, 0, 0])
        // Still usable afterwards, with the next reading arriving as the newest bar.
        //
        // **Not a check on where the cursor was left, and it cannot be one.** Once every sample is
        // zero the cursor is unobservable through this type: `bars` is read relative to it, so a
        // reset that left the cursor alone produces byte-identical output. Proved by mutation —
        // deleting `cursor = 0` from `reset()` kills no test in this file. The line stays because
        // it is correct and free, but this assertion earns its place by checking the trace still
        // records after a reset, not by pinning an index nothing can see.
        trace.append(0.7)
        XCTAssertEqual(trace.bars, [0, 0, 0, 0, 0.7])
    }

    func testAWidthOfNothingIsNotAllowedToProduceAnEmptyRing() {
        // A zero-width trace would make `newest` index -1 and the modulo divide by zero. The
        // screen never asks for one; a layout that computed its bar count from a frame width could.
        let trace = WaveformTrace(barCount: 0)
        XCTAssertEqual(trace.barCount, 1)
        XCTAssertEqual(trace.bars, [0])
    }

    func testTheDefaultWidthIsTheOneTheScreenDraws() {
        XCTAssertEqual(WaveformTrace().barCount, WaveformTrace.defaultBarCount)
        XCTAssertEqual(WaveformTrace().bars.count, WaveformTrace.defaultBarCount)
    }

    func testTheScreenIsShowingSeveralSecondsOfHistory() {
        // The reason the bar count and the sample interval are not independently tweakable: their
        // product is how far back the waveform reaches, and the whole justification for drawing a
        // history rather than a single meter is that a pause in speech shows up as a flat stretch.
        // A sentence gap is about a second, so anything under two seconds would stop being a
        // waveform and start being a wide level bar.
        XCTAssertEqual(WaveformTrace.historyDuration, 3.6, accuracy: 0.001)
        XCTAssertGreaterThan(WaveformTrace.historyDuration, 2)
    }

    func testTheSampleIntervalIsFastEnoughToResolveSyllables() {
        // Syllables run 150–250 ms. At the 0.1 s this started at, a syllable was one or two bars
        // and the waveform showed the outline of speech rather than its shape — and, drawn without
        // interpolation, one bar per 100 ms is a visible step on a 60 Hz screen.
        XCTAssertLessThanOrEqual(WaveformTrace.sampleInterval, 0.05)
        XCTAssertGreaterThan(WaveformTrace.sampleInterval, 0)
    }
}
