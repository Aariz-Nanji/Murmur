import Foundation

/// How far a transcription pass over one recording has got, written to disk after every chunk.
///
/// ### Why this exists
///
/// A pass used to hold its segments in memory and write nothing until the very end. With the phone
/// locked, the pass can be stopped by things nobody in the app controls — the system reclaiming the
/// background task, the user tapping Stop in the system UI, a new recording from the Action Button,
/// a jetsam — and every one of them threw away all the inference done so far. Eighty minutes into a
/// ninety-minute lecture, that is eighty minutes of Neural Engine and battery to spend again.
///
/// With this, an interruption costs at most the chunk in flight (thirty seconds of audio, around a
/// second of compute). The pass resumes from `nextChunk`, and the chunks before it are never
/// transcribed twice.
///
/// ### What makes a checkpoint usable
///
/// It is only valid against the exact chunking it was written for. `ChunkPlan` cuts at a fixed
/// stride from sample zero, so the same `sampleCount` and `chunkSeconds` always produce the same
/// ranges — but a different engine produces different text, and mixing two engines' segments into
/// one transcript would label it with the wrong `engine`. `isCompatible` checks all three, and a
/// pass that finds a mismatch starts again from zero rather than trusting it.
///
/// ### Where it lives
///
/// Beside the outbox entry, owned by `SyncQueue`, so that the two can never disagree about whether
/// a recording exists: discarding the entry deletes its checkpoint (the discard guarantee — text of
/// a recording the user deleted must not survive the delete), attaching the transcript deletes it,
/// and a checkpoint is never written for an entry that is not there.
public struct TranscriptCheckpoint: Codable, Equatable, Sendable {

    /// Bumped if the shape changes incompatibly. A checkpoint with another version is ignored —
    /// that costs a restart from zero, never a wrong transcript.
    public static let currentVersion = 1

    public let version: Int
    public let clientId: UUID
    /// `ChunkedTranscriber`'s engine identifier — what ends up in `transcripts.engine`.
    public let engine: String
    public let chunkSeconds: Int
    public let sampleCount: Int
    public let chunkCount: Int

    /// Segments for the chunks already done, in order. Chunks that produced no text (silence) or
    /// that failed are absent, exactly as they would be in a pass that ran without stopping.
    public private(set) var segments: [TranscriptSegment]

    /// **The resume cursor.** Every chunk with an index below this is finished — transcribed,
    /// found silent, or failed and skipped — and will not be attempted again.
    public private(set) var nextChunk: Int

    /// Chunks that threw and were skipped, kept so the log can say which audio has no text.
    public private(set) var skippedChunks: [Int]

    public init(
        clientId: UUID, engine: String, chunkSeconds: Int, sampleCount: Int, chunkCount: Int
    ) {
        self.version = Self.currentVersion
        self.clientId = clientId
        self.engine = engine
        self.chunkSeconds = chunkSeconds
        self.sampleCount = sampleCount
        self.chunkCount = chunkCount
        self.segments = []
        self.nextChunk = 0
        self.skippedChunks = []
    }

    /// Whether this checkpoint describes the pass about to run, and so can be resumed from.
    public func isCompatible(
        clientId: UUID, engine: String, chunkSeconds: Int, sampleCount: Int, chunkCount: Int
    ) -> Bool {
        version == Self.currentVersion
            && self.clientId == clientId
            && self.engine == engine
            && self.chunkSeconds == chunkSeconds
            && self.sampleCount == sampleCount
            && self.chunkCount == chunkCount
            && nextChunk >= 0 && nextChunk <= chunkCount
    }

    /// Record that the chunk at `nextChunk` is done.
    ///
    /// Only ever the next one: chunks are transcribed strictly in order, so "done" is a prefix and
    /// a single integer describes it. Out-of-order recording is a programming error and is refused
    /// rather than silently leaving a hole a resume would never fill.
    public mutating func complete(chunk index: Int, segment: TranscriptSegment?) {
        guard index == nextChunk, index < chunkCount else { return }
        if let segment { segments.append(segment) }
        nextChunk += 1
    }

    /// Record that the chunk at `nextChunk` threw and was skipped.
    public mutating func skip(chunk index: Int) {
        guard index == nextChunk, index < chunkCount else { return }
        skippedChunks.append(index)
        nextChunk += 1
    }

    public var isComplete: Bool { nextChunk >= chunkCount }

    /// 0...1, what the progress bar should say on resuming.
    public var fraction: Double {
        chunkCount == 0 ? 1 : Double(nextChunk) / Double(chunkCount)
    }
}
