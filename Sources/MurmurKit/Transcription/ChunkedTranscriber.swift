import Foundation

/// Splits a sample count into contiguous chunks. Pure arithmetic, separated out so the boundary
/// cases are testable without a model.
public enum ChunkPlan {

    /// Shortest final chunk worth cutting at all.
    ///
    /// **This number is the difference between losing 0.3 s and losing the lecture.** Every
    /// engine behind `Transcriber` refuses audio below a floor and refuses it by *throwing*:
    /// `ParakeetTranscriber` at 0.2 s, and FluidAudio underneath it at 0.3 s. The plan below used
    /// to cut whatever was left over, down to a single sample — so a recording whose length in
    /// samples fell in the 4 800 values between "a multiple of 30 s" and "30 s + 0.3 s" ended with
    /// a chunk the model would not accept. Roughly one recording in a hundred.
    ///
    /// The cost of that was not the last third of a second. `transcribe` walks the chunks in one
    /// `for` loop and the throw escaped it, so the *whole* `TranscriptPayload` — every chunk
    /// already transcribed, ninety minutes of it — was discarded at the final chunk and the user
    /// got an error. Two independent repairs ship together: the plan stops emitting a chunk no
    /// engine can take, and `transcribe` no longer lets one chunk take the rest with it. Either
    /// alone would fix the observed bug; both, because the plan is not the only thing that can
    /// make one chunk throw.
    ///
    /// 0.3 s and not 0.2 s: the higher of the two floors, so the plan is correct for the engine
    /// that is actually strictest rather than for the wrapper in front of it.
    ///
    /// What is given up is under 0.3 s of audio at the very end of a recording, which is below
    /// the length any engine will transcribe — so it is audio that could never have become text,
    /// not audio that is being thrown away.
    public static let minimumFinalChunkSeconds: Double = 0.3

    public static var minimumFinalChunkSamples: Int {
        Int(minimumFinalChunkSeconds * AudioFormat.sampleRate)
    }

    public static func chunks(sampleCount: Int, chunkSeconds: Int) -> [Range<Int>] {
        guard sampleCount > 0, chunkSeconds > 0 else { return [] }
        let stride = Int(AudioFormat.sampleRate) * chunkSeconds
        var result: [Range<Int>] = []
        var start = 0
        while start < sampleCount {
            result.append(start..<min(start + stride, sampleCount))
            start += stride
        }
        // Only ever the last one, and only when it is a runt. A short chunk anywhere else is
        // impossible — the loop above cuts at a fixed stride — and a short chunk that is also the
        // *only* one is a recording of under 0.3 s, which has no transcript either way.
        if let last = result.last, last.count < minimumFinalChunkSamples {
            result.removeLast()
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
        try await transcribe(
            samples, context: TranscriptionPassContext(clientId: UUID(), progress: { progress?($0) })
        )
    }

    /// The same pass, checkpointed: resumable from where an earlier one stopped, and writing its
    /// progress down after every chunk.
    ///
    /// **Resuming is skipping, not re-deriving.** A compatible checkpoint's segments are taken as
    /// they are and its chunks are not transcribed again; the pass picks up at `nextChunk`. The
    /// result is indistinguishable from a pass that was never interrupted, because the chunk plan
    /// is a pure function of the sample count and the stride — the same audio cuts the same way
    /// every time.
    ///
    /// The checkpoint is written **after** a chunk's result is folded in and **before** the next
    /// chunk starts, so whatever stops the pass — a cancellation, a kill, a jetsam — costs at most
    /// the one chunk that was in flight.
    public func transcribe(
        _ samples: [Float], context: TranscriptionPassContext
    ) async throws -> TranscriptPayload {
        let ranges = ChunkPlan.chunks(sampleCount: samples.count, chunkSeconds: chunkSeconds)
        guard !ranges.isEmpty else {
            return TranscriptPayload(fullText: "", segments: [], engine: engineIdentifier)
        }

        var state = TranscriptCheckpoint(
            clientId: context.clientId, engine: engineIdentifier, chunkSeconds: chunkSeconds,
            sampleCount: samples.count, chunkCount: ranges.count
        )
        if let previous = context.resumingFrom {
            if previous.isCompatible(
                clientId: context.clientId, engine: engineIdentifier, chunkSeconds: chunkSeconds,
                sampleCount: samples.count, chunkCount: ranges.count
            ) {
                state = previous
                murmurLog(.info, Log.asr, "asr", String(
                    format: "resuming at chunk %d/%d", state.nextChunk + 1, ranges.count
                ))
                context.progress(state.fraction)
            } else {
                // Different audio length, engine or stride: its chunk indices mean something else
                // now. Starting again costs time; trusting it would splice two transcripts.
                murmurLog(.info, Log.asr, "asr", "checkpoint does not match this pass; starting from zero")
            }
        }

        for index in state.nextChunk..<ranges.count {
            let range = ranges[index]
            try Task.checkCancellation()
            try await context.betweenChunks()
            try Task.checkCancellation()

            // **One chunk may fail. The lecture may not.**
            //
            // This used to be `try await`, which made every chunk a veto over all the others: an
            // engine that threw on chunk 180 of 181 — because the audio was too short, because
            // CoreML hiccuped, because the Neural Engine was busy — discarded the entire payload
            // and the ninety minutes already transcribed with it. The user saw an error and had no
            // transcript, having had 179 perfectly good chunks a moment earlier.
            //
            // Dropping the chunk instead leaves a 30-second hole in the middle of a transcript.
            // That is a plainly worse outcome than a complete transcript and a plainly better one
            // than no transcript, and it is *visible* — the segments either side carry absolute
            // times taken from sample indices, so the gap is in the timeline rather than silently
            // closed up. The failure is logged with its range so a chunk that fails every time is
            // findable rather than merely absent.
            //
            // Cancellation is deliberately NOT swallowed. It is not a chunk failing; it is the
            // caller having asked for this to stop, and a `for` loop that catches it would keep
            // grinding through eighty more chunks of a recording nobody is waiting for. Nor is the
            // chunk it interrupted recorded as done: it was not, and the resume must redo it.
            let text: String
            do {
                let chunk = Array(samples[range])
                let result = try await transcriber.transcribe(chunk)
                text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                murmurLog(.error, Log.asr, "asr", String(
                    format: "chunk %d/%d (%.1f–%.1f s) failed, skipping it: %@",
                    index + 1, ranges.count,
                    Double(range.lowerBound) / AudioFormat.sampleRate,
                    Double(range.upperBound) / AudioFormat.sampleRate,
                    error.localizedDescription
                ))
                state.skip(chunk: index)
                await context.checkpoint(state)
                context.progress(state.fraction)
                continue
            }

            state.complete(chunk: index, segment: text.isEmpty ? nil : TranscriptSegment(
                text: text,
                startMs: millis(forSample: range.lowerBound),
                endMs: millis(forSample: range.upperBound)
            ))
            await context.checkpoint(state)
            context.progress(state.fraction)
        }

        return TranscriptPayload(
            fullText: state.segments.map(\.text).joined(separator: " "),
            segments: state.segments,
            engine: engineIdentifier
        )
    }


    /// The string the backend stores in `transcripts.engine`.
    private var engineIdentifier: String {
        switch transcriber.engine {
        case .parakeet: return "parakeet-tdt-v3"
        case .whisperKit: return "whisperkit"
        // Names both, because the value's whole purpose is telling two transcripts apart after the
        // fact, and "which engines produced this" is the question a marked transcript raises.
        case .dual: return "parakeet-tdt-v3+whisperkit"
        case .stub: return "stub"
        }
    }

    private func millis(forSample sample: Int) -> Int {
        Int((Double(sample) / AudioFormat.sampleRate * 1000).rounded())
    }
}
