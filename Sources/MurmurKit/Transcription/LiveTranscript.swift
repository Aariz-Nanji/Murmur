import Foundation

/// Which whole chunks of a still-growing recording have become transcribable.
///
/// The arithmetic behind the live pass, kept here — pure, no AVFoundation, no file — because it
/// is the part that can actually be wrong. The rest of the tail reader is "open the file, read
/// these frames"; this is the part that decides *which* frames, and getting it wrong means a
/// transcript with a gap, a repeat, or a boundary in a different place from the authoritative
/// pass.
///
/// Three invariants, and each one is a test:
///
/// - **Whole chunks only.** A partial chunk is never emitted. If it were, the same audio would be
///   cut twice — once short now, once full later — and the preview would repeat itself.
/// - **Contiguous and gapless.** Each range starts where the last ended, from sample zero.
/// - **The same boundaries `ChunkPlan` uses.** Both cut at `sampleRate × chunkSeconds` from zero,
///   so chunk *k* holds exactly the same samples whether it was taken during the recording or
///   after it. That is what makes the live result comparable to the post-stop one at all — and
///   `ParakeetTranscriber.runInference` builds a fresh `TdtDecoderState` per call, so no model
///   state crosses a boundary to make the two differ either.
///
/// What it deliberately does **not** do is emit the final partial chunk. The live pass only ever
/// sees a growing file; the tail below a chunk boundary is the post-stop pass's business, and
/// `ChunkPlan` cuts it there. See `ChunkPlan.minimumFinalChunkSeconds`.
public struct LiveChunkCursor: Sendable, Equatable {

    /// How many samples make one chunk. Matches `ChunkedTranscriber.chunkSeconds`.
    public let chunkSamples: Int

    /// How much of the recording has already been handed out. Only ever moves forward.
    public private(set) var consumedSamples: Int = 0

    public init(chunkSeconds: Int = 30) {
        self.chunkSamples = max(0, Int(AudioFormat.sampleRate) * chunkSeconds)
    }

    /// The chunks that are newly complete now that the file holds `availableSamples` frames.
    ///
    /// Returns several at once when the reader has fallen behind — which it does after a thermal
    /// suspension, or simply because a 30 s chunk takes a moment to transcribe on a phone that is
    /// also recording. Returning them in order rather than skipping to the newest is deliberate:
    /// the preview is a transcript, and a transcript with a hole in it is not a faster transcript.
    ///
    /// A shrinking `availableSamples` yields nothing rather than rewinding. It should be
    /// impossible — a recording only grows — but the count comes from re-opening a file that is
    /// being written to, and rewinding would re-emit audio the user has already seen.
    public mutating func take(availableSamples: Int) -> [Range<Int>] {
        guard chunkSamples > 0 else { return [] }
        var ranges: [Range<Int>] = []
        while consumedSamples + chunkSamples <= availableSamples {
            ranges.append(consumedSamples..<(consumedSamples + chunkSamples))
            consumedSamples += chunkSamples
        }
        return ranges
    }
}

/// The transcript as it stands while the lecture is still running.
///
/// A preview and nothing more. `CaptureCoordinator.finish` transcribes the finished file and that
/// result is what is sent, stored and shown afterwards — this never becomes the payload. Keeping
/// the two apart is what makes the whole live pass safe to fail: it is a reader of a file it never
/// writes, feeding a view, and if it stalls or is killed the recording and the transcript are
/// exactly what they would have been without it.
public struct LiveTranscript: Sendable, Equatable {

    public struct Line: Sendable, Equatable, Identifiable {
        /// Absolute sample bounds in the recording — the same numbers `ChunkPlan` would produce.
        public let range: Range<Int>
        public let text: String

        /// Stable across updates because it is a position in the recording, not an array index.
        /// A `List` keyed on the index would re-animate every visible line each time a new one
        /// arrived at the end.
        public var id: Int { range.lowerBound }

        public var startMs: Int { Self.millis(range.lowerBound) }
        public var endMs: Int { Self.millis(range.upperBound) }

        public init(range: Range<Int>, text: String) {
            self.range = range
            self.text = text
        }

        static func millis(_ sample: Int) -> Int {
            Int((Double(sample) / AudioFormat.sampleRate * 1000).rounded())
        }
    }

    public private(set) var lines: [Line] = []

    public init(lines: [Line] = []) {
        self.lines = lines
    }

    public var isEmpty: Bool { lines.isEmpty }

    /// The chunk that just landed — what the recording screen shows in full.
    public var latest: Line? { lines.last }

    /// Everything before it, most recent first, so a view can fade them by position.
    public var earlier: [Line] { lines.dropLast().reversed() }

    /// One string, for logging and for the audit. Joined the way `ChunkedTranscriber` joins its
    /// segments, so the two are comparable without a second convention.
    public var fullText: String { lines.map(\.text).joined(separator: " ") }

    /// Record a chunk's text. Blank text is dropped rather than stored, matching
    /// `ChunkedTranscriber`, which does not emit a segment for a silent chunk — otherwise the
    /// audit below would count every silence as a mismatch.
    public mutating func append(_ text: String, range: Range<Int>) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lines.append(Line(range: range, text: trimmed))
    }

    /// The last `count` lines, oldest first. What the screen draws.
    public func recent(_ count: Int) -> [Line] {
        Array(lines.suffix(max(0, count)))
    }
}

/// How far the live pass's text drifted from the authoritative post-stop pass, chunk by chunk.
///
/// **This exists to answer one question and it is not a question about this build.** The live pass
/// ships as a preview; the post-stop pass is still what gets sent. Promoting the live result to
/// authoritative — which would remove the wait after Stop entirely — is only defensible if the two
/// agree, and "they should agree, here is the argument" is not evidence. So every recording that
/// ran a live pass logs this counter, and a term of real lectures decides it.
///
/// Compared on exactly the ranges both passes cut, which are the same ranges, so a mismatch means
/// the *text* differed rather than the audio. Any difference at all counts — not a normalised,
/// punctuation-insensitive one — because the claim under test is that the results are identical,
/// and a lenient comparison would only be able to disprove a claim nobody made.
public struct LiveTranscriptAudit: Sendable, Equatable {

    /// Chunks the live pass got to before Stop, and which the post-stop pass also cut.
    public let comparedChunks: Int
    /// Of those, how many produced different text.
    public let mismatchedChunks: Int
    /// Live chunks with no counterpart in the final transcript at all. Not a text difference —
    /// this is the post-stop pass having dropped a chunk (a failure it logged and skipped) where
    /// the live pass had text, or vice versa.
    public let unmatchedChunks: Int

    public init(comparedChunks: Int, mismatchedChunks: Int, unmatchedChunks: Int) {
        self.comparedChunks = comparedChunks
        self.mismatchedChunks = mismatchedChunks
        self.unmatchedChunks = unmatchedChunks
    }

    public var mismatchRate: Double {
        comparedChunks > 0 ? Double(mismatchedChunks) / Double(comparedChunks) : 0
    }

    /// One line for the log file.
    public var summary: String {
        String(
            format: "live-vs-final: %d/%d chunks differed (%.1f%%), %d unmatched",
            mismatchedChunks, comparedChunks, mismatchRate * 100, unmatchedChunks
        )
    }

    /// Line up the live lines against the final segments by start time and count the differences.
    ///
    /// Keyed on `startMs` rather than on position in the array, because neither side is dense: a
    /// silent chunk produces no segment on either side, and a failed chunk produces none on one.
    /// Comparing by index would report every chunk after the first silence as a mismatch and the
    /// counter would be noise.
    public static func compare(
        live: LiveTranscript,
        against segments: [TranscriptSegment]
    ) -> LiveTranscriptAudit {
        var finalByStart: [Int: String] = [:]
        for segment in segments {
            finalByStart[segment.startMs] = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var compared = 0
        var mismatched = 0
        var unmatched = 0

        for line in live.lines {
            guard let counterpart = finalByStart.removeValue(forKey: line.startMs) else {
                unmatched += 1
                continue
            }
            compared += 1
            if counterpart != line.text { mismatched += 1 }
        }

        // Whatever is left in the map is a final segment the live pass never reached. Everything
        // after the last complete chunk before Stop is expected to be here — that is the tail the
        // live pass by definition could not have — so it is only counted when it starts *before*
        // the live pass stopped.
        if let lastLiveStart = live.lines.last?.startMs {
            // `filter { }.count` and not `count(where:)`: the latter is gated on a newer stdlib
            // than this package's macOS 14 floor, and it is the kind of thing that compiles on the
            // machine it was written on and fails on the deployment target.
            unmatched += finalByStart.keys.filter { $0 < lastLiveStart }.count
        }

        return LiveTranscriptAudit(
            comparedChunks: compared,
            mismatchedChunks: mismatched,
            unmatchedChunks: unmatched
        )
    }
}
