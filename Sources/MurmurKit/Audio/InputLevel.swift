import Foundation

/// Turns `AVAudioRecorder.averagePower(forChannel:)` into a bar height a person can read.
///
/// Two separate jobs, and they are separate because they fail in different ways:
///
/// 1. **The mapping** (`displayLevel(dBFS:)`) — decibels to 0…1. Static and pure.
/// 2. **The envelope** (`follow(dBFS:)`) — the same mapping with a low-pass filter over time, so
///    the bars settle rather than twitch. Stateful, one instance per recording.
///
/// Here rather than on `AudioRecorderService` for the reason `WaveformTrace` is here: the iOS app
/// target is in neither test runner, and "does a quiet room draw as silence?" is a question with a
/// numeric answer that is much easier to assert than to squint at on a phone.
///
/// Distinct from `AudioLevelMeter`, which does the same job for the Mac HUD, because the two start
/// from different places: the Mac taps raw PCM and has to compute RMS with Accelerate first, while
/// `AVAudioRecorder` hands us dBFS directly. Sharing the type would mean one of them converting a
/// number back into the domain the other one started in.
public struct InputLevel: Sendable, Equatable {

    // MARK: - The band

    /// Below this, draw nothing. Room tone through this phone's microphone and the 16 kHz AAC
    /// encoder sits around -45 dBFS, so the floor is set below it — near enough that a quiet room
    /// lands on the baseline, far enough that the *shape* of room tone is not clipped flat.
    public static let floorDB: Float = -52

    /// The top of the band, and deliberately not 0 dBFS.
    ///
    /// `averagePower` is an average over the metering window, not a peak. Speech recorded at a
    /// sensible input gain averages around -30…-12 dBFS and essentially never averages above -8;
    /// mapping the top of the bar to 0 dBFS therefore reserves the top fifth of the display for a
    /// signal that never arrives, and the visible effect is a waveform that can never reach the
    /// top of its own frame. Clipping above -8 costs nothing real, because a lecture recorded that
    /// hot is already distorting.
    public static let ceilingDB: Float = -8

    /// How many decibels double the perceived loudness.
    ///
    /// This is the constant that turns a decibel reading into a bar height honestly. Decibels are
    /// logarithmic in *amplitude*; perceived loudness is roughly logarithmic again on top of that —
    /// a sound needs about ten more decibels to be heard as twice as loud. So bar height ∝
    /// 2^(dB/10), normalised across the band.
    ///
    /// **The direction matters and the previous mapping had it backwards.** That one was
    /// `(dB + 50) / 50` followed by a square root, which is a *compressing* curve on top of an
    /// already-compressed one. Measured (see `InputLevelTests`, which keeps the old curve to
    /// compare against):
    ///
    /// | dBFS | what it is          | old   | new   |
    /// |------|---------------------|-------|-------|
    /// | -42  | empty theatre       | 0.400 | 0.050 |
    /// | -30  | quiet speech        | 0.632 | 0.179 |
    /// | -20  | normal speech       | 0.775 | 0.407 |
    /// | -12  | loud speech         | 0.872 | 0.746 |
    ///
    /// So under the old curve an empty room drew as a bar two fifths of the height of the frame
    /// before anybody spoke, and everything from there to a raised voice was squeezed into the
    /// remaining 0.47 — none of it near either edge. Worse, `averagePower` on a still room wanders
    /// by about ±3 dB with nothing happening, and that wander alone spanned 0.15 of the frame:
    /// two fifths of the entire speech swing was metering noise. That is what "choppy" looks like
    /// from the outside — most of the visible movement was not the room.
    ///
    /// Expanding instead of compressing leaves the same ±3 dB of noise spanning 0.04 while the
    /// speech swing grows to 0.70, which is 3.5 times the signal-to-noise the old curve had.
    public static let decibelsPerDoubling: Float = 10

    // MARK: - The envelope

    /// Rise quickly, so a syllable onset is on screen in about 150 ms and the waveform feels
    /// attached to the room rather than trailing it.
    public var attack: Float = 0.55

    /// Fall slowly — roughly 580 ms to a tenth — so the gaps *between* syllables read as texture
    /// and the gaps between sentences read as silence. Symmetric smoothing cannot do both: fast
    /// enough to follow speech is fast enough to flicker, and slow enough not to flicker is slow
    /// enough to miss the start of every word.
    public var release: Float = 0.18

    /// Anything below this is silence, and is snapped to exactly zero.
    ///
    /// A geometric decay never actually reaches zero, so without this the trace keeps changing by
    /// imperceptible amounts for seventeen seconds after the room goes quiet — which on the
    /// recording screen means it keeps invalidating, and redrawing, a waveform that looks static.
    public static let silenceFloor: Float = 0.0001

    private var smoothed: Float = 0

    public init() {}

    // MARK: - The mapping

    /// One decibel reading as a bar height in 0…1.
    ///
    /// Total for the caller: a reading below the floor, a `NaN`, or the `-infinity` a recorder
    /// reports for true digital silence all come back as 0 rather than propagating.
    public static func displayLevel(dBFS: Float) -> Float {
        // `isFinite` first, because `-infinity` and `NaN` both survive the comparisons below —
        // `NaN` compares false against everything, so it would fall through every guard and reach
        // `exp2` intact. A `NaN` bar height is a rectangle with no defined position.
        guard dBFS.isFinite else { return 0 }

        let span = ceilingDB - floorDB
        let fraction = (dBFS - floorDB) / span
        guard fraction > 0 else { return 0 }
        guard fraction < 1 else { return 1 }

        // Loudness relative to the floor, normalised so the ceiling is exactly 1. Subtracting one
        // from both halves is what pins the floor to exactly 0; without it silence would draw as
        // 1/21st of the frame, which is the mistake the old curve made in a larger way.
        let doublings = span / decibelsPerDoubling
        return (exp2(doublings * fraction) - 1) / (exp2(doublings) - 1)
    }

    // MARK: - The filter

    /// Feed one reading, get the smoothed bar height.
    ///
    /// A one-pole filter with different coefficients each way — the same shape `AudioLevelMeter`
    /// uses on the Mac, for the same reason. Cheap enough to be invisible: two compares, a
    /// multiply and an add, twenty times a second.
    public mutating func follow(dBFS: Float) -> Float {
        let target = Self.displayLevel(dBFS: dBFS)
        let coefficient = target > smoothed ? attack : release
        smoothed += (target - smoothed) * coefficient
        if smoothed < Self.silenceFloor { smoothed = 0 }
        return smoothed
    }

    /// The most recent smoothed reading, without advancing the filter.
    public var level: Float { smoothed }

    /// Back to silence. What Stop, Pause and a new recording use — a filter carried across
    /// recordings would open the next one part-way up from the end of the last one.
    public mutating func reset() {
        smoothed = 0
    }
}
