import Foundation

// Conditional on the SDK for the same reason `ParakeetTranscriber` is: a build without it is a
// legitimate configuration, and the test harness compiles this target with plain `swiftc` and no
// package graph at all.
#if canImport(WhisperKit)
import WhisperKit

/// The second opinion: OpenAI's Whisper, converted to CoreML by Argmax.
///
/// ### What it is for, which is not "being better than Parakeet"
///
/// It is not better. On ordinary lecture prose Parakeet is faster, punctuates by itself, and is
/// at least as accurate. Whisper earns its place because it is **wrong in different places** — a
/// different architecture (encoder-decoder with a language-model-ish decoder, against Parakeet's
/// RNN-T) trained on a different and much larger corpus, which includes a great deal of technical
/// and lecture audio. Where Parakeet hears "the radium", Whisper has a real chance of hearing
/// "the radian", because it has heard the word before in this context.
///
/// Two engines that failed in the *same* places would be worth nothing here: they would agree
/// confidently on the wrong answer and the combined transcript would be the single-engine one with
/// extra memory cost. The value is entirely in the decorrelation.
///
/// ### Which model, and why a small one
///
/// `openai_whisper-base.en`. Around 150 MB of weights, against Parakeet's ~461 MB, and both are
/// resident at once during the pass after Stop. A `small.en` would be more accurate and would take
/// the pair to roughly 1 GB on a phone that is also holding the decoded lecture — see the note on
/// peak memory in `DualEngineTranscriber`. English-only (`.en`) rather than multilingual: the
/// monolingual variants are meaningfully better at English at the same size, and Murmur has no
/// language picker.
///
/// This is a first choice, not a settled one, and it is the obvious thing to revisit once
/// `TranscriptionAccuracy` has been pointed at real lectures: if `base.en` disagrees with Parakeet
/// constantly and adds nothing but noise, a larger model that disagrees *usefully* is the fix, and
/// the harness is what would show that.
///
/// An actor for the same reasons Parakeet is one: CoreML inference must stay off the main actor,
/// and one model handle must not serve two calls at once.
public actor WhisperKitTranscriber: Transcriber {

    public nonisolated var engine: TranscriptionEngine { .whisperKit }

    /// The model repository variant. Downloaded from Hugging Face on first use, then cached on
    /// disk by WhisperKit itself.
    public static let modelVariant = "openai_whisper-base.en"

    /// The loaded model, in a box that can cross an isolation boundary.
    ///
    /// **`WhisperKit` is an `open class` with mutable public properties and no `Sendable`
    /// conformance**, and its `transcribe` is a nonisolated `async` method. Under Swift 6 strict
    /// concurrency that combination is rejected outright: calling it on a value stored in an actor
    /// sends a non-`Sendable` instance out of the actor's region, which the compiler reports as
    /// "sending 'kit' risks causing data races". It is not a false positive — the class really is
    /// unsynchronised.
    ///
    /// The box is what makes the promise explicit rather than implicit. `@unchecked` is carrying
    /// exactly one claim: **this actor is the only thing in the process that ever touches the
    /// instance, and an actor serialises its own calls**, so there is never a second caller to
    /// race with. The instance is created in `prepare`, used only by `runInference`, and dropped
    /// in `shutdown`, all of which are actor-isolated; the box itself is `let` and immutable.
    ///
    /// The alternative — dropping the actor and making the whole type `@unchecked Sendable` —
    /// would move the same unchecked claim up a level and cover *every* stored property with it,
    /// including the ones the compiler is currently checking properly. Boxing the one genuinely
    /// foreign value keeps the escape hatch the size of the problem.
    private struct Loaded: @unchecked Sendable {
        let kit: WhisperKit
    }

    private var loaded: Loaded?
    private let modelDirectory: URL

    /// Whisper's encoder takes a fixed 30-second window and pads anything shorter, so unlike
    /// Parakeet there is no hard floor — but sub-0.2 s audio is noise either way, and matching
    /// Parakeet's floor keeps the two engines refusing the same chunks. A chunk one engine
    /// accepts and the other rejects is a chunk with no second opinion, which is worth avoiding
    /// for free.
    private let minimumSamples = Int(0.2 * AudioFormat.sampleRate)

    public init(modelDirectory: URL = AppPaths.models) {
        self.modelDirectory = modelDirectory
    }

    // MARK: - Lifecycle

    public func prepare() async throws {
        if loaded != nil { return }

        murmurLog(.info, Log.asr, "asr", "loading \(Self.modelVariant)")
        let started = Date()

        do {
            // `download: true` is what makes the first run work on a phone that has never had
            // this model. It is also the only network access this engine ever makes; after the
            // first success everything is served from `modelDirectory`, which is what goal G3
            // ("no network once the model is downloaded") requires.
            let config = WhisperKitConfig(
                model: Self.modelVariant,
                downloadBase: modelDirectory,
                computeOptions: Self.computeOptions,
                verbose: false,
                logLevel: .error,
                prewarm: false,
                load: true,
                download: true
            )
            loaded = Loaded(kit: try await WhisperKit(config))
            murmurLog(.info, Log.asr, "asr",
                      String(format: "%@ ready in %.2f s", Self.modelVariant, Date().timeIntervalSince(started)))
        } catch {
            murmurLog(.error, Log.asr, "asr", "WhisperKit load failed: \(error.localizedDescription)")
            throw TranscriptionError.engineFailed(error.localizedDescription)
        }
    }

    /// Which compute units the four Whisper models use.
    ///
    /// **On iPhone the mel spectrogram runs on the CPU, not WhisperKit's default of CPU-and-GPU.**
    /// Transcription now runs with the phone locked, inside a `BGContinuedProcessingTask`, and iOS
    /// does not let a backgrounded app use the GPU unless the task declared it — which needs the
    /// `continued-processing.gpu` entitlement this app does not have. A GPU dispatch from the
    /// background fails, and every chunk's second opinion with it. The mel front end is a small
    /// FFT; on the CPU it costs a few milliseconds a chunk. The encoder and decoder stay on the
    /// Neural Engine, which background work may use. Parakeet (FluidAudio) already defaults to
    /// CPU-and-Neural-Engine, so with this nothing in a pass touches the GPU.
    ///
    /// The Mac keeps WhisperKit's defaults: it has no background restriction to satisfy.
    private static var computeOptions: ModelComputeOptions? {
        #if os(iOS)
        return ModelComputeOptions(melCompute: .cpuOnly)
        #else
        return nil
        #endif
    }

    /// One inference on silence, so the first real chunk does not pay for CoreML's lazy weight
    /// paging and ANE compilation. Same reasoning as `ParakeetTranscriber.warmUp`.
    public func warmUp() async {
        guard loaded != nil else { return }
        let started = Date()
        _ = try? await runInference(on: [Float](repeating: 0, count: Int(AudioFormat.sampleRate)))
        murmurLog(.info, Log.asr, "asr",
                  String(format: "WhisperKit warm-up took %.0f ms", Date().timeIntervalSince(started) * 1000))
    }

    public func isReady() async -> Bool { loaded != nil }

    /// Releases the model. **Called on the normal path**, unlike Parakeet's — see the note on
    /// `DualEngineTranscriber.shutdownSecondary`. This is the engine whose whole cost argument is
    /// that it is resident only while the app is foregrounded and the user is watching a progress
    /// bar.
    public func shutdown() async {
        loaded = nil
    }

    // MARK: - Transcription

    public func transcribe(_ samples: [Float]) async throws -> TranscriptionResult {
        guard loaded != nil else { throw TranscriptionError.modelNotLoaded }
        guard samples.count >= minimumSamples else { throw TranscriptionError.audioTooShort }

        let started = Date()
        let result = try await runInference(on: samples)
        let processingTime = Date().timeIntervalSince(started)
        let duration = Double(samples.count) / AudioFormat.sampleRate

        return TranscriptionResult(
            text: result.text,
            duration: duration,
            processingTime: processingTime,
            engine: .whisperKit,
            confidence: result.confidence
        )
    }

    private func runInference(on samples: [Float]) async throws -> (text: String, confidence: Float) {
        guard let loaded else { throw TranscriptionError.modelNotLoaded }
        return try await Self.infer(loaded, samples: samples)
    }

    /// The actual call into WhisperKit, off this actor.
    ///
    /// `nonisolated` and `static`, taking the box as a parameter. Both are load-bearing. A method
    /// on the actor would have to send `self`, and `self` holds the non-`Sendable` model — which is
    /// the diagnostic this arrangement exists to answer honestly rather than silence. Taking the
    /// `Sendable` box instead means the only thing crossing the boundary is a value that is safe to
    /// cross, and the model never leaves the region it is used in.
    ///
    /// It returns a plain tuple of `String` and `Float` rather than WhisperKit's own result type,
    /// so nothing non-`Sendable` has to come *back* across either — and, incidentally, so no
    /// caller above this line ever needs to import WhisperKit.
    private nonisolated static func infer(
        _ loaded: Loaded,
        samples: [Float]
    ) async throws -> (text: String, confidence: Float) {
        do {
            // `withoutTimestamps` and no word timings: Murmur's timeline comes from chunk
            // boundaries and absolute sample indices, so per-word times would be computed, carried
            // and thrown away. `temperatureFallbackCount: 0` keeps a hard chunk from silently
            // costing several extra decodes — this engine is already the expensive half of the
            // pass, and the fallback ladder is worth more to a product that has only one engine
            // than to one that has a second reading to fall back on instead.
            let options = DecodingOptions(
                verbose: false,
                task: .transcribe,
                language: "en",
                temperatureFallbackCount: 0,
                usePrefillPrompt: false,
                skipSpecialTokens: true,
                withoutTimestamps: true
            )
            let results = try await loaded.kit.transcribe(audioArray: samples, decodeOptions: options)

            let text = results.map(\.text).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // Whisper reports average log-probability per segment. Exponentiating turns it back
            // into something on the same 0...1 scale Parakeet's mean-softmax confidence uses, so
            // the two are at least comparable in kind. Neither is calibrated and nothing branches
            // on the absolute value — see `DualEngineTranscriber.confidenceFloor`.
            let logProbs = results.flatMap(\.segments).map { Double($0.avgLogprob) }
            let confidence = logProbs.isEmpty
                ? 1
                : Float(exp(logProbs.reduce(0, +) / Double(logProbs.count)))

            return (text, min(1, max(0, confidence)))
        } catch {
            throw TranscriptionError.engineFailed(error.localizedDescription)
        }
    }
}

#endif
