import Foundation

/// Splits a sample count into contiguous chunks. Pure arithmetic, separated out so the boundary
/// cases are testable without a model.
public enum ChunkPlan {
    public static func chunks(sampleCount: Int, chunkSeconds: Int) -> [Range<Int>] {
        guard sampleCount > 0, chunkSeconds > 0 else { return [] }
        let stride = Int(AudioFormat.sampleRate) * chunkSeconds
        var result: [Range<Int>] = []
        var start = 0
        while start < sampleCount {
            result.append(start..<min(start + stride, sampleCount))
            start += stride
        }
        return result
    }
}

/// Transcribes a long recording in fixed-length chunks.
///
/// Two reasons this exists rather than one call to `transcribe(_:)`.
///
/// **The model's working set.** Handing Parakeet 90 minutes at once makes its intermediate
/// tensors enormous; 30-second chunks keep that roughly constant regardless of lecture length.
///
/// **The timeline.** The backend and the detail screen both want `TranscriptSegment`s, and chunk
/// boundaries give honest ones — each segment's times bound exactly the audio that produced its
/// text. `TranscriptionResult` carries no per-word timing, so this is the finest granularity
/// that is actually known rather than guessed.
///
/// **What this does NOT solve:** the caller still holds the whole recording as one `[Float]`.
/// At 16 kHz that is ~86 million floats, ~344 MB, for a 90-minute lecture — on top of the
/// ~471 MB model. Chunking bounds what the *model* sees per call, not what the *process* holds
/// overall. Making the process constant-memory means streaming from the audio file instead of
/// taking an array, which needs AVFoundation and so cannot live in this target. See Task 12,
/// which decodes the file; that is where the whole-array assumption is actually made, and where
/// it would be fixed.
public struct ChunkedTranscriber: Sendable {

    private let transcriber: any Transcriber
    /// 30 s is comfortably inside Parakeet's window and keeps progress updates frequent enough
    /// to look alive on a long lecture.
    public let chunkSeconds: Int

    public init(transcriber: any Transcriber, chunkSeconds: Int = 30) {
        self.transcriber = transcriber
        self.chunkSeconds = chunkSeconds
    }

    /// - Parameter progress: called with 0...1 after each chunk, on whatever context the caller
    ///   is running on. UI callers should hop to the main actor themselves.
    public func transcribe(
        _ samples: [Float],
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> TranscriptPayload {
        let ranges = ChunkPlan.chunks(sampleCount: samples.count, chunkSeconds: chunkSeconds)
        guard !ranges.isEmpty else {
            return TranscriptPayload(fullText: "", segments: [], engine: engineIdentifier)
        }

        var segments: [TranscriptSegment] = []
        segments.reserveCapacity(ranges.count)

        for (index, range) in ranges.enumerated() {
            try Task.checkCancellation()

            let chunk = Array(samples[range])
            let result = try await transcriber.transcribe(chunk)

            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                segments.append(TranscriptSegment(
                    text: text,
                    startMs: millis(forSample: range.lowerBound),
                    endMs: millis(forSample: range.upperBound)
                ))
            }

            progress?(Double(index + 1) / Double(ranges.count))
        }

        return TranscriptPayload(
            fullText: segments.map(\.text).joined(separator: " "),
            segments: segments,
            engine: engineIdentifier
        )
    }

    /// The string the backend stores in `transcripts.engine`.
    private var engineIdentifier: String {
        switch transcriber.engine {
        case .parakeet: return "parakeet-tdt-v3"
        case .whisperKit: return "whisperkit"
        case .stub: return "stub"
        }
    }

    private func millis(forSample sample: Int) -> Int {
        Int((Double(sample) / AudioFormat.sampleRate * 1000).rounded())
    }
}
