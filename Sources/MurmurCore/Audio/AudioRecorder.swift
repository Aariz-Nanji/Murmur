// AVAudioPCMBuffer predates Sendable annotation; the converter input block below is
// invoked synchronously on the calling thread despite being typed @Sendable.
@preconcurrency import AVFoundation
import Accelerate
import Foundation
import MurmurKit

/// Captures microphone audio as 16 kHz mono Float32 — the format both ASR engines want (FR-2).
///
/// ### Why the conversion matters
/// The input device decides its own format: built-in mics are usually 44.1 or 48 kHz, AirPods
/// negotiate something else again, and channel counts vary. Handing 48 kHz samples to a model
/// that expects 16 kHz produces chipmunk audio and garbage transcripts (PRD §7.4), so every
/// buffer goes through `AVAudioConverter` from the *node's actual* format. We never assume.
///
/// ### Threading
/// The tap block runs on a real-time audio thread. It touches only `TapProcessor` — no
/// main-actor state, no logging, no allocation beyond the converter's own scratch buffers.
/// Samples come back to the app after `engine.stop()`, which guarantees the tap has quiesced.
@MainActor
public final class AudioRecorder {

    public enum RecorderError: LocalizedError {
        case noInputChannels
        case converterUnavailable
        case engineStartFailed(String)

        public var errorDescription: String? {
            switch self {
            case .noInputChannels:
                return "No microphone input is available. Check that a microphone is connected and that Murmur has microphone access."
            case .converterUnavailable:
                return "Could not convert audio from the microphone's format to 16 kHz mono."
            case .engineStartFailed(let detail):
                return "The audio engine failed to start: \(detail)"
            }
        }
    }

    private let engine = AVAudioEngine()
    private let accumulator = SampleAccumulator(sampleRate: AudioFormat.sampleRate)
    private var processor: TapProcessor?
    private var isRunning = false
    private var routeObserver: NSObjectProtocol?

    /// Latest smoothed level, 0...1, for the HUD meter. Updated ~30×/second while recording.
    public private(set) var level: Float = 0

    /// Called on the main actor whenever `level` changes.
    public var onLevel: (@MainActor (Float) -> Void)?

    /// How long a single recording may run before the buffer refuses more audio.
    public var maxDuration: TimeInterval = 300

    public init() {
        observeConfigurationChanges()
    }

    deinit {
        if let routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
        }
    }

    // MARK: - Pre-warm

    /// Get the engine ready at launch so the first dictation isn't slower than the rest (FR-2).
    ///
    /// `prepare()` allocates the engine's internal buffers and resolves the input device
    /// without opening the microphone — importantly, it does **not** light up the orange
    /// recording indicator. The tap is only installed when the user actually holds the key.
    ///
    /// Guarded on permission deliberately: touching `inputNode` makes AVAudioEngine open the
    /// audio device, which can pop the system microphone prompt. Firing that at launch — before
    /// onboarding has explained what Murmur is — is exactly the alarming, unexplained prompt
    /// this app should never produce. So we buffer-allocate now and defer the device work until
    /// the user has actually said yes.
    public func prewarm() {
        guard !isRunning else { return }
        accumulator.prepare(forSeconds: maxDuration)

        guard MicrophoneAuthorization.current() == .granted else {
            murmurLog(.debug, Log.audio, "audio", "skipping engine pre-warm until microphone access is granted")
            return
        }

        prepareEngineIfUsable(reason: "pre-warm")
    }

    /// `AVAudioEngine.prepare()`, but only when it cannot raise.
    ///
    /// `prepare()` reports a bad graph by raising an Objective-C exception, which Swift cannot
    /// catch. Two shapes of bad graph are real here:
    ///
    /// - **No nodes yet.** The engine's input node is created lazily, on first access. Preparing an
    ///   engine nothing has touched raises "required condition is false: inputNode != nullptr ||
    ///   outputNode != nullptr". That is exactly the state right after the user allows the
    ///   microphone in onboarding — this engine was built before there was permission to touch
    ///   the device — and the raise from inside a SwiftUI update is what left onboarding stuck
    ///   on the microphone step. So the input node is touched first, which creates it.
    /// - **No device.** An input node with a zero sample rate or no channels (no microphone,
    ///   or access just revoked) also fails to initialise. Skipped; `start()` reports it properly.
    private func prepareEngineIfUsable(reason: String) {
        let format = engine.inputNode.inputFormat(forBus: 0)
        guard Self.canPrepare(sampleRate: format.sampleRate, channels: format.channelCount) else {
            murmurLog(.debug, Log.audio, "audio", "\(reason): skipped, input reports \(format)")
            return
        }
        engine.prepare()
        murmurLog(.debug, Log.audio, "audio", "\(reason): engine prepared; input format \(format)")
    }

    /// Whether an input format is one `prepare()` can initialise. Pure, for the tests.
    nonisolated static func canPrepare(sampleRate: Double, channels: AVAudioChannelCount) -> Bool {
        sampleRate > 0 && channels > 0
    }

    // MARK: - Recording

    public func start() throws {
        guard !isRunning else { return }

        let input = engine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)

        // A zero sample rate means the device isn't really there — most often this is what a
        // missing microphone permission looks like from the audio engine's side.
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
            murmurLog(.error, Log.audio, "audio", "input node reports no channels; mic permission or device missing")
            throw RecorderError.noInputChannels
        }

        // Resample only; the channel count is left alone and `AudioDownmix` flattens it after.
        // Asking the converter for one channel out of a stereo input looks like a downmix and is
        // not — it keeps channel 0 and drops the rest without an error, so a stereo USB or
        // aggregate input dictates at half its information and a hard-panned source becomes
        // silence. See `AudioDownmix`.
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioFormat.sampleRate,
            channels: inputFormat.channelCount,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw RecorderError.converterUnavailable
        }
        converter.reset()

        accumulator.prepare(forSeconds: maxDuration)
        let processor = TapProcessor(
            converter: converter,
            targetFormat: targetFormat,
            accumulator: accumulator,
            onLevel: { [weak self] value in
                Task { @MainActor in
                    guard let self else { return }
                    self.level = value
                    self.onLevel?(value)
                }
            }
        )
        self.processor = processor

        // bufferSize 0 lets the system choose; it hands us whatever the hardware produces.
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            processor.process(buffer)
        }

        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            self.processor = nil
            murmurLog(.error, Log.audio, "audio", "engine start failed: \(error.localizedDescription)")
            throw RecorderError.engineStartFailed(error.localizedDescription)
        }

        isRunning = true
        murmurLog(.info, Log.audio, "audio",
                  "recording started; input \(Int(inputFormat.sampleRate)) Hz × \(inputFormat.channelCount)ch -> 16000 Hz mono")
    }

    /// Stop capture and hand back everything recorded, converted and ready for the model.
    @discardableResult
    public func stop() -> [Float] {
        guard isRunning else { return [] }
        teardown()
        let samples = accumulator.takeSamples()
        murmurLog(.info, Log.audio, "audio",
                  String(format: "recording stopped; %.2f s captured", Double(samples.count) / AudioFormat.sampleRate))
        return samples
    }

    /// Stop capture and throw the audio away (Escape, or a too-short tap).
    public func cancel() {
        guard isRunning else { return }
        teardown()
        accumulator.reset()
        murmurLog(.debug, Log.audio, "audio", "recording cancelled; buffer discarded")
    }

    private func teardown() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        processor = nil
        isRunning = false
        level = 0
        onLevel?(0)
    }

    /// Seconds captured so far.
    public var currentDuration: TimeInterval {
        accumulator.duration
    }

    public var isRecording: Bool { isRunning }

    // MARK: - Device changes

    /// AirPods connecting mid-sentence, or the user switching input device in Sound settings,
    /// invalidates the engine's format. macOS posts a configuration-change notification; the
    /// only safe response is to rebuild rather than keep feeding a stale converter (FR-2).
    private func observeConfigurationChanges() {
        routeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleConfigurationChange()
            }
        }
    }

    private func handleConfigurationChange() {
        murmurLog(.info, Log.audio, "audio", "audio device configuration changed")
        guard isRunning else {
            // Same hazard as pre-warm: a device change before the first recording (or before
            // permission) reaches an engine with no nodes, and a bare `prepare()` would raise.
            guard MicrophoneAuthorization.current() == .granted else { return }
            prepareEngineIfUsable(reason: "device change")
            return
        }
        // Keep whatever we already captured, then restart cleanly on the new device.
        let captured = accumulator.samples
        teardown()
        do {
            try start()
            captured.withUnsafeBufferPointer { pointer in
                if let base = pointer.baseAddress {
                    accumulator.append(base, count: pointer.count)
                }
            }
            murmurLog(.info, Log.audio, "audio", "restarted capture on the new device")
        } catch {
            murmurLog(.error, Log.audio, "audio", "could not restart after device change: \(error.localizedDescription)")
        }
    }
}

/// The audio-thread half of `AudioRecorder`.
///
/// Lives in its own class so the tap block never captures the main-actor `AudioRecorder`.
/// Everything it touches is either thread-confined to the audio thread or explicitly safe.
private final class TapProcessor: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let targetFormat: AVAudioFormat
    private let accumulator: SampleAccumulator
    private let onLevel: @Sendable (Float) -> Void

    private var meter = AudioLevelMeter()
    /// The buffer the converter's input block should hand over next.
    ///
    /// Instance state rather than a local captured by the block: the block is typed `@Sendable`
    /// by the SDK even though it's invoked synchronously, and capturing a mutable local in it
    /// is a data race as far as the compiler is concerned. Confining it to this
    /// audio-thread-only object is both correct and quiet.
    private var pendingInput: AVAudioPCMBuffer?
    /// Emit ~30 level updates a second rather than one per buffer (FR-2).
    private var framesSinceLevelUpdate = 0
    private let framesBetweenLevelUpdates = Int(AudioFormat.sampleRate / 30)

    init(
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat,
        accumulator: SampleAccumulator,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        self.converter = converter
        self.targetFormat = targetFormat
        self.accumulator = accumulator
        self.onLevel = onLevel
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard capacity > 0,
              let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity)
        else { return }

        pendingInput = buffer
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { [self] _, statusOut in
            guard let next = pendingInput else {
                // Already handed this buffer over; the converter wants more than we have.
                statusOut.pointee = .noDataNow
                return nil
            }
            pendingInput = nil
            statusOut.pointee = .haveData
            return next
        }
        pendingInput = nil

        guard status != .error, error == nil, output.frameLength > 0,
              let mono = AudioDownmix.monoSamples(of: output)
        else { return }

        let count = mono.count
        mono.withUnsafeBufferPointer { samples in
            guard let base = samples.baseAddress else { return }
            accumulator.append(base, count: count)

            framesSinceLevelUpdate += count
            if framesSinceLevelUpdate >= framesBetweenLevelUpdates {
                framesSinceLevelUpdate = 0
                onLevel(meter.level(for: samples))
            }
        }
    }
}
