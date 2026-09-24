import Accelerate
import AVFoundation

/// Flattens a multi-channel buffer to the one mono stream everything downstream expects.
///
/// ### Why this is not left to `AVAudioConverter`
/// Giving a converter a two-channel input format and a one-channel output format looks like it
/// asks for a downmix. It does not. Measured 2026-09-24: it keeps channel 0 and discards the
/// rest, reporting no error and returning the expected frame count — so a lecturer the
/// conferencing app had panned right comes out of a stereo capture as pure silence, and
/// everything about the recording *except the audio* looks correct. That is the failure mode
/// this codebase exists to refuse, and it survived a review precisely because nothing looked
/// wrong.
///
/// So both capture paths build converters that resample and leave the channel count alone, and
/// call this afterwards. One implementation rather than two, because two copies of a subtlety
/// like this is how one of them quietly stops matching the other.
enum AudioDownmix {

    /// The mean of the channels, or `nil` if the buffer cannot be read as non-interleaved
    /// Float32 — which is a caller error, since both callers own their converter's output
    /// format and both ask for exactly that.
    ///
    /// The mean, not the sum. A speaker centred in the stereo field is the same signal in both
    /// channels, and summing would double their amplitude and clip every loud syllable.
    /// Averaging leaves centred audio exactly as loud as it was and brings a hard-panned speaker
    /// in at half — quieter, but present, audible and transcribable, which is the whole point.
    static func monoSamples(of buffer: AVAudioPCMBuffer) -> [Float]? {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0, let data = buffer.floatChannelData else { return nil }

        if channels == 1 {
            return Array(UnsafeBufferPointer(start: data[0], count: frames))
        }

        var mono = [Float](repeating: 0, count: frames)
        mono.withUnsafeMutableBufferPointer { output in
            guard let base = output.baseAddress else { return }
            for channel in 0..<channels {
                vDSP_vadd(base, 1, data[channel], 1, base, 1, vDSP_Length(frames))
            }
            var scale = 1 / Float(channels)
            vDSP_vsmul(base, 1, &scale, base, 1, vDSP_Length(frames))
        }
        return mono
    }
}
