import Foundation

/// Somewhere for the audio tap to put samples without allocating.
///
/// Threading contract (PRD §7.3) — read this before touching it:
///  * `append` is called **only** from the AVAudioEngine tap thread.
///  * `takeSamples` / `reset` are called **only** after `AVAudioEngine.stop()` (or before
///    `installTap`), which guarantees no tap callback is in flight.
///
/// Because of that hand-off there is no lock in `append`: capacity is reserved up front at
/// `prepare(...)` time, so the append path never allocates and never blocks. Overflow is
/// clamped rather than grown — the state machine auto-stops at `maxRecordingDuration`
/// anyway, so hitting the ceiling means something upstream already failed.
public final class SampleAccumulator: @unchecked Sendable {

    public private(set) var samples: ContiguousArray<Float> = []
    private var capacity: Int = 0

    /// Set when a block had to be dropped because the buffer was full.
    public private(set) var didOverflow = false

    public let sampleRate: Double

    public init(sampleRate: Double = AudioFormat.sampleRate) {
        self.sampleRate = sampleRate
    }

    /// Reserve room for `seconds` of audio. Call before recording starts, never during.
    public func prepare(forSeconds seconds: TimeInterval) {
        capacity = Int(seconds * sampleRate)
        samples.removeAll(keepingCapacity: true)
        samples.reserveCapacity(capacity)
        didOverflow = false
    }

    /// Audio-thread entry point. No allocation, no locks, no logging.
    public func append(_ pointer: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        let room = capacity - samples.count
        guard room > 0 else {
            didOverflow = true
            return
        }
        let toCopy = min(room, count)
        if toCopy < count { didOverflow = true }
        samples.append(contentsOf: UnsafeBufferPointer(start: pointer, count: toCopy))
    }

    /// Duration of what has been captured so far, in seconds.
    public var duration: TimeInterval {
        Double(samples.count) / sampleRate
    }

    /// Hand the buffer to the transcriber and clear it, keeping the allocation for next time.
    public func takeSamples() -> [Float] {
        let result = Array(samples)
        samples.removeAll(keepingCapacity: true)
        didOverflow = false
        return result
    }

    public func reset() {
        samples.removeAll(keepingCapacity: true)
        didOverflow = false
    }
}
