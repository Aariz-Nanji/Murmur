import Foundation

/// The last few seconds of input level, as a fixed number of bars.
///
/// The recording screen draws this ten times a second for as long as a lecture lasts, so the shape
/// of this type is decided by that one fact rather than by what is convenient to write. Ninety
/// minutes at 10 Hz is fifty-four thousand samples; a growing array would be fifty-four thousand
/// samples held in memory to draw forty-four of them, and every append past the first few thousand
/// would be a reallocation the user pays for while a lecture is running.
///
/// So it is a ring of fixed size, written in place. Appending is one store and one increment,
/// allocates nothing, and costs the same at minute ninety as at minute one.
///
/// Here rather than on `AudioRecorderService` because the iOS app target is in neither test runner
/// — see `MurmurFonts.audit()` for the same problem — and "does the oldest bar fall off the end in
/// the right order?" is exactly the kind of off-by-one that is invisible on screen (it looks like
/// noise, and noise is what it is drawing) and obvious in a test.
public struct WaveformTrace: Equatable, Sendable {

    /// How many bars the recording screen draws. Enough to read as a waveform at phone width with
    /// bars wide enough to see, and at 10 Hz it is a little over four seconds of history — long
    /// enough that a pause in speech is visible as a flat stretch.
    public static let defaultBarCount = 44

    /// Oldest first, in ring order rather than draw order — use `subscript(_:)` or `bars`.
    private var samples: [Float]
    /// Where the next sample goes, which is also where the oldest one currently is.
    private var cursor: Int

    public let barCount: Int

    /// A silent trace of `barCount` bars.
    ///
    /// Starts full of zeroes rather than empty, so the waveform is its final size from the first
    /// frame. The alternative — growing to full width over the first four seconds — is an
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
