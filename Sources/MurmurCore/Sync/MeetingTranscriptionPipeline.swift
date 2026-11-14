import AVFoundation
import Foundation
import MurmurKit

/// The three fallible steps, wired to this Mac's real model and real files.
///
/// Everything *about the order these are called in* lives on the other side of this seam, in
/// `CaptureFinisher`, where both test runners can reach it. Everything that needs a Neural Engine
/// and a 600 MB download is here, where neither can. That split is the reason the ordering bug is
/// now testable at all; see `MeetingSync`.
///
/// A `struct` with one reference to the shared `ModelManager`, so it holds no weights of its own:
/// a pipeline with its own transcriber would be a second copy of the model the app already has
/// resident for dictation.
struct MeetingTranscriptionPipeline: TranscriptionPipeline {

    /// The app's one model, main-actor isolated because its `state` drives the menu bar. Shared,
    /// never owned.
    let models: ModelManager

    /// How long to wait for a model that is still downloading before calling it unavailable.
    ///
    /// Generous, because the thing being waited for is a 600 MB fetch over whatever connection a
    /// lecture theatre has, and the cost of giving up early is a lecture that says it could not be
    /// transcribed when it could have been. Bounded at all, because the alternative is a resume
    /// that hangs for ever on a Mac with no network and never tells the user anything.
    static let modelWait: Duration = .seconds(20 * 60)

    /// Polled rather than awaited, and the comment is here because that deserves justification.
    /// `ModelManager.load()` is fire-and-forget — its task is private and there is no handle to
    /// await — and giving it one would change a type the dictation path depends on for the benefit
    /// of this one caller. A quarter-second poll against an `@Observable` state that changes at
    /// most a handful of times per load is cheap and cannot deadlock.
    private static let pollInterval: Duration = .milliseconds(250)

    /// How long to give `load()`'s task to reach the main actor and say it has started. Short:
    /// this is one hop, not a download.
    private static let startWait: Duration = .seconds(5)

    // MARK: - The three steps

    /// Make sure the speech model is loaded, starting the download if it has never been fetched.
    ///
    /// **This is the step that cost the user four lectures**, and it is the reason the outbox entry
    /// is written before this function is ever called. A throw from here is reported as
    /// `.speechModelUnavailable` and puts a card on screen that says so and offers the download.
    func prepare() async throws {
        if await isReady { return }

        await MainActor.run { models.load() }

        // **Wait for the load to actually begin before believing a failure.** `load()` starts a
        // task and returns; the state does not change on this turn of the main actor. So a
        // `.failed` read immediately afterwards is the *previous* attempt's — which is precisely
        // the state a user pressing "Finish transcribing" after a failed download is in — and
        // reporting it would make every retry fail instantly without trying anything.
        let startingUp = ContinuousClock.now.advanced(by: Self.startWait)
        while ContinuousClock.now < startingUp {
            if await isReady { return }
            if await isBusy { break }
            try await Task.sleep(for: Self.pollInterval)
        }

        let deadline = ContinuousClock.now.advanced(by: Self.modelWait)
        while ContinuousClock.now < deadline {
            if await isReady { return }
            if let failure = await loadFailure {
                throw TranscriptionError.engineFailed(failure)
            }
            try await Task.sleep(for: Self.pollInterval)
        }
        throw TranscriptionError.engineFailed(
            "the speech model did not finish loading"
        )
    }

    /// Read the recording back as 16 kHz mono Float32 — the format the model wants, and exactly
    /// what `MeetingAudioFile.Writer` wrote, so there is nothing to convert.
    ///
    /// `processingFormat` is asserted rather than assumed: failing with a sentence beats feeding
    /// the model 48 kHz stereo, which produces a chipmunk transcript rather than an error.
    ///
    /// Note this loads the whole recording into memory — ~353 MB for a 92-minute class at 32-bit
    /// float. `ChunkedTranscriber` bounds what the *model* sees, not what the process holds.
    /// Streaming from the file would fix that and is not this task's business.
    nonisolated func decode(_ audio: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: audio)
        let format = file.processingFormat

        guard format.commonFormat == .pcmFormatFloat32,
              format.channelCount == AVAudioChannelCount(AudioFormat.channelCount),
              format.sampleRate == AudioFormat.sampleRate
        else {
            throw TranscriptionError.engineFailed(
                "recording is \(format.sampleRate) Hz / \(format.channelCount) ch, expected "
                + "\(AudioFormat.sampleRate) Hz mono"
            )
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else {
            throw TranscriptionError.engineFailed("could not allocate a read buffer")
        }

        var samples: [Float] = []
        samples.reserveCapacity(Int(file.length))
        // Driven by `framePosition` against `length`, not by waiting for a zero-length read:
        // `AVAudioFile.read(into:)` **throws** at end of file rather than returning an empty
        // buffer, so a loop that breaks on zero consumes the file and then throws eofErr. The
        // iPhone learned that the expensive way — see `CaptureCoordinator.decode`.
        while file.framePosition < file.length {
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            if let channel = buffer.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            }
        }
        return samples
    }

    /// Through `ChunkedTranscriber`, which is what makes a 92-minute class transcribable at all:
    /// the engines take seconds of audio, not hours, and it is also what produces the timed
    /// segments a bookmark can scrub to.
    func transcribe(
        _ samples: [Float], progress: @escaping @Sendable (Double) -> Void
    ) async throws -> TranscriptPayload {
        guard let transcriber = await MainActor.run(body: { models.transcriber }) else {
            // Reachable when `prepare()` succeeded and the model was then swapped out from under
            // this pass — the user changing engines in Settings mid-transcription.
            throw TranscriptionError.modelNotLoaded
        }
        return try await ChunkedTranscriber(transcriber: transcriber)
            .transcribe(samples, progress: progress)
    }

    /// Nothing to release. The Mac keeps one model resident for the life of the app because
    /// dictation needs it warm at any instant — that is `ModelManager`'s whole contract — so
    /// unloading it after a meeting would make the next hotkey press pay a cold load. The
    /// iPhone's implementation does release its second engine, because there the model is loaded
    /// *for* the transcription and nothing else is waiting on it.
    func finishedPass() async {}

    // MARK: - Reading the model's state

    private var isReady: Bool {
        get async { await MainActor.run { models.state.isReady && models.transcriber != nil } }
    }

    private var isBusy: Bool {
        get async { await MainActor.run { models.state.isBusy } }
    }

    private var loadFailure: String? {
        get async {
            await MainActor.run {
                if case .failed(let message) = models.state { return message }
                return nil
            }
        }
    }
}
