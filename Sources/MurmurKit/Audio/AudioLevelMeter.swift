import Foundation
import Accelerate

/// Turns raw PCM into a 0...1 number the HUD can draw (FR-2).
///
/// Pure maths, no state except the smoothing envelope, so it is unit-testable and cheap enough
/// to run inside the audio tap.
public struct AudioLevelMeter: Sendable {

    /// Anything quieter than this is drawn as silence. -60 dBFS is roughly a quiet room.
    public static let floorDB: Float = -60

    /// Rise fast so the meter feels responsive to speech onsets.
    public var attack: Float = 0.5
    /// Fall slowly so the bars do not flicker between syllables.
    public var release: Float = 0.15

    private var smoothed: Float = 0

    public init() {}

    /// Root-mean-square amplitude of a block of samples. 0 for an empty block.
    public static func rms(_ samples: UnsafeBufferPointer<Float>) -> Float {
        guard let base = samples.baseAddress, samples.count > 0 else { return 0 }
        var result: Float = 0
        vDSP_rmsqv(base, 1, &result, vDSP_Length(samples.count))
        return result
    }

    public static func rms(_ samples: [Float]) -> Float {
        samples.withUnsafeBufferPointer { rms($0) }
    }

    /// Map an RMS amplitude (0...1) onto a 0...1 display level using a dBFS scale, because
    /// linear amplitude makes normal speech look like nothing is happening.
    public static func normalize(rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        guard db > floorDB else { return 0 }
        return min(1, max(0, (db - floorDB) / -floorDB))
    }

    /// Feed a block and get the smoothed level to display.
    public mutating func level(for samples: UnsafeBufferPointer<Float>) -> Float {
        let target = Self.normalize(rms: Self.rms(samples))
        let coefficient = target > smoothed ? attack : release
        smoothed += (target - smoothed) * coefficient
        return smoothed
    }

    public mutating func reset() {
        smoothed = 0
    }
}
