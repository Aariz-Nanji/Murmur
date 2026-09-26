import AppKit
import Foundation
import MurmurKit
import Observation

/// App-wide state that the SwiftUI scenes read.
///
/// A single shared instance because Murmur is one engine driving one menu bar item: passing
/// the engine down through scenes that are created and destroyed by AppKit (menu bar extras,
/// settings windows) would mean rebuilding it at unpredictable times.
@MainActor
@Observable
public final class AppState {
    public static let shared = AppState()

    public let settings = AppSettings.shared
    public let engine: DictationEngine

    /// Set while the onboarding window should be on screen.
    public var isShowingOnboarding = false

    // MARK: - Meetings

    /// Notices a call. Offers; never records.
    public let meetingWatcher = MeetingWatcher()
    public let meetingRecorder = MeetingRecorder()
    public let meetingPromptController = MeetingPromptController()
    private let meetingPanel = MeetingPromptPanelController()

    /// The app currently being offered, or `nil`. Mirrors the controller so the menu can observe
    /// it — `MeetingPromptController` is not `@Observable`, because everything it decides has to
    /// stay drivable from a test.
    public var meetingPrompt: String?

    /// Whether a meeting recording is running, for the menu bar.
    public var isRecordingMeeting = false

    private init() {
        engine = DictationEngine(settings: AppSettings.shared)
        connectMeetings()
    }

    public func start() {
        applyActivationPolicy()
        engine.start()
        meetingWatcher.start()
        if !settings.hasCompletedOnboarding || !engine.permissions.allGranted {
            isShowingOnboarding = true
        }
    }

    /// Joins the three meeting pieces: the watcher that notices, the controller that offers, and
    /// the recorder that only ever runs because somebody clicked.
    private func connectMeetings() {
        meetingWatcher.onOffer = { [weak self] bundleID in
            self?.meetingPromptController.offer(bundleID: bundleID)
        }

        meetingPromptController.isRecording = { [weak self] in
            self?.meetingRecorder.isRecording ?? false
        }
        meetingPromptController.onSuppress = { [weak self] bundleID in
            self?.meetingWatcher.suppress(bundleID)
        }
        meetingPromptController.onStartRecording = { [weak self] in
            self?.startMeetingRecording()
        }
        meetingPromptController.onStopRecording = { [weak self] in
            Task { await self?.stopMeetingRecording() }
        }
        meetingPromptController.onPresentationChange = { [weak self] presentation in
            guard let self else { return }
            self.meetingPrompt = self.meetingPromptController.offeredBundleID
            self.meetingPanel.show(presentation) { [weak self] action in
                self?.meetingPromptController.perform(action)
            }
        }

        // A disk that fills at minute 3 is put on screen at minute 3. Nothing consumed this
        // before, which meant a failing recording was indistinguishable from a working one until
        // the user stopped it and found a truncated lecture.
        meetingRecorder.onWriteFailure = { [weak self] error in
            self?.meetingPromptController.showWriteFailure(error.localizedDescription)
        }

        // Dictation holds the microphone every time it runs, which is the one false positive
        // that would otherwise fire daily.
        engine.onStateChange = { [weak self] state in
            // `isBusy`, not `isRecording`: the input device is not released the instant the key
            // comes up, and transcribing covers the moment in between.
            self?.meetingWatcher.dictationIsActive = state.isBusy
        }
    }

    /// Only ever reached from `MeetingPromptController`, which only ever reaches it from a click.
    private func startMeetingRecording() {
        Task {
            do {
                try await meetingRecorder.start(captureMicrophone: true)
                isRecordingMeeting = true
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                murmurLog(.error, Log.audio, "audio", "meeting recording did not start: \(message)")
                // Told, not logged. A Record button that appears to do nothing is how someone
                // ends up believing a class was captured.
                meetingPromptController.showProblem(
                    title: MeetingPromptText.startFailedTitle,
                    detail: message
                )
            }
        }
    }

    public func stopMeetingRecording() async {
        let url = await meetingRecorder.stop()
        isRecordingMeeting = false
        guard let url else { return }
        murmurLog(.info, Log.audio, "audio", "meeting recording saved to \(url.lastPathComponent)")

        // Surfaced here as well as mid-recording: the user may have dismissed the warning, and a
        // short file with no explanation is the failure this is meant to prevent.
        if let failure = meetingRecorder.writeFailure {
            meetingPromptController.showProblem(
                title: MeetingPromptText.writeFailureTitle,
                detail: MeetingPromptText.writeFailureBody(failure.localizedDescription)
            )
        }
    }

    /// Accessory (menu bar only) or regular (Dock icon + ⌘-Tab), per the user's preference.
    public func applyActivationPolicy() {
        let policy: NSApplication.ActivationPolicy = settings.showInDock ? .regular : .accessory
        NSApp.setActivationPolicy(policy)
        murmurLog(.info, Log.app, "app", "activation policy: \(settings.showInDock ? "regular (Dock icon)" : "accessory (menu bar only)")")
    }

    // MARK: - Architecture check (PRD §2)

    /// Murmur is Apple Silicon only: the ASR models are CoreML packages targeting the Neural
    /// Engine, which Intel Macs do not have. Failing here with a clear message beats failing
    /// later with a confusing CoreML error.
    ///
    /// Note the two-part check. `#if arch(arm64)` is decided at *compile* time, so a native
    /// arm64 binary that somehow ran under translation would still pass it; `hw.optional.arm64`
    /// asks the *hardware* and is the honest answer.
    public static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let result = sysctlbyname("hw.optional.arm64", &value, &size, nil, 0)
        return result == 0 && value == 1
        #endif
    }

    /// Show a blocking alert and quit. Called at launch on unsupported hardware.
    public static func showUnsupportedHardwareAlert() {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Murmur requires Apple Silicon"
        alert.informativeText = """
            Murmur's speech model runs on the Neural Engine, which Intel Macs don't have.

            This version supports Macs with an M1 chip or newer, running macOS 14 or later.
            """
        alert.addButton(withTitle: "Quit")
        alert.runModal()
        NSApplication.shared.terminate(nil)
    }
}
