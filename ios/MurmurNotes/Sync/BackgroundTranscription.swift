import BackgroundTasks
import Foundation
import MurmurKit
import Observation
import UIKit
import os

/// Keeps transcription going after Stop with the phone locked, and puts it back together when iOS
/// will not.
///
/// ### What lives here and what does not
///
/// Every *decision* — durable write before submission, submit or fall back, serial runs, the loop
/// that picks up a recording stopped mid-run, the chunk checkpoint, what resumes by itself — is in
/// MurmurKit (`CaptureFinisher`, `TranscriptionResumePolicy`, `TranscriptionPacing`) where both test
/// runners reach it. This file is the platform half: `BGTaskScheduler`, `beginBackgroundTask`, the
/// expiration handlers, and the `@Observable` state the library's pill reads. It is deliberately
/// thin, because nothing here can be unit-tested.
///
/// ### Three ways a pass gets time
///
/// - **iOS 26+: `BGContinuedProcessingTask`**, submitted from the foreground at Stop (and at
///   "Finish transcribing"). The system shows the lecture's name, "Transcribing · 1 of 3" and a
///   bar in the Dynamic Island and on the Lock Screen, with its own Stop. Runs with the screen off
///   for as long as the system allows. Its body is `CaptureFinisher.resumeUnfinished`.
/// - **Any iOS: inline, under `beginBackgroundTask`** — when the continued task is refused or not
///   available (iOS 17–25, Low Power refusals, a Stop from the Action Button with the app in the
///   background). Worth ~30 seconds once the screen locks; when it runs out the pass is cancelled
///   as `.interrupted`, which keeps its checkpoint.
/// - **Any iOS: `BGProcessingTask`**, scheduled whenever an interrupted pass is left behind. iOS
///   runs it when it chooses (usually charging and idle), with no network and no external power
///   required, and it resumes from the checkpoint. Plus: the next time the app comes to the
///   foreground, the same resume runs.
///
/// ### Recording beats transcribing
///
/// The moment a recording starts — Record, a quick action, the Action Button on a locked phone —
/// the pass in progress is cancelled as `.interrupted`. Its chunks are already on disk, and the
/// next Stop's run finishes it before the new lecture.
@MainActor
@Observable
final class BackgroundTranscription {

    static let shared = BackgroundTranscription()

    private static let log = Logger(subsystem: "com.aariznanji.murmurnotes", category: "BackgroundTranscription")

    /// Shared with the finisher, so a cancellation from here carries its reason. See the type.
    nonisolated let stopSignal = TranscriptionStopSignal()

    /// Where the run in progress is, for the pill. Nil between recordings.
    private(set) var status: TranscriptionRunStatus?
    /// 0...1 of the current recording, or nil when nothing is being transcribed.
    var progress: Double? { isWorking ? (status?.fraction ?? fraction ?? 0) : nil }
    var isWorking: Bool { inlineTask != nil || runTask != nil }

    private var fraction: Double?
    private var inlineTask: Task<String?, Never>?
    private var runTask: Task<Void, Never>?
    private var assertion: UIBackgroundTaskIdentifier = .invalid
    private var continued: TaskCompletion?
    private var processing: TaskCompletion?
    private var pendingTotalUnits: Int64 = TranscriptionTaskPresentation.unitsPerRecording
    private var followedRecorder = false

    private init() {}

    // MARK: - Launch

    /// Register the resume task and settle file protection. From
    /// `application(_:didFinishLaunchingWithOptions:)` — `BGProcessingTask` handlers must be
    /// registered before launch finishes.
    func registerAtLaunch() {
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: TranscriptionTaskID.resume, using: .main
        ) { task in
            MainActor.assumeIsolated {
                guard let task = task as? BGProcessingTask else { return }
                BackgroundTranscription.shared.runResumeTask(task)
            }
        }
        if !registered { Self.log.error("resume task not registered; is it in Info.plist?") }
        followRecorder()
        protectFiles()
    }

    /// Everything a locked pass reads or writes, in `completeUntilFirstUserAuthentication`.
    ///
    /// The app has no Data Protection entitlement, so that is already iOS's default for new files —
    /// but a default is not a decision, and the 600 MB of models were downloaded before anyone
    /// thought about it. Walked once per launch, off the main thread; setting an attribute is a
    /// metadata write, not a copy.
    private func protectFiles() {
        let directories = [
            AudioRecorderService.recordingsDirectory,
            URL.documentsDirectory.appendingPathComponent("SyncQueue", isDirectory: true),
            AppPaths.applicationSupport,
        ]
        Task.detached(priority: .utility) {
            let protector = PlatformFileProtection()
            for directory in directories {
                protector.protectTree(directory, as: .completeUntilFirstUserAuthentication)
            }
        }
    }

    // MARK: - Recording pre-empts

    private func followRecorder() {
        guard !followedRecorder else { return }
        followedRecorder = true
        observeRecorder()
    }

    private func observeRecorder() {
        let recorder = RecordingRemote.shared.recorder
        withObservationTracking {
            _ = recorder.isCapturing
        } onChange: {
            Task { @MainActor in
                if recorder.isCapturing { BackgroundTranscription.shared.preemptForRecording() }
                BackgroundTranscription.shared.observeRecorder()
            }
        }
    }

    /// A recording has started: stop transcribing now, keep the work. `.interrupted`, so it resumes
    /// by itself — normally inside the run the next Stop starts, oldest first.
    func preemptForRecording() {
        guard isWorking else { return }
        Self.log.notice("recording started; pausing transcription at the next chunk boundary")
        stopSignal.request(.interrupted)
        inlineTask?.cancel()
        runTask?.cancel()
        // A continued task that has been told to stop is finished from the system's point of view;
        // leaving it up would show a bar that is not moving over a lecture being recorded.
        continued?.complete(success: false)
        continued = nil
    }

    // MARK: - Stop

    /// Stop's second half: hand the recording to the finisher, which writes it to the outbox first
    /// and then either submits a background run, joins one, or transcribes here.
    ///
    /// Returns a message for an alert, or nil. A pause (`.interrupted`) is not an error; the row
    /// already says what happened.
    @discardableResult
    func finish(recording url: URL, session: RecordingSession, plan: CapturePlan) -> Task<String?, Never> {
        fraction = 0
        let inline = Task { [weak self] () -> String? in
            defer { self?.inlineFinished() }
            do {
                let route = try await CaptureCoordinator.shared.finish(
                    recording: url, session: session, plan: plan
                ) { value in
                    Task { @MainActor in BackgroundTranscription.shared.fraction = value }
                }
                Self.log.notice("Stop handled: \(String(describing: route), privacy: .public)")
                return nil
            } catch {
                return Self.message(for: error)
            }
        }
        beginInline(inline)
        return inline
    }

    /// "Finish transcribing": the same route as Stop — a background run if the system will take
    /// one, inline otherwise.
    func finishTranscribing() async -> String? {
        await startResume(including: { _ in true })
    }

    /// Resume what iOS interrupted, without a tap. On every foreground and launch (from the
    /// library's refresh). Never with a recording running, never while a run is going, and never
    /// without the speech model — `TranscriptionResumePolicy` is the rule.
    func resumeIfNeeded() async {
        // A pass cancelled as background time ran out can still be unwinding when the app comes
        // back: iOS suspends the process mid-chunk, and the cancellation is only acted on once it
        // runs again. Wait for it, or this would see "working", give up, and leave the row saying
        // "picks up where it left off" with nothing to pick it up until the next refresh.
        if let inlineTask, inlineTask.isCancelled { _ = await inlineTask.value }
        guard !isWorking, !RecordingRemote.shared.recorder.isCapturing else { return }
        // Never from the background with no time left: the library refreshes when a Stop's pass
        // ends, including when it ended *because* the time ran out. See `BackgroundTimePolicy`.
        guard mayBeginBackgroundWork else { return }
        let ready = SpeechModelFiles.isDownloadedOnThisDevice
        let waiting = await CaptureCoordinator.shared.pendingUploads()
        guard !TranscriptionResumePolicy.automatic(waiting, isSpeechModelReady: ready).isEmpty else {
            return
        }
        Self.log.notice("resuming interrupted transcription")
        if let message = await startResume(including: TranscriptionResumePolicy.resumesAutomatically) {
            Self.log.error("automatic resume ended: \(message, privacy: .public)")
        }
    }

    private func startResume(
        including include: @escaping @Sendable (QueuedCapture) -> Bool
    ) async -> String? {
        guard !isWorking else { return nil }
        fraction = 0
        let inline = Task { [weak self] () -> String? in
            defer { self?.inlineFinished() }
            do {
                let route = try await CaptureCoordinator.shared.startResume(
                    including: include,
                    status: { status in
                        Task { @MainActor in BackgroundTranscription.shared.status = status }
                    }
                )
                if route == .transcribedInline { await Self.afterRun() }
                return nil
            } catch {
                await Self.afterRun()
                return Self.message(for: error)
            }
        }
        beginInline(inline)
        return await inline.value
    }

    // MARK: - Inline, under a background assertion

    private func beginInline(_ task: Task<String?, Never>) {
        inlineTask = task
        RecordingRemote.shared.refreshAfterStop()
        guard assertion == .invalid else { return }
        assertion = UIApplication.shared.beginBackgroundTask(withName: "Murmur.transcribe") {
            // UIKit calls this on the main thread. Say why, cancel (the chunk in flight is lost,
            // the checkpoint is not), schedule a resume, and end the assertion here rather than
            // waiting for the cancellation to travel — the system kills an app that overstays.
            MainActor.assumeIsolated {
                let this = BackgroundTranscription.shared
                Self.log.notice("background time ran out; pausing transcription")
                this.stopSignal.request(.interrupted)
                this.inlineTask?.cancel()
                this.scheduleResume()
                this.endAssertion()
            }
        }
    }

    /// Whether something that takes a `beginBackgroundTask` assertion may start now. False in the
    /// background once the expiration handlers have fired (or are about to): a task begun then is
    /// never told to end, and iOS terminates the app for holding it. See `BackgroundTimePolicy`.
    var mayBeginBackgroundWork: Bool {
        let application = UIApplication.shared
        let remaining = application.backgroundTimeRemaining
        let allowed = BackgroundTimePolicy.mayBeginWork(
            isInBackground: application.applicationState == .background, secondsRemaining: remaining
        )
        if !allowed {
            Self.log.notice("background time is up (\(remaining, format: .fixed(precision: 1), privacy: .public) s left); not starting new background work")
        }
        return allowed
    }

    private func inlineFinished() {
        inlineTask = nil
        fraction = nil
        if runTask == nil { status = nil }
        endAssertion()
        RecordingRemote.shared.refreshAfterStop()
    }

    private func endAssertion() {
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }

    // MARK: - iOS 26: continued processing

    enum HostError: LocalizedError {
        case needsiOS26
        case notRegistered

        var errorDescription: String? {
            switch self {
            case .needsiOS26: return "Background transcription with the screen off needs iOS 26."
            case .notRegistered: return "The background transcription task could not be registered."
            }
        }
    }

    /// The host's one method, on the main actor. Throws when the system will not run it now —
    /// before iOS 26, on the Simulator, under load (`.fail`), or from the background — and the
    /// finisher then transcribes inline.
    fileprivate func submitContinued(_ request: TranscriptionTaskRequest) throws {
        guard #available(iOS 26.0, *) else { throw HostError.needsiOS26 }
        let identifier = TranscriptionTaskID.continued()
        let total = request.totalUnitCount
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier, using: .main
        ) { task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else { return }
                BackgroundTranscription.shared.runContinued(task, totalUnits: total)
            }
        }
        guard registered else { throw HostError.notRegistered }

        let submission = BGContinuedProcessingTaskRequest(
            identifier: identifier, title: request.title, subtitle: request.subtitle
        )
        // `.fail`, not `.queue`: a queued task that has not started is the worst outcome — the user
        // pockets the phone believing work is happening. Failing now means the foreground is still
        // ours and the pass runs inline instead.
        submission.strategy = .fail
        // No `.gpu`: it needs the `continued-processing.gpu` entitlement, which this app does not
        // have, and nothing in a pass uses the GPU — Parakeet runs on CPU + Neural Engine, and
        // Whisper's mel front end is pinned to the CPU on iPhone (`WhisperKitTranscriber`).
        try BGTaskScheduler.shared.submit(submission)
        pendingTotalUnits = total
        Self.log.notice("continued-processing task submitted")
    }

    @available(iOS 26.0, *)
    private func runContinued(_ task: BGContinuedProcessingTask, totalUnits: Int64) {
        let completion = TaskCompletion(task)
        continued = completion
        task.progress.totalUnitCount = max(totalUnits, pendingTotalUnits)
        task.progress.completedUnitCount = 0
        task.expirationHandler = {
            // The user tapped Stop in the system UI, or the system reclaimed the time. The design
            // reads both as "Transcribing did not finish" with "Finish transcribing" — so the
            // reason is `.transcriptionFailed`, which does not resume behind the user's back. The
            // finished chunks are kept either way.
            BackgroundTranscription.shared.stopSignal.request(.transcriptionFailed)
            completion.complete(success: false)
            Task { @MainActor in BackgroundTranscription.shared.runTask?.cancel() }
        }
        startRun(including: { _ in true }, completion: completion) { status in
            let progress = task.progress
            progress.totalUnitCount = max(progress.totalUnitCount, status.totalUnitCount)
            progress.completedUnitCount = max(progress.completedUnitCount, status.completedUnitCount)
            if task.title != status.title || task.subtitle != status.subtitle {
                task.updateTitle(status.title, subtitle: status.subtitle)
            }
        }
    }

    // MARK: - Any iOS: resume later

    /// Ask iOS to run the resume when it can. No network, no external power: transcription needs
    /// neither, and requiring power would mean "overnight on the charger" for a lecture recorded at
    /// nine in the morning.
    func scheduleResume() {
        let request = BGProcessingTaskRequest(identifier: TranscriptionTaskID.resume)
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = false
        do {
            try BGTaskScheduler.shared.submit(request)
            Self.log.notice("resume task scheduled")
        } catch {
            // The Simulator refuses all of these; a phone refuses when Background App Refresh is
            // off. Either way the next foreground resumes it.
            Self.log.notice("resume task not scheduled: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Called as the app leaves the foreground: if anything is waiting to resume, ask for a window.
    func scheduleResumeIfNeeded() async {
        let waiting = await CaptureCoordinator.shared.pendingUploads()
        let ready = SpeechModelFiles.isDownloadedOnThisDevice
        if !TranscriptionResumePolicy.automatic(waiting, isSpeechModelReady: ready).isEmpty {
            scheduleResume()
        }
    }

    private func runResumeTask(_ task: BGProcessingTask) {
        let completion = TaskCompletion(task)
        // Never alongside a lecture being recorded, and never a second run.
        guard !RecordingRemote.shared.recorder.isCapturing, !isWorking,
              SpeechModelFiles.isDownloadedOnThisDevice else {
            completion.complete(success: false)
            scheduleResume()
            return
        }
        processing = completion
        task.expirationHandler = {
            BackgroundTranscription.shared.stopSignal.request(.interrupted)
            completion.complete(success: false)
            Task { @MainActor in
                BackgroundTranscription.shared.runTask?.cancel()
                BackgroundTranscription.shared.scheduleResume()
            }
        }
        startRun(including: TranscriptionResumePolicy.resumesAutomatically, completion: completion) { _ in }
    }

    // MARK: - A run

    private func startRun(
        including include: @escaping @Sendable (QueuedCapture) -> Bool,
        completion: TaskCompletion,
        onStatus: @escaping @MainActor (TranscriptionRunStatus) -> Void
    ) {
        guard runTask == nil else {
            // A run is already going (a tap beat the launch handler). It will see everything.
            completion.complete(success: true)
            return
        }
        RecordingRemote.shared.refreshAfterStop()
        runTask = Task { [weak self] in
            var succeeded = true
            do {
                try await CaptureCoordinator.shared.runUnfinished(including: include) { status in
                    Task { @MainActor in
                        BackgroundTranscription.shared.status = status
                        onStatus(status)
                    }
                }
            } catch {
                succeeded = false
                Self.log.notice("background run ended early: \(error.localizedDescription, privacy: .public)")
            }
            await Self.afterRun()
            completion.complete(success: succeeded)
            self?.runTask = nil
            self?.status = nil
            if self?.continued === completion { self?.continued = nil }
            if self?.processing === completion { self?.processing = nil }
            RecordingRemote.shared.refreshAfterStop()
            // Anything left that should carry on by itself gets a window.
            await self?.scheduleResumeIfNeeded()
        }
    }

    /// What follows a run, whichever way it ended: send what is ready (the outbox holds it while
    /// offline), push the note queue, update the Lock Screen.
    private static func afterRun() async {
        await CaptureCoordinator.shared.drainPending()
        NoteQueueNudger.shared.nudge()
        RecordingRemote.shared.refreshAfterStop()
    }

    private static func message(for error: any Error) -> String? {
        if let attempt = error as? TranscriptionAttemptFailure, attempt.reason == .interrupted {
            return nil
        }
        return error.localizedDescription
    }

    /// The pacing the finisher waits on between chunks: heat, Low Power Mode, a live recording.
    nonisolated static func awaitClearance() async throws {
        try await TranscriptionPacing.awaitClearance(conditions: {
            await MainActor.run {
                DeviceConditions(
                    thermal: DeviceConditions.Thermal(ProcessInfo.processInfo.thermalState),
                    isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                    isRecording: RecordingRemote.shared.recorder.isCapturing
                )
            }
        })
    }
}

/// The `ContinuedTranscriptionHost` the finisher is built with: a hop to the main actor.
struct ContinuedTaskHost: ContinuedTranscriptionHost {
    func submit(_ request: TranscriptionTaskRequest) async throws {
        try await BackgroundTranscription.shared.submitContinued(request)
    }
}

/// `setTaskCompleted` exactly once, from whichever of the run's end and the expiration handler
/// gets there first. `BGTask` is not `Sendable`; this box is, and is the only thing that holds it.
private final class TaskCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var task: BGTask?

    init(_ task: BGTask) { self.task = task }

    func complete(success: Bool) {
        lock.lock()
        let task = self.task
        self.task = nil
        lock.unlock()
        task?.setTaskCompleted(success: success)
    }
}

private extension DeviceConditions.Thermal {
    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .serious
        }
    }
}
