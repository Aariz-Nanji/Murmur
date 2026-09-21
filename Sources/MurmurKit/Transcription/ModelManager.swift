import Foundation
import Observation

/// Where a model download has got to.
public struct ModelLoadProgress: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case preparing
        case downloading(completedFiles: Int, totalFiles: Int)
        case compiling(modelName: String)
    }

    public let fraction: Double
    public let phase: Phase

    public init(fraction: Double, phase: Phase) {
        self.fraction = fraction
        self.phase = phase
    }

    public var description: String {
        switch phase {
        case .preparing:
            return "Preparing…"
        case .downloading(let completed, let total):
            return total > 0 ? "Downloading model (\(completed) of \(total) files)…" : "Downloading model…"
        case .compiling(let name):
            // "this device", not "this Mac": this string is shown on the iPhone too now.
            return "Optimising \(name) for this device…"
        }
    }
}

/// Owns the lifetime of the speech model: download on first run, load once, stay resident,
/// warm up so the first dictation isn't slower than the rest (FR-3).
///
/// The model is deliberately loaded *once at launch* and never unloaded. Loading it per
/// utterance would cost several seconds and make the 800 ms budget in §7.2 unreachable.
@MainActor
@Observable
public final class ModelManager {

    public enum State: Equatable, Sendable {
        case idle
        case downloading(ModelLoadProgress)
        case loading
        case warmingUp
        case ready
        case failed(String)

        public var isReady: Bool { self == .ready }

        public var isBusy: Bool {
            switch self {
            case .downloading, .loading, .warmingUp: return true
            case .idle, .ready, .failed: return false
            }
        }

        /// One line for the menu bar.
        public var summary: String {
            switch self {
            case .idle: return "Model not loaded"
            case .downloading(let progress): return progress.description
            case .loading: return "Loading model…"
            case .warmingUp: return "Warming up…"
            case .ready: return "Ready"
            case .failed(let message): return "Model error: \(message)"
            }
        }
    }

    public private(set) var state: State = .idle
    public private(set) var engine: TranscriptionEngine

    /// The live transcriber. `nil` until `load()` succeeds.
    public private(set) var transcriber: (any Transcriber)?

    private var loadTask: Task<Void, Never>?

    public init(engine: TranscriptionEngine = .parakeet) {
        self.engine = engine
    }

    /// Where the model files actually ended up.
    ///
    /// FluidAudio treats the directory it is handed as `<root>/<something>` and writes into
    /// `<root>/<repo-name>` — so the models land *beside* the folder we name, not inside it.
    /// Rather than hard-code a repo name that could change with the model version, look for
    /// any folder under Application Support that contains compiled CoreML models.
    public var modelDirectories: [URL] {
        let root = AppPaths.applicationSupport
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []

        return contents.filter { url in
            guard url.hasDirectoryPath, url.lastPathComponent != "Logs" else { return false }
            let inner = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            return inner.contains { $0.hasSuffix(".mlmodelc") || $0.hasSuffix(".mlpackage") }
        }
    }

    /// True when the model files are already on disk, so we can tell the user whether the
    /// first launch is going to involve a 600 MB download.
    public var isDownloaded: Bool {
        !modelDirectories.isEmpty
    }

    /// Bytes currently used by downloaded models, for the Settings pane.
    public var diskUsage: Int64 {
        var total: Int64 = 0
        for directory in modelDirectories {
            guard let enumerator = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: [.fileSizeKey],
                options: []
            ) else { continue }
            for case let url as URL in enumerator {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                total += Int64(size)
            }
        }
        return total
    }

    public var diskUsageDescription: String {
        let bytes = diskUsage
        guard bytes > 0 else { return "Not downloaded" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Loading

    /// Download if needed, load, warm up. Safe to call repeatedly; concurrent calls coalesce.
    public func load() {
        guard loadTask == nil, !state.isReady else { return }
        AppPaths.ensureDirectories()

        loadTask = Task { [weak self] in
            guard let self else { return }
            await self.performLoad()
            self.loadTask = nil
        }
    }

    /// Switch engines at runtime (FR-7, Model tab).
    public func use(_ engine: TranscriptionEngine) {
        guard engine != self.engine, engine.isAvailable else { return }
        murmurLog(.info, Log.model, "model", "switching engine to \(engine.rawValue)")
        let previous = transcriber
        self.engine = engine
        transcriber = nil
        state = .idle
        Task { await previous?.shutdown() }
        load()
    }

    /// Delete the downloaded model and fetch it again (FR-7, "re-download").
    public func redownload() {
        murmurLog(.info, Log.model, "model", "re-downloading model")
        let previous = transcriber
        transcriber = nil
        state = .idle
        let directories = modelDirectories
        Task { [weak self] in
            await previous?.shutdown()
            for directory in directories {
                try? FileManager.default.removeItem(at: directory)
            }
            AppPaths.ensureDirectories()
            self?.load()
        }
    }

    private func performLoad() async {
        let transcriber = makeTranscriber()

        state = isDownloaded ? .loading : .downloading(ModelLoadProgress(fraction: 0, phase: .preparing))

        do {
            #if canImport(FluidAudio)
            if let parakeet = transcriber as? ParakeetTranscriber {
                try await parakeet.prepare { [weak self] progress in
                    Task { @MainActor in
                        guard let self else { return }
                        // Once files are on disk the remaining work is CoreML compilation,
                        // which the phase already describes; keep showing progress either way.
                        self.state = .downloading(progress)
                    }
                }
            } else {
                try await transcriber.prepare()
            }
            #else
            try await transcriber.prepare()
            #endif

            state = .warmingUp
            await transcriber.warmUp()

            self.transcriber = transcriber
            state = .ready
            // Report what actually loaded, not what was requested — those differ whenever a
            // fallback kicked in, and a log that hides that is worse than no log.
            murmurLog(.info, Log.model, "model", "\(transcriber.engine.rawValue) ready")
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            state = .failed(message)
            murmurLog(.error, Log.model, "model", "load failed: \(message)")
        }
    }

    private func makeTranscriber() -> any Transcriber {
        #if canImport(FluidAudio) && canImport(WhisperKit)
        switch engine {
        case .parakeet: return ParakeetTranscriber()
        case .whisperKit: return WhisperKitTranscriber()
        case .dual:
            return DualEngineTranscriber(
                primary: ParakeetTranscriber(),
                secondary: WhisperKitTranscriber()
            )
        case .stub: return StubTranscriber()
        }
        #elseif canImport(FluidAudio)
        // Parakeet only. The line this replaced said "WhisperKit is not available in this build;
        // using Parakeet" unconditionally, which stopped being true when the dependency landed.
        switch engine {
        case .parakeet: return ParakeetTranscriber()
        case .stub: return StubTranscriber()
        case .whisperKit, .dual:
            murmurLog(.error, Log.model, "model",
                      "\(engine.rawValue) needs WhisperKit, which this build has not linked; using Parakeet")
            return ParakeetTranscriber()
        }
        #else
        // Built without the ASR SDK. Everything except transcription still works, so run the
        // test engine rather than pretending to be broken.
        if engine != .stub {
            murmurLog(.error, Log.model, "model",
                      "this build has no speech engine linked; using the test engine instead")
        }
        return StubTranscriber()
        #endif
    }
}
