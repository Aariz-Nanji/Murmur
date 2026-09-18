import XCTest
@testable import MurmurKit

/// The maths behind the recording screen's waveform.
///
/// Worth testing rather than eyeballing because the failure this file exists to prevent looks like
/// working software: the old mapping drew *something* that moved when you spoke, so it passed every
/// check a person makes by looking at it, and was still wrong enough that the waveform read as
/// noise. The numbers below are the ones that were wrong.
final class InputLevelTests: XCTestCase {

    // Readings a phone actually produces, named so the assertions read as claims about rooms
    // rather than about floats.
    private let digitalSilence: Float = -160
    private let emptyTheatre: Float = -42
    private let quietSpeech: Float = -30
    private let normalSpeech: Float = -20
    private let loudSpeech: Float = -12

    // MARK: - The band

    func testAnythingBelowTheFloorIsSilence() {
        XCTAssertEqual(InputLevel.displayLevel(dBFS: InputLevel.floorDB), 0)
        XCTAssertEqual(InputLevel.displayLevel(dBFS: -60), 0)
        XCTAssertEqual(InputLevel.displayLevel(dBFS: digitalSilence), 0)
    }

    func testAnythingAboveTheCeilingIsFull() {
        XCTAssertEqual(InputLevel.displayLevel(dBFS: InputLevel.ceilingDB), 1)
        XCTAssertEqual(InputLevel.displayLevel(dBFS: -4), 1)
        XCTAssertEqual(InputLevel.displayLevel(dBFS: 0), 1)
    }

    func testTheReadingsARecorderCannotRepresentDrawAsNothing() {
        // `averagePower` reports -infinity for true digital silence on some routes, and the
        // arithmetic on the way out of it can produce a NaN. A NaN bar height reaching `Canvas` is
        // a rectangle with no defined position — it draws as nothing or as everything.
        XCTAssertEqual(InputLevel.displayLevel(dBFS: -.infinity), 0)
        XCTAssertEqual(InputLevel.displayLevel(dBFS: .nan), 0)
        XCTAssertFalse(InputLevel.displayLevel(dBFS: .nan).isNaN)
        // +infinity is not a reading any recorder produces — dBFS is bounded above by 0 — so it is
        // treated as the nonsense it is rather than as "infinitely loud". The point of the guard is
        // that *no* non-finite input reaches the arithmetic, in either direction.
        XCTAssertEqual(InputLevel.displayLevel(dBFS: .infinity), 0)
    }

    func testLouderIsAlwaysTaller() {
        var previous: Float = -1
        for db in stride(from: Float(-60), through: 0, by: 0.5) {
            let level = InputLevel.displayLevel(dBFS: db)
            XCTAssertGreaterThanOrEqual(level, previous, "went backwards at \(db) dBFS")
            XCTAssertGreaterThanOrEqual(level, 0)
            XCTAssertLessThanOrEqual(level, 1)
            previous = level
        }
    }

    // MARK: - The mapping, against the one it replaces

    /// The old mapping, kept here so the claims below are comparisons rather than assertions about
    /// taste: `max(0, min(1, (db + 50) / 50))`, then a square root.
    private func oldMapping(_ db: Float) -> Float {
        Float.minimum(1, Float.maximum(0, (db + 50) / 50)).squareRoot()
    }

    func testAQuietRoomDrawsAsSilenceRatherThanAsHalfAWaveform() {
        // The bug, stated as a number. An empty lecture theatre is not a small signal under the old
        // curve — it is two fifths of the height of the frame, permanently, before anybody speaks.
        XCTAssertEqual(oldMapping(emptyTheatre), 0.4, accuracy: 0.001)

        XCTAssertLessThan(InputLevel.displayLevel(dBFS: emptyTheatre), 0.1)
        // Not zero, though: a waveform pinned flat at the baseline reads as a broken microphone,
        // and the whole job of this view is to prove the microphone is not broken.
        XCTAssertGreaterThan(InputLevel.displayLevel(dBFS: emptyTheatre), 0)
    }

    func testSpeechUsesMostOfTheFrameInsteadOfTheMiddleThirdOfIt() {
        let oldSwing = oldMapping(loudSpeech) - oldMapping(emptyTheatre)
        let newSwing = InputLevel.displayLevel(dBFS: loudSpeech)
            - InputLevel.displayLevel(dBFS: emptyTheatre)

        // Old: 0.872 - 0.400 = 0.47 of the frame, and never within 0.1 of either edge of it.
        XCTAssertEqual(oldSwing, 0.47, accuracy: 0.01)
        XCTAssertGreaterThan(oldMapping(emptyTheatre), 0.35)
        // New: the same two rooms, 0.70 of the frame apart, starting on the baseline.
        XCTAssertEqual(newSwing, 0.70, accuracy: 0.01)
        XCTAssertGreaterThan(newSwing, oldSwing * 1.4)
    }

    func testTheMeteringNoiseFloorIsSmallComparedToSpeech() {
        // `averagePower` on a still room wanders by a couple of decibels with nothing happening.
        // Under the old curve that wander was a sixth of the entire speech swing, which is why the
        // waveform looked busy during silence — most of its visible movement *was* the noise.
        let oldNoise = oldMapping(emptyTheatre + 3) - oldMapping(emptyTheatre - 3)
        let oldSignal = oldMapping(normalSpeech) - oldMapping(emptyTheatre)
        XCTAssertLessThan(oldSignal / oldNoise, 4)

        let newNoise = InputLevel.displayLevel(dBFS: emptyTheatre + 3)
            - InputLevel.displayLevel(dBFS: emptyTheatre - 3)
        let newSignal = InputLevel.displayLevel(dBFS: normalSpeech)
            - InputLevel.displayLevel(dBFS: emptyTheatre)
        XCTAssertGreaterThan(newSignal / newNoise, 8)
    }

    func testTheCurveExpandsRatherThanCompresses() {
        // The property that separates the two mappings, independent of any particular room: equal
        // steps in decibels must produce *growing* steps in height. A compressing curve — anything
        // with a square root on the end — produces shrinking ones, so this assertion cannot pass
        // for both shapes.
        var previousStep: Float = 0
        var db = InputLevel.floorDB + 4
        while db + 4 <= InputLevel.ceilingDB {
            let step = InputLevel.displayLevel(dBFS: db + 4) - InputLevel.displayLevel(dBFS: db)
            XCTAssertGreaterThan(step, previousStep, "the curve stopped expanding at \(db) dBFS")
            previousStep = step
            db += 4
        }

        // And the old one fails it at the first opportunity, which is the point.
        let oldFirst = oldMapping(-44) - oldMapping(-48)
        let oldSecond = oldMapping(-40) - oldMapping(-44)
        XCTAssertLessThan(oldSecond, oldFirst)
    }

    func testLoudnessDoublesAboutEveryTenDecibels() {
        // What the curve claims to be, checked against its own definition rather than against a
        // remembered constant. Ten decibels up is twice the loudness, so the *distance above the
        // silent floor* should roughly double — exactly, here, because the floor is pinned to zero.
        for db in [Float(-40), -35, -30, -25, -20] {
            let quieter = InputLevel.displayLevel(dBFS: db)
            let louder = InputLevel.displayLevel(dBFS: db + InputLevel.decibelsPerDoubling)
            // Not exact: the "-1" that pins the floor to zero also bends the very bottom of the
            // curve, so the ratio starts at 2.77 near the floor and settles towards 2.12 by the
            // time speech is at a normal level. Both ends are checked — a mapping that had lost
            // the loudness curve entirely would land at 1.0 and fail the lower bound, and one that
            // over-expanded would blow the upper.
            XCTAssertGreaterThan(louder / quieter, 1.9)
            XCTAssertLessThan(louder / quieter, 2.9)
        }
    }

    // MARK: - The envelope

    func testASteadyToneSettlesOnItsOwnHeight() {
        var level = InputLevel()
        var last: Float = 0
        for _ in 0..<80 { last = level.follow(dBFS: normalSpeech) }
        XCTAssertEqual(last, InputLevel.displayLevel(dBFS: normalSpeech), accuracy: 0.001)
    }

    func testTheFirstReadingDoesNotJumpStraightToItsTarget() {
        // The whole point of the filter. A bar that snaps to its new height every 50 ms is the
        // thing that looked choppy on the phone.
        var level = InputLevel()
        let target = InputLevel.displayLevel(dBFS: loudSpeech)
        let first = level.follow(dBFS: loudSpeech)
        XCTAssertGreaterThan(first, 0)
        XCTAssertLessThan(first, target)
    }

    func testItRisesFasterThanItFalls() {
        // Asymmetry is not a detail, it is the reason the filter can be used at all: a coefficient
        // slow enough to stop the bars flickering between syllables is slow enough to miss the
        // start of every word, and one fast enough to catch a word onset flickers.
        var rising = InputLevel()
        let peak = InputLevel.displayLevel(dBFS: loudSpeech)
        let afterOneRise = rising.follow(dBFS: loudSpeech)

        var falling = InputLevel()
        for _ in 0..<80 { _ = falling.follow(dBFS: loudSpeech) }
        let afterOneFall = falling.follow(dBFS: digitalSilence)

        // Distance covered in one tick, as a fraction of the distance there was to cover.
        XCTAssertGreaterThan(afterOneRise / peak, (peak - afterOneFall) / peak)
        XCTAssertGreaterThan(InputLevel().attack, InputLevel().release)
    }

    func testOneStraySpikeDoesNotBecomeOneFullHeightBar() {
        // A single loud 50 ms window — a cough, a chair — should lift the trace, not spike it to
        // the top of the frame and back. Without smoothing this bar would be 1.0.
        var level = InputLevel()
        for _ in 0..<40 { _ = level.follow(dBFS: quietSpeech) }
        let before = level.level
        let spiked = level.follow(dBFS: 0)
        XCTAssertGreaterThan(spiked, before)
        XCTAssertLessThan(spiked, 0.75)
    }

    func testAWordGapDipsAndASentenceGapReachesSilence() {
        // The two timescales the release coefficient has to tell apart, which is what makes the
        // waveform readable as speech rather than as a solid block.
        var level = InputLevel()
        for _ in 0..<60 { _ = level.follow(dBFS: normalSpeech) }
        let speaking = level.level

        // 300 ms between words: a visible dip, still clearly not silence.
        for _ in 0..<6 { _ = level.follow(dBFS: digitalSilence) }
        XCTAssertLessThan(level.level, speaking * 0.5)
        XCTAssertGreaterThan(level.level, speaking * 0.1)

        // A second and a half between sentences: on the floor.
        for _ in 0..<24 { _ = level.follow(dBFS: digitalSilence) }
        XCTAssertLessThan(level.level, speaking * 0.03)
    }

    func testSilenceEventuallyReachesExactlyZeroAndStaysThere() {
        // A geometric decay never arrives, so without the snap the trace keeps changing — and so
        // keeps invalidating the view — for seconds after the room goes quiet, while looking
        // completely static.
        var level = InputLevel()
        for _ in 0..<40 { _ = level.follow(dBFS: normalSpeech) }
        for _ in 0..<400 { _ = level.follow(dBFS: digitalSilence) }
        XCTAssertEqual(level.level, 0)
        XCTAssertEqual(level.follow(dBFS: digitalSilence), 0)
    }

    func testTheFilterStaysInsideTheBandItIsDrawnIn() {
        var level = InputLevel()
        // Alternating extremes, which is the worst case for a filter that got its signs wrong.
        for index in 0..<200 {
            let value = level.follow(dBFS: index.isMultiple(of: 2) ? 0 : digitalSilence)
            XCTAssertGreaterThanOrEqual(value, 0)
            XCTAssertLessThanOrEqual(value, 1)
            XCTAssertFalse(value.isNaN)
        }
    }

    func testAStrayNaNDoesNotPoisonEverySubsequentBar() {
        // The failure that matters for a stateful filter: one bad reading is one bad bar, but a
        // NaN folded into `smoothed` is every bar for the rest of the lecture.
        var level = InputLevel()
        for _ in 0..<40 { _ = level.follow(dBFS: normalSpeech) }
        _ = level.follow(dBFS: .nan)
        XCTAssertFalse(level.level.isNaN)
        for _ in 0..<40 { _ = level.follow(dBFS: normalSpeech) }
        XCTAssertEqual(level.level, InputLevel.displayLevel(dBFS: normalSpeech), accuracy: 0.001)
    }

    func testResetOpensTheNextRecordingAtSilence() {
        var level = InputLevel()
        for _ in 0..<40 { _ = level.follow(dBFS: loudSpeech) }
        XCTAssertGreaterThan(level.level, 0.5)
        level.reset()
        XCTAssertEqual(level.level, 0)
    }
}
