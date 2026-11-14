import Foundation

/// Runs two speech engines over the same audio and marks where they disagreed.
///
/// A `Transcriber` that is made of two `Transcriber`s, which is the whole reason the protocol
/// exists: `ChunkedTranscriber` does not know or care that there are two engines behind it, the
/// chunk boundaries are unchanged, the segment timings are unchanged, and the payload shape is
/// unchanged. The only thing that differs is that some chunks' text now contains markers.
///
/// ### Why this runs after Stop and could not have run during the recording
///
/// This is the same trade the live preview lost, made in the opposite direction, and the
/// difference is entirely about *when*.
///
/// The live pass held ~461 MB of Parakeet resident for ninety minutes in a **backgrounded** app.
/// Backgrounded is the operative word: jetsam reclaims from background processes first, and an app
/// that is recording a lecture in a pocket is the single worst place to be holding half a gigabyte
/// for a feature the user is not looking at. That is why it went.
///
/// This pass holds Parakeet *and* Whisper — ~461 MB plus ~150 MB — for the few minutes after Stop,
/// with the app **foregrounded** and the user watching a progress bar. A foregrounded app has a
/// far higher jetsam limit and is the last thing the system reclaims from. The peak is larger and
/// it is affordable, because the window is short and the app is in front of the user. The memory
/// the live pass gave back is what pays for it; see the note on peak below.
///
/// ### Peak memory, stated plainly
///
/// During the pass after Stop this process holds, at once:
///
/// - the decoded lecture as one `[Float]`: ~344 MB for ninety minutes at 16 kHz (`CaptureCoordinator.decode`)
/// - Parakeet TDT v3: ~461 MB
/// - Whisper base.en: ~150 MB
///
/// which is roughly **955 MB peak**, against ~805 MB for the single-engine pass that preceded it.
/// The second engine costs about 150 MB at the peak and it is spent while foregrounded. The
/// 344 MB array is the largest single item and the obvious next thing to fix — streaming chunks
/// off the file would remove nearly all of it — but that is not this change's business.
///
/// ### Why the engines run in sequence rather than concurrently
///
/// Both want the Neural Engine. Running them at the same time does not halve the wall clock — it
/// contends for one accelerator — and it does raise the peak, because two sets of intermediate
/// activation tensors are live instead of one. Sequential costs a little wall clock and is the
/// cheaper of the two in the resource that actually kills the app.
public actor DualEngineTranscriber: Transcriber, ModelDownloading {

    /// Reported as the engine for the combined result. Not `.parakeet`: what is stored is not what
    /// Parakeet said, and a transcript labelled with an engine that did not produce it is a lie in
    /// the database that nobody would ever catch.
    public nonisolated var engine: TranscriptionEngine { .dual }

    private let primary: any Transcriber
    private let secondary: any Transcriber

    /// Skip the second engine when the first reports at least this much confidence.
    ///
    /// **Nil by default, and the default is the honest answer rather than the cheap one.**
    ///
    /// Confidence is genuinely available — this is not a case of inventing a signal. Parakeet
    /// reports the mean of its token-level softmax probabilities (FluidAudio's
    /// `calculateConfidence`, clamped to 0.1...1.0), and Whisper reports average log-probability
    /// per segment. So gating the second engine on it is implementable, and it would be a large
    /// saving: skipping Whisper on the 90% of chunks that are ordinary prose would cut the second
    /// engine's cost by roughly that much.
    ///
    /// The reason it is off is that the number is a **mean over a whole 30-second chunk**, and the
    /// failure this feature exists to catch is one word in eighty. A chunk of confident, fluent
    /// lecturing with a single destroyed π in it scores almost exactly as well as the same chunk
    /// without one — the other seventy-nine tokens drown it. So a confidence gate would skip the
    /// second engine on precisely the chunks where it was needed, and run it on the ones where the
    /// audio was bad and both engines were going to be wrong anyway. It is a saving that removes
    /// the feature.
    ///
    /// A *token*-level confidence would be a different matter, and FluidAudio does compute one
    /// before averaging it away; surfacing it is the change that would make gating work. Until
    /// then this knob exists, is documented, and is nil — and whether it can be turned on is a
    /// question for `TranscriptionAccuracy` against real lectures, not for an argument here.
    private let confidenceFloor: Float?

    /// How many chunks took the second engine, and how many were skipped. Logged at the end so
    /// the gate above can be evaluated from a real lecture rather than guessed at.
    private var secondOpinions = 0
    private var skipped = 0

    public init(
        primary: any Transcriber,
        secondary: any Transcriber,
        confidenceFloor: Float? = nil
    ) {
        self.primary = primary
        self.secondary = secondary
        self.confidenceFloor = confidenceFloor
    }

    // MARK: - Lifecycle

    /// Load both. **The secondary is allowed to fail.**
    ///
    /// If Whisper cannot be loaded — no disk space for the download, no network on first run, a
    /// corrupt cache — the right outcome is the transcript Murmur produced yesterday, not an
    /// error. `transcribe` below checks readiness per chunk and degrades to the primary alone, so
    /// a missing second engine costs the marks and nothing else.
    ///
    /// The primary's failure is *not* swallowed: without it there is no transcript at all, and
    /// pretending otherwise would hand the user an empty lecture.
    public func prepare() async throws {
        try await prepare(progress: nil)
    }

    /// The same load, with somewhere for the download to be seen.
    ///
    /// Only the primary reports, and only if it can: it is the 600 MB half, it is the half whose
    /// absence means no transcript at all, and it is the one that was silently failing on the
    /// user's phone. The secondary's ~150 MB is still allowed to fail quietly, exactly as below —
    /// reporting its progress would put a second, competing percentage on a screen that is
    /// answering one question.
    ///
    /// A `ModelDownloading` cast rather than a protocol requirement on `Transcriber`, so a test
    /// double does not have to grow a download it does not have.
    public func prepare(progress: (@Sendable (ModelLoadProgress) -> Void)?) async throws {
        if let reporting = primary as? any ModelDownloading {
            try await reporting.prepare(progress: progress)
        } else {
            try await primary.prepare()
        }
        do {
            try await secondary.prepare()
        } catch {
            murmurLog(.error, Log.asr, "asr",
                      "second engine unavailable, transcribing with one: \(error.localizedDescription)")
        }
    }

    public func warmUp() async {
        await primary.warmUp()
        if await secondary.isReady() { await secondary.warmUp() }
    }

    /// Ready when the *primary* is. A dual pass with one engine still produces a transcript; a
    /// dual pass with none does not.
    public func isReady() async -> Bool { await primary.isReady() }

    public func shutdown() async {
        await primary.shutdown()
        await secondary.shutdown()
    }

    /// Release only the second engine, keeping the first resident.
    ///
    /// Called when the pass after Stop finishes. The asymmetry is deliberate and is the other half
    /// of the memory argument: the primary is shared process-wide and stays loaded so the *next*
    /// recording does not pay a cold load, exactly as it always has. The secondary is the 150 MB
    /// that is only defensible while the app is foregrounded and transcribing, so it goes the
    /// moment that stops being true rather than lingering into the background where the live
    /// pass's mistake was made.
    public func shutdownSecondary() async {
        await secondary.shutdown()
        murmurLog(.info, Log.asr, "asr", String(
            format: "dual pass done: %d chunks got a second opinion, %d skipped on confidence",
            secondOpinions, skipped
        ))
        secondOpinions = 0
        skipped = 0
    }

    // MARK: - Transcription

    public func transcribe(_ samples: [Float]) async throws -> TranscriptionResult {
        let first = try await primary.transcribe(samples)

        if let floor = confidenceFloor, first.confidence >= floor {
            skipped += 1
            return first
        }

        // A second engine that is not loaded, or that throws on this chunk, costs the marks and
        // nothing else. `try?` rather than a `do`/`catch` that logs: on a ninety-minute lecture
        // with a missing model that is 180 identical log lines, and the one line that matters is
        // already written by `prepare`.
        guard await secondary.isReady(), let second = try? await secondary.transcribe(samples) else {
            return first
        }

        secondOpinions += 1
        let combined = TranscriptCombiner.combine(primary: first.text, secondary: second.text)

        return TranscriptionResult(
            text: combined,
            duration: first.duration,
            // Both engines' time, because both were spent. Reporting only the primary's would make
            // `realTimeFactor` — which exists to police the latency budget — describe a pass that
            // did not happen.
            processingTime: first.processingTime + second.processingTime,
            engine: .dual,
            // The lower of the two. Confidence on a combined result means "how much of this is
            // agreed", and the optimistic reading of two engines is not something any downstream
            // reader should be handed.
            confidence: min(first.confidence, second.confidence)
        )
    }
}
