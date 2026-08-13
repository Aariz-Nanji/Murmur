import Foundation

// The whole file is conditional on the ASR SDK being linked.
//
// Murmur is useful without it — the hotkey, audio capture, HUD and text insertion all work,
// driven by the test engine — so a build without FluidAudio is a legitimate configuration
// rather than a broken one. `ModelManager` picks the test engine when this type is absent.
#if canImport(FluidAudio)
import FluidAudio

/// The default engine: NVIDIA's Parakeet TDT v3, converted to CoreML and driven by FluidAudio.
///
/// Why this model: it runs on the Apple Neural Engine (so it barely touches the CPU and doesn't
/// heat the machine), it is roughly two orders of magnitude faster than real time on Apple
/// Silicon, and — unusually for a small ASR model — it emits punctuation and capitalisation
/// itself. That last point is why Murmur's post-processing can stay purely deterministic and
/// still produce text you'd actually send to someone (FR-3).
///
/// An actor, because CoreML inference must not run on the main actor and the model handle must
/// not be touched from two dictations at once.
public actor ParakeetTranscriber: Transcriber {

    public nonisolated var engine: TranscriptionEngine { .parakeet }

    private var manager: AsrManager?
    private var models: AsrModels?
    private let modelDirectory: URL

    /// Shortest audio worth sending to the model. Below this the result is always noise.
    private let minimumSamples = Int(0.2 * AudioRecorder.targetSampleRate)

    public init(modelDirectory: URL = AppPaths.models) {
        self.modelDirectory = modelDirectory
    }

    // MARK: - Lifecycle

    /// Download (first run only) and load the models, then keep them resident.
    ///
    /// `progress` is invoked on an arbitrary queue by FluidAudio, hence `@Sendable`; callers
    /// hop to the main actor themselves. It is deliberately typed in Murmur's own terms rather
    /// than FluidAudio's, so nothing above this file has to import the SDK.
    public func prepare(progress: (@Sendable (ModelLoadProgress) -> Void)? = nil) async throws {
        if manager != nil { return }

        murmurLog(.info, Log.asr, "asr", "loading Parakeet TDT v3 from \(modelDirectory.path)")
        let started = Date()

        do {
            let models = try await AsrModels.downloadAndLoad(
                to: modelDirectory,
                version: .v3,
                progressHandler: progress.map { handler in
                    { (update: DownloadProgress) in
                        handler(ModelLoadProgress(update))
                    }
                }
            )
            let manager = AsrManager(config: .default, models: models)
            self.models = models
            self.manager = manager

            let elapsed = Date().timeIntervalSince(started)
            murmurLog(.info, Log.asr, "asr", String(format: "models ready in %.2f s", elapsed))
        } catch {
            murmurLog(.error, Log.asr, "asr", "model load failed: \(error.localizedDescription)")
            throw TranscriptionError.engineFailed(error.localizedDescription)
        }
    }

    public func prepare() async throws {
        try await prepare(progress: nil)
    }

    /// One dummy inference on silence. CoreML defers a lot of work — weight paging, ANE
    /// compilation — until the first prediction, so without this the user's first dictation
    /// pays a multi-second tax that never shows up again (§7.2).
    public func warmUp() async {
        guard manager != nil else { return }
        let started = Date()
        let silence = [Float](repeating: 0, count: Int(AudioRecorder.targetSampleRate))
        _ = try? await runInference(on: silence)
        murmurLog(.info, Log.asr, "asr",
                  String(format: "warm-up inference took %.0f ms", Date().timeIntervalSince(started) * 1000))
    }

    public func isReady() async -> Bool { manager != nil }

    public func shutdown() async {
        await manager?.cleanup()
        manager = nil
        models = nil
    }

    // MARK: - Transcription

    public func transcribe(_ samples: [Float]) async throws -> TranscriptionResult {
        guard manager != nil else { throw TranscriptionError.modelNotLoaded }
        guard samples.count >= minimumSamples else { throw TranscriptionError.audioTooShort }

        let started = Date()
        let result = try await runInference(on: samples)
        let processingTime = Date().timeIntervalSince(started)

        let duration = Double(samples.count) / AudioRecorder.targetSampleRate
        murmurLog(.info, Log.asr, "asr", String(
            format: "transcribed %.2f s in %.0f ms (%.0f× real time)",
            duration, processingTime * 1000, processingTime > 0 ? duration / processingTime : 0
        ))

        return TranscriptionResult(
            text: result.text,
            duration: duration,
            processingTime: processingTime,
            engine: .parakeet,
            confidence: result.confidence
        )
    }

    private func runInference(on samples: [Float]) async throws -> ASRResult {
        guard let manager else { throw TranscriptionError.modelNotLoaded }
        do {
            // A fresh decoder state per utterance: Murmur dictates independent snippets, so
            // carrying RNN-T state across them would let one sentence bias the next.
            var decoderState = try TdtDecoderState()
            return try await manager.transcribe(samples, decoderState: &decoderState)
        } catch {
            throw TranscriptionError.engineFailed(error.localizedDescription)
        }
    }
}

/// FluidAudio's download progress, restated in Murmur's own vocabulary so that `ModelManager`
/// and the onboarding UI never import the ASR SDK.
extension ModelLoadProgress {
    init(_ progress: DownloadProgress) {
        switch progress.phase {
        case .listing:
            self.init(fraction: progress.fractionCompleted, phase: .preparing)
        case .downloading(let completed, let total):
            self.init(
                fraction: progress.fractionCompleted,
                phase: .downloading(completedFiles: completed, totalFiles: total)
            )
        case .compiling(let name):
            self.init(fraction: progress.fractionCompleted, phase: .compiling(modelName: name))
        }
    }
}

#endif
