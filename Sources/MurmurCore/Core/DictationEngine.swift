import AppKit
import Foundation
import MurmurKit
import Observation
import OSLog

/// The single source of truth for "what is Murmur doing right now", and the orchestrator that
/// walks one dictation from key-down to inserted text (PRD §4.3).
///
/// Everything here is `@MainActor`. Audio arrives on a real-time thread and transcription runs
/// on an actor, but the *state* lives in one place on the main actor so the menu bar, the HUD
/// and the settings window can never disagree about it (§7.3).
@MainActor
@Observable
public final class DictationEngine {

    public enum State: Equatable, Sendable {
        case idle
        /// Capturing audio. `isToggle` distinguishes hands-free mode for the HUD.
        case recording(isToggle: Bool)
        case transcribing
        case inserting
        /// Nothing intelligible was said (FR-3).
        case empty
        case error(String)

        public var isRecording: Bool {
            if case .recording = self { return true }
            return false
        }

        public var isBusy: Bool {
            switch self {
            case .recording, .transcribing, .inserting: return true
            case .idle, .empty, .error: return false
            }
        }
    }

    public private(set) var state: State = .idle {
        didSet {
            guard state != oldValue else { return }
            hud.update(for: state, level: recorder.level, elapsed: elapsedRecordingTime)
            onStateChange?(state)
        }
    }

    /// Called synchronously on every change of `state`.
    ///
    /// `AppState` uses it to tell `MeetingWatcher` that the microphone it can see being held is
    /// Murmur's own. Synchronously matters: the watcher polls on this same actor, so setting the
    /// flag here — inside the same main-actor run as `recorder.start()` — leaves no tick in which
    /// dictation looks like a meeting. Observing `state` from outside would hop, and the hop is
    /// the window.
    public var onStateChange: (@MainActor (State) -> Void)?

    /// Result of the most recent dictation, for the menu and diagnostics.
    public private(set) var lastResult: TranscriptionResult?
    /// Samples from the most recent recording, kept so the debug menu can write a WAV (M3).
    public private(set) var lastSamples: [Float] = []
    /// End-to-end milliseconds from key release to text inserted, for the §7.2 budget.
    public private(set) var lastLatencyMilliseconds: Double?

    public let recorder: AudioRecorder
    public let models: ModelManager
    public let hotkeys: HotkeyManager
    public let permissions: PermissionsManager

    private let settings: AppSettings
    private let hud: RecordingHUDController
    private var clipboardInjector = ClipboardInjector()
    private var accessibilityInjector = AccessibilityInjector()

    /// Captured at key-down so we know where the user *started* talking (FR-4).
    private var target: InjectionTarget?
    private var recordingStartedAt: Date?
    private var releasedAt: Date?
    private var isToggleSession = false

    /// Bumped for every dictation. An async transcription only writes back to `state` if its
    /// generation is still the current one — otherwise a slow transcription finishing after
    /// the user has already started talking again would stomp the new recording's HUD.
    private var generation = 0
    /// The in-flight transcription, if any. New ones chain onto it rather than running
    /// concurrently: two overlapping clipboard round-trips would fight over the pasteboard.
    private var transcriptionTask: Task<Void, Never>?

    public init(
        settings: AppSettings = .shared,
        permissions: PermissionsManager? = nil,
        models: ModelManager? = nil,
        hud: RecordingHUDController? = nil
    ) {
        self.settings = settings
        self.permissions = permissions ?? PermissionsManager()
        self.models = models ?? ModelManager(engine: settings.engine)
        self.hud = hud ?? RecordingHUDController()
        self.recorder = AudioRecorder()
        self.hotkeys = HotkeyManager(
            configuration: settings.hotkey,
            stateMachineConfiguration: settings.hotkeyStateMachineConfiguration
        )

        recorder.maxDuration = settings.maxRecordingDuration
        clipboardInjector.restoreDelay = settings.pasteboardRestoreDelay
        clipboardInjector.requireSameTarget = settings.requireSameTarget
        self.hud.position = settings.hudPosition

        recorder.onLevel = { [weak self] level in
            guard let self, self.state.isRecording else { return }
            self.hud.update(for: self.state, level: level, elapsed: self.elapsedRecordingTime)
        }
    }

    // MARK: - Lifecycle

    /// Called once at launch: start the event tap, pre-warm audio, load the model.
    public func start() {
        AppPaths.ensureDirectories()
        permissions.refresh()

        recorder.prewarm()
        models.load()
        startHotkeys()

        murmurLog(.info, Log.engine, "engine", "engine started; hotkey \(settings.hotkey.displayName)")
    }

    /// (Re)create the event tap. Called at launch, after permissions change, and when the user
    /// picks a different hotkey.
    @discardableResult
    public func startHotkeys() -> HotkeyManager.TapState {
        hotkeys.configuration = settings.hotkey
        return hotkeys.start { [weak self] action in
            self?.handle(action)
        }
    }

    public func applySettings() {
        recorder.maxDuration = settings.maxRecordingDuration
        clipboardInjector.restoreDelay = settings.pasteboardRestoreDelay
        clipboardInjector.requireSameTarget = settings.requireSameTarget
        hud.position = settings.hudPosition
        if hotkeys.configuration != settings.hotkey {
            startHotkeys()
        }
        if models.engine != settings.engine {
            models.use(settings.engine)
        }
    }

    public func shutdown() {
        transcriptionTask?.cancel()
        hotkeys.stop()
        recorder.cancel()
        hud.dismiss()
    }

    // MARK: - Menu-driven control

    /// Backing for the "Start / Stop Dictation" menu item (FR-6).
    public func toggleFromMenu() {
        if state.isRecording {
            stopAndTranscribe()
        } else {
            beginRecording(isToggle: true)
        }
    }

    public func cancel() {
        guard state.isBusy else { return }
        transcriptionTask?.cancel()
        recorder.cancel()
        hotkeys.resetState()
        reset(to: .idle)
        murmurLog(.info, Log.engine, "engine", "dictation cancelled")
    }

    // MARK: - Hotkey actions

    private func handle(_ action: HotkeyStateMachine.Action) {
        switch action {
        case .none:
            break
        case .startRecording:
            guard settings.holdEnabled || settings.toggleEnabled else { return }
            beginRecording(isToggle: false)
        case .enterToggle:
            guard settings.toggleEnabled else { return }
            isToggleSession = true
            state = .recording(isToggle: true)
            murmurLog(.info, Log.engine, "engine", "entered toggle mode")
        case .stopAndTranscribe:
            if !settings.holdEnabled && !isToggleSession {
                discardRecording(reason: "hold-to-talk is disabled")
                return
            }
            stopAndTranscribe()
        case .discard:
            discardRecording(reason: "too short or cancelled")
        }
    }

    // MARK: - Recording

    private func beginRecording(isToggle: Bool) {
        // Deliberately `isRecording` rather than `isBusy`: talking again while the previous
        // utterance is still transcribing is normal use, and refusing it would look like the
        // hotkey had died. The generation counter keeps the two from interfering.
        guard !state.isRecording else { return }

        generation += 1

        // Capture the target *now*, while the user is still looking at the app they mean.
        target = InjectionTarget.current()
        isToggleSession = isToggle

        guard permissions.microphone.isGranted else {
            showError("Murmur needs microphone access. Open Permissions from the menu bar to grant it.")
            return
        }

        do {
            try recorder.start()
            recordingStartedAt = Date()
            state = .recording(isToggle: isToggle)
            playSound(.start)
            murmurLog(.info, Log.engine, "engine",
                      "recording started for \(target?.displayName ?? "unknown app")")
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            showError(message)
        }
    }

    private func discardRecording(reason: String) {
        guard state.isRecording else { return }
        recorder.cancel()
        reset(to: .idle)
        murmurLog(.debug, Log.engine, "engine", "discarded recording: \(reason)")
    }

    private func stopAndTranscribe() {
        guard state.isRecording else { return }

        releasedAt = Date()
        let samples = recorder.stop()
        lastSamples = samples
        playSound(.stop)

        let duration = Double(samples.count) / AudioFormat.sampleRate
        guard duration >= settings.minRecordingDuration else {
            murmurLog(.info, Log.engine, "engine",
                      String(format: "ignored %.2f s recording (minimum is %.2f s)", duration, settings.minRecordingDuration))
            reset(to: .idle)
            return
        }

        guard let transcriber = models.transcriber else {
            showError(models.state.isBusy ? "The speech model is still loading." : "The speech model isn't loaded.")
            return
        }

        state = .transcribing
        let capturedTarget = target
        let releaseTime = releasedAt ?? Date()
        let capturedGeneration = generation
        let previous = transcriptionTask

        transcriptionTask = Task { [weak self] in
            // Serialise: overlapping clipboard round-trips would fight over the pasteboard,
            // and the second one would snapshot the first one's transcript as the "original".
            await previous?.value
            await self?.runTranscription(
                samples: samples,
                transcriber: transcriber,
                target: capturedTarget,
                releasedAt: releaseTime,
                generation: capturedGeneration
            )
        }
    }

    private func runTranscription(
        samples: [Float],
        transcriber: any Transcriber,
        target: InjectionTarget?,
        releasedAt: Date,
        generation capturedGeneration: Int
    ) async {
        let signpostID = Log.signposter.makeSignpostID()
        let interval = Log.signposter.beginInterval("dictation", id: signpostID)
        defer { Log.signposter.endInterval("dictation", interval) }

        /// True while this dictation is still the one the UI should be reflecting.
        var isCurrent: Bool { capturedGeneration == generation }

        do {
            let result = try await transcriber.transcribe(samples)
            guard !Task.isCancelled else { return }

            guard let cleaned = TextPostProcessor.process(result.text) else {
                murmurLog(.info, Log.engine, "engine", "transcript was empty after post-processing")
                if isCurrent {
                    state = .empty
                    scheduleReset(after: 1.6, generation: capturedGeneration)
                }
                return
            }

            lastResult = TranscriptionResult(
                text: cleaned,
                duration: result.duration,
                processingTime: result.processingTime,
                engine: result.engine,
                confidence: result.confidence
            )

            // The text still gets inserted even if the user has started a new recording —
            // they said it, they should get it. Only the *display* defers to the newer one.
            if isCurrent { state = .inserting }
            try await injector().insert(cleaned, target: target)

            let latency = Date().timeIntervalSince(releasedAt) * 1000
            lastLatencyMilliseconds = latency
            murmurLog(.info, Log.engine, "engine", String(
                format: "dictation complete: %.1f s audio, %.0f ms inference, %.0f ms end-to-end, %d characters",
                result.duration, result.processingTime * 1000, latency, cleaned.count
            ))
            if latency > 1000 {
                murmurLog(.error, Log.engine, "engine",
                          String(format: "latency budget exceeded: %.0f ms (target 800 ms)", latency))
            }

            if isCurrent { reset(to: .idle) }
        } catch is CancellationError {
            if isCurrent { reset(to: .idle) }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if isCurrent {
                showError(message)
            } else {
                murmurLog(.error, Log.engine, "engine", "superseded dictation failed: \(message)")
            }
        }
    }

    private func injector() -> any TextInjector {
        switch settings.insertionStrategy {
        case .clipboard: return clipboardInjector
        case .accessibility: return accessibilityInjector
        }
    }

    // MARK: - State helpers

    private var elapsedRecordingTime: TimeInterval {
        guard let recordingStartedAt else { return 0 }
        return Date().timeIntervalSince(recordingStartedAt)
    }

    private func showError(_ message: String) {
        murmurLog(.error, Log.engine, "engine", message)
        state = .error(message)
        scheduleReset(after: 2.5, generation: generation)
    }

    /// Clear a transient HUD state after a moment — but only if nothing newer has happened.
    private func scheduleReset(after seconds: TimeInterval, generation capturedGeneration: Int) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, capturedGeneration == self.generation else { return }
            switch self.state {
            case .error, .empty: self.reset(to: .idle)
            default: break
            }
        }
    }

    private func reset(to newState: State) {
        state = newState
        target = nil
        recordingStartedAt = nil
        isToggleSession = false
        if newState == .idle { hud.dismiss() }
    }

    // MARK: - Sounds

    private enum Chime {
        case start, stop
    }

    private func playSound(_ chime: Chime) {
        guard settings.playSounds else { return }
        // System sounds rather than bundled assets: no resources to ship, and they already
        // match whatever the user's system volume and output device are doing.
        let name = chime == .start ? "Tink" : "Pop"
        NSSound(named: name)?.play()
    }
}
