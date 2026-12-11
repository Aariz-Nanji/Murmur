import AVFoundation
import AppIntents
import Foundation
import MurmurKit
import UIKit
import os

/// The single recording controller that the Action Button, Shortcuts, Siri and the Control Center
/// control all talk to — and that owns **the app's one `AudioRecorderService`**.
///
/// `LibraryView` used to create the recorder as its own `@State`. It now takes this one
/// (`@State private var recorder = RecordingRemote.shared.recorder`), so there is exactly one
/// recorder in the process whichever way a recording was started.
///
/// ## Two ways a command is carried out
///
/// **Routed to the library (the normal case).** When `LibraryView` is alive it registers its own
/// `startRecording()` / `finishRecording()` through a `Link`. A command then runs *exactly* the
/// code the Record and Stop buttons run — same `CapturePlan`, same folder, same name prompt, same
/// `CaptureCoordinator.finish` — synchronously, inside the intent. Nothing about saving or
/// transcribing is reimplemented here.
///
/// **Headless.** On iOS 18 an Action Button press on a locked phone can launch the app in the
/// background, and a background launch does not necessarily create a SwiftUI scene — so there may
/// be no `LibraryView` to route to. Then this starts the shared recorder itself with the plan the
/// library would have made for "record now" (suggested title, no folder change), and stops it into
/// the same `CaptureCoordinator.finish`. When the library does appear it adopts the plan, so a
/// headless start followed by a Stop tapped in the app is still one recording with one name.
@MainActor
final class RecordingRemote: RecordingControlling {

    static let shared = RecordingRemote()

    /// The app's only recorder.
    let recorder = AudioRecorderService()

    private let liveActivity = RecordingLiveActivity()
    private lazy var runner = RecordingCommandRunner(controller: self)

    /// What the library registered, held weakly through `Link` so a library that has gone (sign
    /// out) stops being routed to without needing an `onDisappear` — which a full-screen cover
    /// would fire while the recording screen is up.
    private weak var link: Link?

    /// The plan for a recording this class started headless, keyed by the session it belongs to.
    private var headlessPlan: (clientId: UUID, plan: CapturePlan)?

    /// Wall-clock time of the last successful start and stop, for the toggle debounce windows.
    /// Timing only: whether something *is* recording is always read from `recorder`.
    private var lastStart: Date?
    private var lastStop: Date?

    private static let log = Logger(subsystem: "com.aariznanji.murmurnotes", category: "ActionButton")

    private init() {}

    // MARK: - Commands

    /// Run a command and return what to tell the person. Throws only for a start that failed.
    ///
    /// `continueInForeground` is the intent's own `requestToContinueInForeground`, passed in
    /// because only an intent can call it. Used on iOS 17, where the microphone cannot be opened
    /// from the background: the app is brought to the front first (unlocking if needed), then the
    /// recording starts there.
    func run(
        _ command: RecordingCommand,
        continueInForeground: @escaping @MainActor () async throws -> Void
    ) async throws -> IntentDialog {
        liveActivity.follow(recorder)
        pendingForegroundHop = continueInForeground
        defer { pendingForegroundHop = nil }

        let before = runner.activity
        let decision: RecordingDecision
        do {
            decision = try await runner.run(command)
        } catch {
            Self.log.error("\(String(describing: command), privacy: .public) from \(String(describing: before), privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        Self.log.notice("\(String(describing: command), privacy: .public) from \(String(describing: before), privacy: .public) -> \(String(describing: decision), privacy: .public); app \(Self.appStateName, privacy: .public)")

        switch decision {
        case .start:
            return "Recording."
        case .mark:
            return "Marked."
        case .notMarkedWhilePaused:
            return "The recording is paused, so nothing was marked. Open Murmur to resume it."
        case .stop, .recoverOrphan:
            return "Stopped. Murmur is saving and transcribing it."
        case .alreadyStarting:
            return "Murmur is already starting a recording."
        case .alreadyStopped:
            return "Murmur has just stopped recording."
        case .alreadyRecording:
            return "Murmur is already recording."
        case .nothingToStop:
            return "Murmur isn't recording."
        }
    }

    private var pendingForegroundHop: (@MainActor () async throws -> Void)?

    // MARK: - RecordingControlling

    var activity: RecorderActivity {
        let live: RecorderActivity
        switch recorder.session?.state {
        case .recording: live = .recording
        case .paused: live = .paused
        case .interrupted: live = .interrupted
        default: live = .idle
        }
        return RecordingToggle.activity(
            live: live,
            secondsSinceStart: lastStart.map { Date().timeIntervalSince($0) },
            secondsSinceStop: lastStop.map { Date().timeIntervalSince($0) },
            orphanedRecording: liveActivity.hasLeftover
        )
    }

    func beginRecording() async throws {
        guard DeviceEnrolment.isEnrolled else { throw RemoteError.notSetUp }

        // The permission prompt can only be shown over the app. Opening the app for it is what
        // the iOS 17 path does anyway; on 18+ an unasked permission in the background is a
        // first-run-only case.
        let canAsk: Bool
        if #available(iOS 18.0, *) {
            canAsk = UIApplication.shared.applicationState == .active
        } else {
            canAsk = true
        }
        switch MicrophoneGate.refusal(for: AudioRecorderService.microphoneAccess, canAsk: canAsk) {
        case .denied: throw RemoteError.microphoneDenied
        case .notAskedYet: throw RemoteError.microphoneNotAskedYet
        case nil: break
        }

        if #unavailable(iOS 18.0), UIApplication.shared.applicationState != .active {
            // iOS 17: no `AudioRecordingIntent`, so bring the app forward before touching the
            // microphone. This suspends until the app is in front (after Face ID if locked).
            try await pendingForegroundHop?()
            // A cold launch: the scene is connecting now and the library registers in its first
            // `.task`. Give it a moment, so the start is routed to the library and the recording
            // screen opens, rather than starting headless behind the library.
            await waitForLibrary()
        }

        // The Live Activity goes up *before* the microphone opens, and from right here — inside
        // the intent's `perform()`, which is the one window in which a background app may request
        // one (the intents are `LiveActivityIntent`s; see `ToggleRecordingIntent`). iOS 18 only
        // lets an `AudioRecordingIntent` record in the background alongside a Live Activity, so it
        // has to exist by the time input starts; if the start then fails, `sync()` takes it down.
        let hasLiveActivity = liveActivity.prepareForStart()
        if !hasLiveActivity, UIApplication.shared.applicationState != .active {
            // Without one, iOS opens the microphone and then hands the app silence (seen in the
            // simulator: a file that never grew past its header) or stops it outright. Saying so
            // beats a lecture that turns out, an hour later, to be empty.
            if #available(iOS 18.0, *) {
                Self.log.error("no Live Activity for a background start; refusing to record silence")
                throw RemoteError.liveActivitiesOff
            }
        }
        do {
            if let link {
                // No "busy transcribing" refusal any more: a recording pre-empts transcription
                // (`BackgroundTranscription.preemptForRecording`), which resumes after.
                switch link.start() {
                case .started: break
                case .failed: throw RemoteError.couldNotStart(nil)
                }
            } else {
                try startHeadless()
            }
        } catch {
            liveActivity.sync()
            throw error
        }

        lastStart = Date()
        lastStop = nil
        liveActivity.sync()
        Self.feedback(.success)
    }

    func endRecording() {
        if let link {
            link.stop()
            headlessPlan = nil
        } else {
            finishHeadless()
        }
        lastStart = nil
        lastStop = Date()
        liveActivity.sync()
        Self.feedback(.success)
    }

    /// The process that was recording died (see `RecorderActivity.orphaned`). Its audio is on disk
    /// as a readable CAF; save it through the same outbox `finish` writes to, and take its Live
    /// Activity down so the Lock Screen stops claiming a recording.
    func markRecording() {
        mark()
    }

    func recoverOrphanedRecording() async {
        liveActivity.endLeftovers()
        lastStart = nil
        lastStop = Date()
        let extraTime = BackgroundTime(named: "Murmur.recoverRecording")
        let adopted = await CaptureCoordinator.shared.adoptOrphanedRecordings(
            excluding: recorder.isCapturing ? recorder.session?.clientId : nil
        )
        extraTime.end()
        Self.log.notice("recovered \(adopted.count, privacy: .public) recording(s) left by a previous process")
        Self.feedback(.success)
    }

    // MARK: - After Stop

    /// Bring the Live Activity's after-Stop card up to date with the outbox. Cheap; called whenever
    /// a run starts or ends, and when the note queue reports.
    func refreshAfterStop() {
        guard let id = liveActivity.afterStopClientId else { return }
        let isTranscribing = BackgroundTranscription.shared.isWorking
        Task {
            let entry = await CaptureCoordinator.shared.entry(for: id)
            liveActivity.showAfterStop(entry: entry, isTranscribing: isTranscribing)
        }
    }

    func noteQueueReported(_ nudge: NoteQueueNudge) {
        liveActivity.noteQueueSettled(
            nudge.stoppedBecause == .queueEmpty && (nudge.outstanding ?? 0) == 0
        )
        refreshAfterStop()
    }

    // MARK: - Mark

    /// Add a mark to the recording in progress — the Live Activity's Mark button. Does nothing
    /// when nothing is live, so a stale Lock Screen button cannot create anything.
    @discardableResult
    func mark() -> Bool {
        liveActivity.follow(recorder)
        guard recorder.isCapturing else { return false }
        recorder.addBookmark()
        liveActivity.sync()
        Self.feedback(.success)
        return true
    }

    // MARK: - Headless

    private func startHeadless() throws {
        let plan = CapturePlan(
            title: CaptureNaming.suggestedTitle(folderName: nil, at: Date()),
            filing: .unchanged
        )
        do {
            try recorder.start(type: .lecture)
        } catch AudioRecorderService.RecordingError.microphoneDenied {
            throw RemoteError.microphoneDenied
        } catch {
            throw RemoteError.couldNotStart(error.localizedDescription)
        }
        if let clientId = recorder.session?.clientId {
            headlessPlan = (clientId, plan)
            // `headlessPlan` holds it in memory whatever the disk says; a failed write only
            // matters to a later process, which falls back to the suggested name.
            do {
                try CaptureCoordinator.plans.save(plan, for: clientId)
            } catch {
                Self.log.error("could not save a headless recording's plan: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The same steps as `LibraryView.finishRecording`, in the same order: stop first (which is
    /// what finalises the session's duration), then hand file, session and plan to
    /// `CaptureCoordinator.finish`, whose first act is the durable queue write.
    private func finishHeadless() {
        let url = recorder.stop()
        guard let url, let session = recorder.session else { return }

        // The plan store first: this process's newest choice (held in memory even if writing it
        // to disk failed), else the one a previous process saved, so a recording the library started and then lost (its scene was torn down
        // mid-lecture) keeps the folder the student switched to. A recording started before plans
        // were stored has none; it gets the name the library would have suggested at its start, so
        // the audio is saved and named rather than left as an orphan.
        let plan = CaptureCoordinator.plans.plan(
            for: session.clientId,
            otherwise: headlessPlan.flatMap { $0.clientId == session.clientId ? $0.plan : nil }
                ?? CapturePlan(
                    title: CaptureNaming.suggestedTitle(folderName: nil, at: session.startedAt),
                    filing: .unchanged
                )
        )
        headlessPlan = nil

        // The same Stop the library runs: outbox first, then a background run if iOS will take
        // one (it usually will not from the background — a continued-processing task is submitted
        // on behalf of the foreground app), else inline under a background assertion. If the time
        // runs out the pass pauses with its checkpoint and resumes later. See
        // `BackgroundTranscription`.
        BackgroundTranscription.shared.finish(recording: url, session: session, plan: plan)
    }

    private func waitForLibrary() async {
        for _ in 0..<30 where link == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: - Library registration

    /// How `LibraryView` hands its own start and stop to the remote. The view holds this as
    /// `@State`; when the view's state goes, so does the link, and commands fall back to headless.
    @MainActor
    final class Link {
        enum StartResult { case started, failed }

        fileprivate var start: () -> StartResult = { .failed }
        fileprivate var stop: () -> Void = {}

        /// Register the library's handlers. `adopt` receives the plan of a recording that was
        /// started headless before the library existed, so the library's Stop saves it under the
        /// name it was given.
        func attach(
            start: @escaping () -> StartResult,
            stop: @escaping () -> Void,
            adopt: (CapturePlan) -> Void
        ) {
            self.start = start
            self.stop = stop
            RecordingRemote.shared.link = self
            RecordingRemote.shared.liveActivity.follow(RecordingRemote.shared.recorder)
            if let pending = RecordingRemote.shared.adoptablePlan() { adopt(pending) }
        }
    }

    private func adoptablePlan() -> CapturePlan? {
        // Any live recording, not only a headless one: a library rebuilt mid-lecture (its scene
        // was torn down) takes up the latest stored plan rather than starting with none.
        guard recorder.isCapturing, let id = recorder.session?.clientId else { return nil }
        // Kept as well as handed over: if the library goes away again mid-lecture, a headless
        // stop still knows the name and folder.
        if let stored = CaptureCoordinator.plans.plan(for: id) { return stored }
        guard let headlessPlan, headlessPlan.clientId == id else { return nil }
        return headlessPlan.plan
    }

    // MARK: -

    /// `beginBackgroundTask`, ended exactly once whether the work finishes or iOS calls time.
    @MainActor
    private final class BackgroundTime {
        private var id = UIBackgroundTaskIdentifier.invalid

        init(named name: String) {
            id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
                MainActor.assumeIsolated { self?.end() }
            }
        }

        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    private static var appStateName: String {
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }

    private static func feedback(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        // Only heard with the app in front; in the background the Action Button's own press haptic
        // and the Live Activity appearing or going are the feedback.
        guard UIApplication.shared.applicationState == .active else { return }
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }

    enum RemoteError: LocalizedError, CustomLocalizedStringResourceConvertible {
        case notSetUp
        case microphoneDenied
        case microphoneNotAskedYet
        case liveActivitiesOff
        case couldNotStart(String?)

        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .notSetUp:
                return "Open Murmur and finish setting up first."
            case .microphoneDenied:
                return "Murmur can't record without the microphone. You can turn it on in Settings."
            case .microphoneNotAskedYet:
                return "Open Murmur once and allow the microphone, then try again."
            case .liveActivitiesOff:
                return "To record from the Lock Screen, turn on Live Activities for Murmur in Settings, or open Murmur and tap Record."
            case .couldNotStart(let detail?):
                return "Murmur couldn't start recording: \(detail)"
            case .couldNotStart(nil):
                return "Murmur couldn't start recording. Open Murmur to see why."
            }
        }

        var errorDescription: String? { String(localized: localizedStringResource) }
    }
}
