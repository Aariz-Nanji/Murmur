import Foundation

/// Which speech-to-text engine produced a result.
public enum TranscriptionEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    /// FluidAudio's Parakeet TDT v3, running on the Neural Engine. The default.
    case parakeet
    /// WhisperKit — more robust on heavy accents and noise, but a much larger dependency.
    /// Specified by the PRD as a swappable alternative; not compiled into this build (see README).
    case whisperKit
    /// Echoes fixed text. Used by tests and by `make run` before a model has been downloaded,
    /// so the whole hotkey → audio → insert pipeline can be exercised offline.
    case stub

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .parakeet: return "Parakeet TDT v3"
        case .whisperKit: return "WhisperKit"
        case .stub: return "Test engine"
        }
    }

    public var detail: String {
        switch self {
        case .parakeet:
            return "On-device, runs on the Neural Engine, punctuates and capitalises by itself. ~600 MB."
        case .whisperKit:
            return "Not included in this build — see the README for why and how to add it."
        case .stub:
            return "Inserts placeholder text without transcribing. For testing the pipeline."
        }
    }

    /// Whether this build can actually run the engine.
    public var isAvailable: Bool {
        switch self {
        case .parakeet, .stub: return true
        case .whisperKit: return false
        }
    }
}

/// What a transcription produced, plus the numbers the latency budget (§7.2) is measured with.
public struct TranscriptionResult: Equatable, Sendable {
    /// The cleaned-up text, ready to insert.
    public let text: String
    /// Length of the audio that was transcribed, in seconds.
    public let duration: TimeInterval
    /// Wall-clock time the engine took. Logged on every dictation.
    public let processingTime: TimeInterval
    public let engine: TranscriptionEngine
    /// 0...1 where the engine reports it; 1 when it doesn't.
    public let confidence: Float

    public init(
        text: String,
        duration: TimeInterval,
        processingTime: TimeInterval,
        engine: TranscriptionEngine,
        confidence: Float = 1
    ) {
        self.text = text
        self.duration = duration
        self.processingTime = processingTime
        self.engine = engine
        self.confidence = confidence
    }

    /// How much faster than real time the engine ran. Parakeet on an M1 should be well above 50×.
    public var realTimeFactor: Double {
        guard processingTime > 0 else { return 0 }
        return duration / processingTime
    }
}

public enum TranscriptionError: LocalizedError, Equatable {
    case modelNotLoaded
    case audioTooShort
    case engineFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelNotLoaded:
            return "The speech model hasn't finished loading yet."
        case .audioTooShort:
            return "That recording was too short to transcribe."
        case .engineFailed(let detail):
            return "Transcription failed: \(detail)"
        }
    }
}

/// The seam that lets Parakeet, WhisperKit, or a test double be swapped without the engine
/// caring (FR-3). Implementations are actors or otherwise `Sendable`, and run off the main
/// actor — transcription must never block the UI or the audio thread (§7.3).
public protocol Transcriber: Sendable {
    var engine: TranscriptionEngine { get }

    /// Load models into memory. Called once at launch; models then stay resident, because
    /// loading per-utterance would blow the entire latency budget (FR-3).
    func prepare() async throws

    /// Run one dummy inference so the first *real* dictation isn't slower than the rest.
    /// CoreML compiles and pages in weights lazily; without this the first result can take
    /// several seconds (§7.2).
    func warmUp() async

    /// True once `prepare()` has succeeded.
    func isReady() async -> Bool

    /// Transcribe 16 kHz mono Float32 samples.
    func transcribe(_ samples: [Float]) async throws -> TranscriptionResult

    /// Release model memory.
    func shutdown() async
}

/// A `Transcriber` that doesn't transcribe.
///
/// Two uses: unit tests, and letting someone run Murmur end-to-end (hotkey → HUD → paste)
/// before committing to a 600 MB download.
public actor StubTranscriber: Transcriber {
    public nonisolated var engine: TranscriptionEngine { .stub }

    private let fixedText: String
    private let simulatedLatency: TimeInterval
    private var ready = false

    public init(
        fixedText: String = "This is Murmur's test engine. Your microphone and text insertion are working.",
        simulatedLatency: TimeInterval = 0.15
    ) {
        self.fixedText = fixedText
        self.simulatedLatency = simulatedLatency
    }

    public func prepare() async throws { ready = true }
    public func warmUp() async {}
    public func isReady() async -> Bool { ready }
    public func shutdown() async { ready = false }

    public func transcribe(_ samples: [Float]) async throws -> TranscriptionResult {
        guard ready else { throw TranscriptionError.modelNotLoaded }
        let started = Date()
        try? await Task.sleep(for: .seconds(simulatedLatency))
        return TranscriptionResult(
            text: fixedText,
            duration: Double(samples.count) / AudioRecorder.targetSampleRate,
            processingTime: Date().timeIntervalSince(started),
            engine: .stub
        )
    }
}
