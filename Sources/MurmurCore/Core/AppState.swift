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

    /// The app currently being offered, or `nil`.
    ///
    /// A passthrough rather than a stored mirror: `MeetingPromptController` is deliberately not
    /// `@Observable` — everything it decides has to stay drivable from a test — so a stored copy
    /// would not drive a SwiftUI view anyway, and would be a second place for the answer to live.
    /// Kept because the brief names it as this task's public interface, and Task 7 needs to know
    /// which app a lecture came from.
    public var meetingPrompt: String? { meetingPromptController.offeredBundleID }

    /// Whether a meeting recording is running, for the menu bar.
    public var isRecordingMeeting = false

    /// Whether this Mac holds a device key, for the menu-bar icon.
    ///
    /// A stored copy because the answer is a Keychain read, which an icon redrawn on every state
    /// change must not repeat. Assumed true until `start()` reads it, so nothing reads the
    /// Keychain before launch has decided to; kept current by `connectedToServer()` and
    /// `disconnectFromServer()`, the only two ways the key changes.
    public private(set) var isMacConnected = true

    /// When the meeting now being recorded started, and which app it was in.
    ///
    /// Captured at the click rather than recomputed at Stop, because a class is named for when it
    /// *began*: a second `Date()` at Stop would call a nine o'clock lecture "10:30". The phone had
    /// exactly this bug and fixed it with `CapturePlan`; this is the same decision, made at the
    /// same moment, for a capture that has no plan screen to hold it.
    ///
    /// Readable so the menu-bar popover can say where the recording came from and when it began.
    public private(set) var meetingStartedAt: Date?
    public private(set) var meetingAppName: String?

    // MARK: - Reaching the server

    /// Nil until this Mac has been registered, and rebuilt whenever the key changes.
    ///
    /// Not a `lazy var`: one read before enrolment would memoise `nil` for the life of the
    /// process, so every class recorded afterwards would silently have nowhere durable to go. Not
    /// a plain `if let cached` either — see `MeetingSyncCache`, which is where the rule and its
    /// test live: the thing being cached holds a credential for one account, so it must not
    /// outlive that credential.
    ///
    /// `@ObservationIgnored` because the getter below writes to it, and a stored property that
    /// `@Observable` is watching must not be written while a view is being drawn. Nothing on
    /// screen depends on *which* `MeetingSync` this is, only on `waitingMeetings`, which is
    /// observed.
    @ObservationIgnored private var syncCache = MeetingSyncCache()

    public var meetingSync: MeetingSync? {
        syncCache.value(for: MacEnrolment.deviceKey) { key in
            MeetingSync(
                queue: SyncQueue(
                    directory: AppPaths.applicationSupport
                        .appendingPathComponent("SyncQueue", isDirectory: true),
                    client: MurmurAPIClient(baseURL: MacEnrolment.baseURL, deviceKey: key),
                    // Read live, per item, rather than captured here. **This is what makes a
                    // disconnect take effect on work that is already running**: a `finish()` that
                    // started before the user signed out holds this queue across minutes of
                    // transcription, and its drain at the end asks again rather than using what
                    // was true when the recording stopped.
                    //
                    // "Is this Mac connected?", not "which account is it connected to?" — see
                    // `MeetingSync` for why the second question cannot be asked of this backend
                    // without stranding lectures.
                    isAuthorised: { MacEnrolment.isEnrolled }
                ),
                pipeline: MeetingTranscriptionPipeline(models: engine.models),
                recordingsDirectory: MeetingAudioFile.directory()
            )
        }
    }

    /// A reader for the Library window, or nil until this Mac has been registered.
    ///
    /// Built per call rather than cached, and the difference is the bug `meetingSync` above spends
    /// a paragraph on: one read before enrolment would memoise `nil` for the life of the process,
    /// and the window would be permanently "not connected" to a Mac that registered a minute
    /// later. `MurmurAPIClient` is a value type whose doc comment says call sites construct it
    /// freely — the `URLSession` is a shared static, so there is nothing per-client to leak.
    ///
    /// No cache object here, unlike `meetingSync`: that one wraps a `SyncQueue` with files on disk
    /// and a lifetime, and this is four stateless reads.
    public var libraryReader: (any LibraryReading)? {
        MacEnrolment.deviceKey.map {
            MurmurAPIClient(baseURL: MacEnrolment.baseURL, deviceKey: $0)
        }
    }

    /// What this Mac is still holding: classes that have not reached the server, and classes that
    /// have not been transcribed. Drawn by the menu bar through `WaitingSectionText`.
    ///
    /// Held here rather than read on demand because SwiftUI cannot await an actor while drawing.
    public private(set) var waitingMeetings: [QueuedCapture] = []

    /// Set while a resume is running, so the menu can say so rather than offering the button twice.
    public private(set) var isFinishingTranscription = false

    private init() {
        engine = DictationEngine(settings: AppSettings.shared)
        connectMeetings()
    }

    public func start() {
        // Every Design D surface draws the bundled face; say so once if it did not register.
        PastelFont.auditOnce()
        if OnboardingFlow.shouldPresentAtLaunch(hasCompletedOnboarding: settings.hasCompletedOnboarding) {
            isShowingOnboarding = true
        }
        // Onboarding is decided first so the launch policy already counts it: the delegate opens
        // that window straight after this, and settling `.accessory` here only to flip to
        // `.regular` a moment later is the race that left first launch with no Dock icon.
        applyActivationPolicy(openWindows: isShowingOnboarding ? [.onboarding] : nil)
        isMacConnected = MacEnrolment.isEnrolled
        engine.start()
        meetingWatcher.start()
        recoverMeetings()
    }

    /// Find classes this Mac still holds, and send whatever is ready.
    ///
    /// Three things, and none of them touches a microphone. **Adoption first**: a quit or a crash
    /// mid-lecture leaves a CAF that nothing references, and until it has an outbox entry it is
    /// invisible to every screen — the exact shape of the failure that lost four lectures on the
    /// phone. Then a drain, for classes transcribed on a previous launch that never got out.
    ///
    /// Transcription is deliberately **not** started here. The failure this all exists to fix was
    /// a missing speech model, and an automatic resume would answer it with a 600 MB download and
    /// minutes of failed inference on every launch for ever. The menu offers it instead.
    private func recoverMeetings() {
        Task {
            guard let meetingSync else { return }
            let adopted = await meetingSync.adoptOrphans(
                excluding: meetingRecorder.liveRecordingId.map { [$0] } ?? []
            )
            if !adopted.isEmpty {
                murmurLog(.info, Log.app, "app",
                          "adopted \(adopted.count) meeting recording(s) left by an earlier run")
            }
            await meetingSync.drain()
            await refreshWaiting()
        }
    }

    /// Joins the three meeting pieces: the watcher that notices, the controller that offers, and
    /// the recorder that only ever runs because somebody clicked.
    private func connectMeetings() {
        meetingWatcher.onOffer = { [weak self] bundleID in
            // The controller's answer, passed straight back: it refuses while something the user
            // has not read is on screen, and the watcher must not count that as an offer made.
            self?.meetingPromptController.offer(bundleID: bundleID) ?? false
        }

        meetingPromptController.isRecording = { [weak self] in
            self?.meetingRecorder.isRecording ?? false
        }
        meetingPromptController.onSuppress = { [weak self] bundleID in
            self?.meetingWatcher.suppress(bundleID)
        }
        meetingPromptController.onStartRecording = { [weak self] bundleID in
            self?.startMeetingRecording(bundleID: bundleID)
        }
        meetingPromptController.onStopRecording = { [weak self] in
            Task { await self?.stopMeetingRecording() }
        }
        meetingPromptController.onOpenScreenRecordingSettings = { [weak self] in
            self?.engine.permissions.openScreenRecordingSettings()
        }
        meetingPromptController.onPresentationChange = { [weak self] presentation in
            guard let self else { return }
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
    private func startMeetingRecording(bundleID: String?) {
        // Carried in from the click rather than read back off the controller. The offer is
        // dismissed before this runs — that is what `perform(.record)` does — and dismissing
        // clears `offeredBundleID`, so reading it here found nil every time and every class was
        // titled "Meeting — …". See `MeetingPromptController.onStartRecording`.
        let appName = bundleID.flatMap { MeetingPromptText.knownNames[$0] }

        // **Asked for at the click, which is the only moment it makes sense to ask.**
        //
        // System audio is the lecture, and this permission is what makes it available. The check
        // is here rather than at launch because a dictation-only user should never be asked for
        // it, and it is `request` rather than `preflight` so the first click shows the system
        // prompt instead of an error about something the user has never heard of.
        //
        // Returning false does not start anything — and cannot, since this is the only path to
        // `MeetingRecorder.start`. The offer is re-armed so that granting the permission and
        // trying again does not mean waiting for the next class.
        guard engine.permissions.requestScreenRecording() else {
            murmurLog(.error, Log.audio, "audio",
                      "meeting recording needs Screen Recording, which is not granted")
            meetingWatcher.allowAnotherOffer()
            meetingPromptController.showScreenRecordingNeeded()
            return
        }

        Task {
            do {
                try await meetingRecorder.start(captureMicrophone: true)
                isRecordingMeeting = true
                meetingStartedAt = Date()
                meetingAppName = appName
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                murmurLog(.error, Log.audio, "audio", "meeting recording did not start: \(message)")
                // The offer is made once per call, so without this the user who grants the
                // missing permission has no way back to it short of leaving the class.
                meetingWatcher.allowAnotherOffer()
                // Told, not logged. A Record button that appears to do nothing is how someone
                // ends up believing a class was captured.
                meetingPromptController.showProblem(
                    title: MeetingPromptText.startFailedTitle,
                    detail: message
                )
            }
        }
    }

    /// The popover's "Start recording" (user decision: the detector misses some calls).
    ///
    /// A click, like the offer's Record, and it takes the same path: `MeetingPromptController`
    /// checks the disk, then calls `startMeetingRecording`, which asks for Screen Recording at
    /// the click. Never called by anything automatic.
    public func startManualRecording() {
        meetingPromptController.startManually()
    }

    public func stopMeetingRecording() async {
        let startedAt = meetingStartedAt ?? Date()
        let appName = meetingAppName
        let url = await meetingRecorder.stop()
        let duration = meetingRecorder.elapsed
        isRecordingMeeting = false
        meetingStartedAt = nil
        meetingAppName = nil

        // Before the `url` check, deliberately. A failure is the case most likely to come back
        // with nothing to show, and a guard above this would silence exactly the report it is
        // here to make.
        if let failure = meetingRecorder.writeFailure {
            meetingPromptController.showProblem(
                title: MeetingPromptText.writeFailureTitle,
                detail: MeetingPromptText.writeFailureBody(failure.localizedDescription)
            )
        }

        guard let url else { return }
        murmurLog(.info, Log.audio, "audio", "meeting recording saved to \(url.lastPathComponent)")

        // **Unenrolled is the one case this cannot make safe, and it is worth being plain about.**
        // With no device key there is no outbox to write to, so there is nowhere durable to put
        // the class. The audio is on disk and `recoverMeetings` adopts it as soon as a key exists,
        // which is the strongest answer available — but until then it is a file and nothing else,
        // so the user is told rather than left to find out.
        guard let meetingSync else {
            meetingPromptController.showProblem(
                title: MeetingPromptText.notConnectedTitle,
                detail: MeetingPromptText.notConnectedBody
            )
            return
        }

        do {
            // The durable write is the first thing inside this call and the model download is the
            // second. That order is the whole feature — see `MeetingSync.finish`.
            try await meetingSync.finish(
                recording: url, startedAt: startedAt, duration: duration, appName: appName
            )
        } catch {
            // Reported, not swallowed. A transcription that failed leaves a recoverable entry, and
            // the menu bar now says so — but a user who has just stopped a class deserves to hear
            // it then rather than discover it later.
            //
            // Said in the same words the card will use a moment later, through the same type, and
            // on a Mac rather than on "this phone". `TranscriptionAttemptFailure` carries the step
            // that failed, which is the part worth knowing; its own `errorDescription` is the
            // iPhone's wording and is not shown here.
            let message = MeetingSync.failureMessage(error)
            murmurLog(.error, Log.audio, "audio", "meeting was not transcribed: \(message)")
            meetingPromptController.showProblem(
                title: MeetingPromptText.transcriptionFailedTitle, detail: message
            )
        }
        await refreshWaiting()
    }

    /// This Mac has just been registered: go and find the classes it recorded before it was.
    ///
    /// **Recordings made while unenrolled are the one case `MeetingSync` cannot make durable** —
    /// with no device key there is no outbox to write to — so they sit on disk as files nothing
    /// references. Adoption is exactly the mechanism for that, and connecting is the moment it
    /// becomes possible, so it runs here rather than only at the next launch.
    public func connectedToServer() {
        isMacConnected = MacEnrolment.isEnrolled
        recoverMeetings()
    }

    /// Forget this Mac's device key, and stop using it in the same statement.
    ///
    /// **One method rather than a `MacEnrolment.signOut()` at the call site**, because doing only
    /// the first half is exactly the bug this replaces: deleting the Keychain item while a built
    /// `MeetingSync` survives leaves a live client pointed at the account the user has just left,
    /// and classes recorded afterwards would have gone on reaching it. `MeetingSyncCache` makes
    /// that structurally impossible — it is keyed on the credential — and this clears the list on
    /// screen so the window agrees.
    public func disconnectFromServer() {
        MacEnrolment.signOut()
        isMacConnected = false
        syncCache.clear()
        waitingMeetings = []
        murmurLog(.info, Log.app, "app", "this Mac was disconnected from Murmur")
    }

    // MARK: - What this Mac is still holding

    /// Re-read the outbox. Cheap — a directory of small JSON files — and called after anything
    /// that can change it.
    public func refreshWaiting() async {
        guard let meetingSync else {
            waitingMeetings = []
            return
        }
        waitingMeetings = await meetingSync.waiting()
    }

    /// Transcribe every class on this Mac that still owes a transcript, then send them.
    ///
    /// The action behind "Finish transcribing". A resume, not a restart: the outbox entry already
    /// holds the identity, the name and the duration, so this fills in the one missing field, and
    /// a class whose *upload* failed is untouched by it.
    public func finishTranscribingMeetings() {
        guard let meetingSync, !isFinishingTranscription else { return }
        isFinishingTranscription = true
        Task {
            defer { isFinishingTranscription = false }
            do {
                try await meetingSync.resumeUnfinished()
            } catch {
                // Same words as the card the user is about to look at, and the same words a
                // failure at Stop is reported in. One vocabulary, one place.
                let message = MeetingSync.failureMessage(error)
                murmurLog(.error, Log.app, "app", "finishing transcription: \(message)")
                meetingPromptController.showProblem(
                    title: MeetingPromptText.transcriptionFailedTitle, detail: message
                )
            }
            await refreshWaiting()
        }
    }

    /// Un-park everything in the outbox and try it again — the action behind "Try uploading again".
    public func retryMeetingUploads() {
        guard let meetingSync else { return }
        Task {
            await meetingSync.retryParked()
            await refreshWaiting()
        }
    }

    /// Accessory (menu bar only) or regular (Dock icon + ⌘-Tab).
    ///
    /// **The one place that decides.** `showInDock` is a floor: the app is `.regular` if the user
    /// asked for a Dock icon *or* any Murmur window is open (`LibraryActivation`), and `.accessory`
    /// otherwise. Callers that know a window is closing pass the open set themselves.
    ///
    /// **Only an actual change touches `NSApp`.** Re-setting `.regular` while a window is up can
    /// reshuffle window order and focus, and this is asked on every window open and close. The
    /// recording HUD and the meeting offer never call this: they are non-activating panels.
    /// Activation after a switch to `.regular` is `WindowPresenter.show()`'s, so that a launch
    /// with "Show in Dock" on does not steal focus.
    public func applyActivationPolicy(openWindows: Set<MurmurWindow>? = nil) {
        let open = openWindows ?? WindowPresenter.openSet()
        let policy = LibraryActivation.policy(forOpen: open, showInDock: settings.showInDock)
        let target: NSApplication.ActivationPolicy = policy == .regular ? .regular : .accessory
        let label = policy == .regular ? "regular (Dock icon)" : "accessory (menu bar only)"
        let windows = open.map(\.rawValue).sorted().joined(separator: ",")
        guard NSApp.activationPolicy() != target else {
            murmurLog(.debug, Log.app, "app", "activation policy unchanged: \(label) [open: \(windows)]")
            return
        }
        NSApp.setActivationPolicy(target)
        // The Dock tile is created now, not at launch; hand it the chosen icon again rather
        // than trust it to pick up one set while Murmur was menu-bar only.
        if policy == .regular, !settings.appIcon.isDefault { AppIconDock.apply(settings.appIcon) }
        murmurLog(.info, Log.app, "app", "activation policy: \(label) [open: \(windows); showInDock: \(settings.showInDock)]")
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
