import Foundation

/// The last few seconds of input level, as a fixed number of bars.
///
/// The recording screen fills this twenty times a second for as long as a lecture lasts, so the
/// shape of this type is decided by that one fact rather than by what is convenient to write.
/// Ninety minutes at 20 Hz is a hundred and eight thousand samples; a growing array would be a
/// hundred and eight thousand samples held in memory to draw seventy-two of them, and every append
/// past the first few thousand would be a reallocation the user pays for while a lecture is
/// running.
///
/// So it is a ring of fixed size, written in place. Appending is one store and one increment,
/// allocates nothing, and costs the same at minute ninety as at minute one.
///
/// Here rather than on `AudioRecorderService` because the iOS app target is in neither test runner
/// — see `MurmurFonts.audit()` for the same problem — and "does the oldest bar fall off the end in
/// the right order?" is exactly the kind of off-by-one that is invisible on screen (it looks like
/// noise, and noise is what it is drawing) and obvious in a test.
///
/// The *smoothing* is deliberately not here. This is a ring buffer; a bar arrives, an old one
/// falls off. Filtering the readings on their way in is `InputLevel`'s job, and keeping the two
/// apart is what lets each be tested for one thing.
public struct WaveformTrace: Equatable, Sendable {

    /// How long one bar represents, and therefore how often the recording screen appends one.
    ///
    /// **Owned here rather than by the recorder**, because two things need to agree on it and they
    /// live in different files: `AudioRecorderService` schedules its meter ticker on it, and the
    /// waveform scrolls by exactly one bar-width per interval — a view that guessed 0.1 while the
    /// recorder ticked at 0.05 would scroll at half the speed the data arrived and fall further
    /// behind for ninety minutes.
    ///
    /// 20 Hz rather than the 10 Hz this started at. A syllable is 150–250 ms, so 10 Hz gave one or
    /// two bars per syllable and the waveform showed the outline of speech rather than its shape;
    /// 20 Hz gives three to five. The cost is one extra `updateMeters()` per 50 ms, which is a call
    /// into the audio unit that is already running.
    public static let sampleInterval: TimeInterval = 0.05

    /// How many bars the recording screen draws.
    ///
    /// Seventy-two at 20 Hz is 3.6 seconds of history — still long enough that a pause in speech
    /// is visible as a flat stretch, which is what this number is for. Widened from forty-four
    /// along with the rate: at phone width seventy-two bars are about 2.8 pt wide, and a finer comb
    /// reads as the *shape* of the sound rather than as a row of blocks. Discrete bars that are
    /// wide relative to their travel are steppy however smoothly they are scrolled.
    public static let defaultBarCount = 72

    /// How much history the screen is showing, in seconds. Derived so the two constants above
    /// cannot drift apart silently.
    public static var historyDuration: TimeInterval {
        Double(defaultBarCount) * sampleInterval
    }

    /// Oldest first, in ring order rather than draw order — use `subscript(_:)` or `bars`.
    private var samples: [Float]
    /// Where the next sample goes, which is also where the oldest one currently is.
    private var cursor: Int

    public let barCount: Int

    /// A silent trace of `barCount` bars.
    ///
    /// Starts full of zeroes rather than empty, so the waveform is its final size from the first
    /// frame. The alternative — growing to full width over the first few seconds — is an
    /// animation nobody asked for at the exact moment the user is looking for reassurance that the
    /// microphone is on.
    public init(barCount: Int = WaveformTrace.defaultBarCount) {
        let count = Swift.max(1, barCount)
        self.barCount = count
        self.samples = [Float](repeating: 0, count: count)
        self.cursor = 0
    }

    /// Record one level reading, dropping the oldest.
    ///
    /// Clamps rather than trusting the caller. The level comes from
    /// `AVAudioRecorder.averagePower(forChannel:)` mapped out of dBFS, and that mapping can
    /// produce a value outside 0…1 — or `NaN`, when the recorder reports `-inf` for true silence
    /// and the arithmetic runs on it. A `NaN` bar height reaching `Canvas` is a rectangle with no
    /// defined position, which draws as nothing or as everything depending on the frame.
    public mutating func append(_ level: Float) {
        samples[cursor] = Self.clamped(level)
        cursor = (cursor + 1) % samples.count
    }

    /// Back to silence, keeping the same width.
    ///
    /// What Stop and a discarded recording use. Not the same as making a new trace: the width is a
    /// layout decision made by the screen, and a reset that quietly restored the default would
    /// change the drawing.
    public mutating func reset() {
        for index in samples.indices { samples[index] = 0 }
        cursor = 0
    }

    /// One bar, oldest at 0 and newest at `barCount - 1`.
    ///
    /// The drawing path. A subscript rather than reading `bars` in the loop because `bars` builds
    /// an array, and building one per frame for ninety minutes is fifty-four thousand allocations
    /// to avoid one modulo.
    public subscript(index: Int) -> Float {
        precondition(index >= 0 && index < samples.count, "bar \(index) is outside 0..<\(barCount)")
        return samples[(cursor + index) % samples.count]
    }

    /// Every bar, oldest first. Convenient, and what the tests read.
    public var bars: [Float] {
        (0..<samples.count).map { self[$0] }
    }

    /// The most recent reading. What a reduced-motion meter shows instead of the whole trace.
    public var newest: Float {
        self[samples.count - 1]
    }

    private static func clamped(_ level: Float) -> Float {
        // `NaN` first: it compares false against everything, so `min`/`max` would let it through.
        guard level.isFinite else { return 0 }
        return Swift.min(1, Swift.max(0, level))
    }
}
