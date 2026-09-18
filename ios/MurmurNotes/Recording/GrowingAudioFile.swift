import AVFoundation
import Foundation
import MurmurKit

/// Reads audio out of a file that is still being recorded into.
///
/// The one piece of the live pass that touches AVFoundation. Everything about *which* frames to
/// read is `LiveChunkCursor`, in MurmurKit, where it is tested; this is the part that cannot be
/// tested off a device and so is kept as small and as dull as possible.
///
/// ### Why every call re-opens the file
///
/// **`AVAudioFile` latches its `length` when it is opened.** A handle held open across a
/// recording reports the frame count the file had at the moment of opening and reports the same
/// number three seconds later, no matter how much audio has been written in between. Holding one
/// handle is the obvious implementation and it silently never sees a second chunk — the reader
/// would transcribe the first 30 s and then sit there for eighty-nine minutes believing the
/// recording had stopped growing.
///
/// So each poll opens, reads, and closes. That is a handful of `open`/`close` per 30 seconds,
/// which is nothing, and it is the only way to observe a file that is being appended to.
///
/// ### Why this is safe to run against a live recording
///
/// It opens for **reading**, and never writes, truncates, moves or deletes. `AVAudioRecorder`'s
/// writer lives in `mediaserverd`, a different process, and is unaffected by another reader on
/// the same path. If any call here throws — a partial frame at the tail, a header the reader
/// cannot make sense of yet, the file not existing — the caller drops that poll and tries again.
/// Nothing it can do reaches the recording.
///
/// ### Whole frames only
///
/// The writer is between 0.13 s and 2.70 s ahead of what a reader sees, and it can be part-way
/// through a frame at the instant of opening. `length` is in frames, so reading only up to
/// `length` never reads a partially-written one; what it may do is read *less* than the very
/// latest audio, which is exactly the lag above and is harmless — that audio is picked up by the
/// next poll.
enum GrowingAudioFile {

    /// How many whole frames are readable right now. Zero when the file is missing or unreadable.
    ///
    /// Never throws. A file that cannot be opened yet is not an error here — it is the ordinary
    /// state in the first moments of a recording, before the recorder has flushed a header, and
    /// the answer "nothing to read yet" is correct and is what the caller would do with a throw.
    static func readableFrames(at url: URL) -> Int {
        guard let file = try? AVAudioFile(forReading: url) else { return 0 }
        return Int(file.length)
    }

    /// Read exactly `range` as 16 kHz mono Float32.
    ///
    /// Returns nil rather than throwing on anything that is merely "not yet": the range running
    /// past the end of the file, a short read, a file that has not appeared. The live pass is
    /// best-effort by construction and a nil here costs one chunk of preview, so there is nothing
    /// a caller could usefully do with a typed error that it does not do with nil.
    ///
    /// The format check is not paranoia about this app's own recordings — the recorder writes
    /// 16 kHz mono LPCM, which `AVAudioFile` presents as Float32 mono at 16 kHz with no conversion
    /// at all. It is there because feeding a speech model audio at the wrong rate produces a
    /// confident, wrong, chipmunk transcript instead of an error, and a preview that is quietly
    /// nonsense is worse than a preview that is blank.
    static func read(_ range: Range<Int>, from url: URL) -> [Float]? {
        guard range.count > 0, let file = try? AVAudioFile(forReading: url) else { return nil }

        let format = file.processingFormat
        guard format.commonFormat == .pcmFormatFloat32,
              format.channelCount == AVAudioChannelCount(AudioFormat.channelCount),
              format.sampleRate == AudioFormat.sampleRate
        else { return nil }

        // The whole range must be there. A short read would hand the model a chunk that is
        // shorter than the one the post-stop pass will cut at the same boundaries, which is
        // precisely the thing that makes the two passes incomparable.
        guard Int(file.length) >= range.upperBound else { return nil }

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(range.count)
        ) else { return nil }

        do {
            file.framePosition = AVAudioFramePosition(range.lowerBound)
            try file.read(into: buffer, frameCount: AVAudioFrameCount(range.count))
        } catch {
            return nil
        }

        guard buffer.frameLength == AVAudioFrameCount(range.count),
              let channel = buffer.floatChannelData?[0]
        else { return nil }

        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}
