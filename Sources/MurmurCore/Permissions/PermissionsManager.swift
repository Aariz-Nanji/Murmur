import AVFoundation
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit.hidsystem
import MurmurKit
import Observation

/// Murmur needs several *separate* macOS permissions. They are granted independently, they fail
/// differently, and most of them cannot be re-checked reliably without a relaunch. This type is
/// the single place that knows the difference (PRD §6).
///
/// Three of them — Microphone, Accessibility, Input Monitoring — are what dictation needs and
/// are modelled as `Permission` cases that onboarding iterates. Screen Recording, which meeting
/// capture needs, is a separate flag; see `screenRecordingGranted` for why it is not a fourth case.
///
/// Background for anyone new to macOS: they all live in a system database called **TCC**
/// (Transparency, Consent and Control). TCC keys its decisions off the app's *bundle
/// identifier plus its code signature*. That has two consequences that bite during development:
///
///  1. Re-signing the app with a different identity looks like a brand-new app to TCC, so all
///     grants vanish. Murmur always signs ad-hoc with a fixed bundle ID to keep this stable.
///  2. Once macOS has cached a "yes" for a running process, revoking it in System Settings
///     often doesn't take effect until relaunch — and vice versa.
@MainActor
@Observable
public final class PermissionsManager {

    public enum Status: Equatable, Sendable {
        /// Never asked. We can still show the system prompt.
        case notDetermined
        case granted
        /// The user said no, or the grant was revoked. Only System Settings can fix it now.
        case denied

        public var isGranted: Bool { self == .granted }
    }

    public enum Permission: String, CaseIterable, Identifiable, Sendable {
        case microphone
        case accessibility
        case inputMonitoring

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .microphone: return "Microphone"
            case .accessibility: return "Accessibility"
            case .inputMonitoring: return "Input Monitoring"
            }
        }

        public var why: String {
            switch self {
            case .microphone:
                return "To hear you while you hold the dictation key, and during a class you chose to record. Speech is transcribed on this Mac."
            case .accessibility:
                return "To type the transcribed text into whichever app you're using, and to avoid pasting into password fields."
            case .inputMonitoring:
                return "To notice your dictation key even when Murmur isn't the app in front."
            }
        }

        /// The System Settings pane for this permission.
        public var pane: PrivacyPane {
            switch self {
            case .microphone: return .microphone
            case .accessibility: return .accessibility
            case .inputMonitoring: return .inputMonitoring
            }
        }

        /// Deep link into the exact System Settings pane. The URLs live in `SystemSettingsLink`.
        public var settingsURL: URL? {
            SystemSettingsLink.url(for: pane)
        }

        /// Whether granting this permission needs the app relaunched before it takes effect.
        ///
        /// Accessibility and Input Monitoring are both checked by the kernel when the event tap
        /// is *created*; flipping the switch afterwards does not retroactively bless a live
        /// process. Murmur tries to re-create the tap in place first and only then offers to
        /// relaunch, but we tell the user up front so a failure isn't mysterious.
        public var mayRequireRelaunch: Bool {
            switch self {
            case .microphone: return false
            case .accessibility, .inputMonitoring: return true
            }
        }
    }

    public private(set) var microphone: Status = .notDetermined
    /// The microphone with restricted kept apart from denied, for the permission rows.
    public private(set) var microphoneAccess: MicrophoneAccess = .notDetermined
    public private(set) var accessibility: Status = .notDetermined
    public private(set) var inputMonitoring: Status = .notDetermined

    /// Screen Recording, which is what macOS calls the right to capture system audio through
    /// ScreenCaptureKit (`SystemAudioCapture`).
    ///
    /// Deliberately *not* a `Permission` case. The three above are what dictation — the whole
    /// app for most users — cannot run without, and `allGranted` / `missing` drive onboarding
    /// off exactly that list. Adding a fourth case would block onboarding on a permission only
    /// meeting capture needs, and would ask for screen access from someone who only ever dictates.
    /// So it is a separate flag, checked at the moment a meeting recording is offered.
    public private(set) var screenRecordingGranted = false

    /// Screen Recording as it was when this process started. macOS decides what a process may
    /// capture when it starts, so a grant that arrives later is real but not yet in effect.
    @ObservationIgnored private var screenRecordingAtLaunch = false

    /// Granted in System Settings while Murmur was running: on, but not until Murmur restarts.
    public var screenRecordingNeedsRelaunch: Bool {
        screenRecordingGranted && !screenRecordingAtLaunch
    }

    /// Set once we observe a permission flip from denied → granted while running, meaning the
    /// event tap probably needs to be rebuilt or the app relaunched.
    public private(set) var needsRelaunch = false

    private var pollTimer: Timer?
    /// How many permission views are open. Onboarding and Settings can both be on screen, and
    /// closing one must not stop the poll the other relies on.
    private var pollClients = 0
    private var lastAccessibility: Status = .notDetermined
    private var lastInputMonitoring: Status = .notDetermined
    private var lastScreenRecording = false

    public init() {
        // Before the first read, so that read is not mistaken for a grant arriving mid-session.
        screenRecordingAtLaunch = CGPreflightScreenCaptureAccess()
        refresh()
        lastAccessibility = accessibility
        lastInputMonitoring = inputMonitoring
        lastScreenRecording = screenRecordingGranted
    }

    // MARK: - Reading state

    public func status(for permission: Permission) -> Status {
        switch permission {
        case .microphone: return microphone
        case .accessibility: return accessibility
        case .inputMonitoring: return inputMonitoring
        }
    }

    public var allGranted: Bool {
        microphone.isGranted && accessibility.isGranted && inputMonitoring.isGranted
    }

    public var missing: [Permission] {
        Permission.allCases.filter { !status(for: $0).isGranted }
    }

    /// Re-read every permission from the system. Cheap; safe to call often.
    public func refresh() {
        let before = (microphoneAccess, accessibility, inputMonitoring, screenRecordingGranted)
        // Written only when changed, so observers see real transitions and the 1 Hz poll does not
        // redraw every permission view each second.
        let mic = MicrophoneAuthorization.current()
        if mic != microphoneAccess { microphoneAccess = mic }
        let micStatus = Self.status(mic)
        if micStatus != microphone { microphone = micStatus }
        let ax: Status = AXIsProcessTrusted() ? .granted : .denied
        if ax != accessibility { accessibility = ax }
        let im = Self.inputMonitoringStatus()
        if im != inputMonitoring { inputMonitoring = im }
        // Preflight only — the request variant below shows a prompt, and `refresh()` runs on a
        // timer while the permissions UI is open, so checking must stay side-effect free.
        let screen = CGPreflightScreenCaptureAccess()
        if screen != screenRecordingGranted { screenRecordingGranted = screen }

        if before != (microphoneAccess, accessibility, inputMonitoring, screenRecordingGranted) {
            murmurLog(.info, Log.permissions, "permissions",
                      "state: microphone \(microphoneAccess.rawValue), accessibility \(accessibility), "
                      + "inputMonitoring \(inputMonitoring), screenRecording \(screenRecordingGranted)"
                      + (screenRecordingNeedsRelaunch ? " (needs relaunch)" : ""))
        }

        // A grant that appears while we're running means our event tap was created without it.
        if lastAccessibility != .granted && accessibility == .granted { needsRelaunch = true }
        if lastInputMonitoring != .granted && inputMonitoring == .granted { needsRelaunch = true }
        // Screen Recording is the same story and is detected the same way — and this, not the
        // return value of `CGRequestScreenCaptureAccess()`, is where it is normally caught. That
        // call returns before the user has answered its alert, so the realistic sequence is:
        // alert appears (or the user goes to System Settings), the 1 Hz poll keeps calling
        // `refresh()`, and the flip is seen here several ticks later.
        if !lastScreenRecording && screenRecordingGranted { needsRelaunch = true }
        lastAccessibility = accessibility
        lastInputMonitoring = inputMonitoring
        lastScreenRecording = screenRecordingGranted
    }

    /// Through `MicrophoneAuthorization`, not `AVCaptureDevice` alone: the capture status does
    /// not see a switch turned on in System Settings while Murmur runs, which would leave
    /// dictation refusing a microphone the user has already allowed until a relaunch.
    private static func status(_ access: MicrophoneAccess) -> Status {
        switch access {
        case .granted: return .granted
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        }
    }

    private static func inputMonitoringStatus() -> Status {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return .granted
        case kIOHIDAccessTypeDenied: return .denied
        default: return .notDetermined
        }
    }

    // MARK: - Requesting

    /// Ask for a permission. Returns the status *after* the attempt.
    ///
    /// Only Microphone has a real in-app prompt with a callback. Accessibility shows a system
    /// alert that links to Settings but never calls us back; Input Monitoring shows a similar
    /// one-shot alert. For those two the honest flow is: fire the prompt, then poll.
    @discardableResult
    public func request(_ permission: Permission) async -> Status {
        switch permission {
        case .microphone:
            if microphone == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else if microphone == .denied {
                openSettings(for: PrivacyPane.microphone)
            }

        case .accessibility:
            if accessibility != .granted {
                // Passing the prompt option shows the "Murmur would like to control this
                // computer" alert. If the user already denied once, macOS silently does
                // nothing — so we also open the pane.
                //
                // The key is spelled out rather than read from `kAXTrustedCheckOptionPrompt`:
                // that global is imported as a mutable `var`, which Swift 6 rightly refuses to
                // treat as concurrency-safe. Its value is API and has never changed.
                let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                openSettings(for: PrivacyPane.accessibility)
            }

        case .inputMonitoring:
            if inputMonitoring != .granted {
                // This is what asks macOS to show the "Murmur would like to receive keystrokes"
                // prompt, and — importantly — what registers Murmur in the Input Monitoring
                // list at all. Opening System Settings in the same breath used to dismiss that
                // prompt before the user could answer it, so give it a moment to appear and
                // only fall back to the settings pane if it changed nothing.
                let granted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
                if !granted {
                    try? await Task.sleep(for: .milliseconds(1200))
                    refresh()
                    if inputMonitoring != .granted {
                        openSettings(for: PrivacyPane.inputMonitoring)
                    }
                }
            }
        }

        refresh()
        murmurLog(.info, Log.permissions, "permissions",
                  "requested \(permission.rawValue) -> \(status(for: permission))")
        return status(for: permission)
    }

    /// Ask for Screen Recording, the permission `SystemAudioCapture` needs. Returns the state
    /// *after* the attempt.
    ///
    /// Follows the Accessibility branch of `request(_:)` rather than the Microphone one, because
    /// it behaves the same way: `CGRequestScreenCaptureAccess()` shows the system alert exactly
    /// once and never calls back, so a user who said no the first time gets nothing at all from
    /// it — hence opening the pane too. It returns a Bool, but that Bool is the *preflight*
    /// answer taken before the user has touched the alert, so it is ignored in favour of
    /// re-reading the system.
    ///
    /// Screen Recording also shares Accessibility's relaunch problem: macOS decides what a
    /// process may capture when it first asks, so ticking the box mid-session does not bless the
    /// running copy. Setting `needsRelaunch` is `refresh()`'s job, not this method's — by the
    /// time the user has answered the alert this call has long since returned, so the flip is
    /// seen by the poll. There is no second mechanism; `relaunch()` still does the work.
    @discardableResult
    public func requestScreenRecording() -> Bool {
        if !screenRecordingGranted {
            _ = CGRequestScreenCaptureAccess()
            refresh()
            if !screenRecordingGranted { openScreenRecordingSettings() }
        }
        murmurLog(.info, Log.permissions, "permissions",
                  "requested screenRecording -> \(screenRecordingGranted)")
        return screenRecordingGranted
    }

    /// Kept beside its sibling flag rather than in `Permission` for the reason
    /// `screenRecordingGranted` explains. The URL is `SystemSettingsLink`'s.
    public func openScreenRecordingSettings() {
        openSettings(for: .screenRecording)
    }

    /// Other copies of Murmur installed on this Mac.
    ///
    /// This matters more than it sounds. System Settings lists every copy under the same name
    /// "Murmur", so a user with a build folder *and* an /Applications install can easily tick
    /// the box for the copy that isn't running — and then reasonably conclude the app is
    /// broken. Detecting it lets the UI say so instead of leaving them stuck.
    public var duplicateCopies: [URL] {
        guard let identifier = Bundle.main.bundleIdentifier else { return [] }
        let mine = Bundle.main.bundleURL.standardizedFileURL
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier)
            .map(\.standardizedFileURL)
            .filter { $0 != mine }
    }

    /// Clear every TCC grant for Murmur and restart.
    ///
    /// The escape hatch for the situation this app is unusually prone to: because Murmur is
    /// ad-hoc signed, every rebuild produces a new signature, and macOS can be left holding a
    /// ticked checkbox that refers to a signature no longer in use. There is no API for this —
    /// `tccutil` is the only tool that can do it — so we shell out.
    public func resetAllAndRelaunch() {
        guard let identifier = Bundle.main.bundleIdentifier else { return }

        // "ScreenCapture" is tccutil's name for Screen Recording. Included because it is subject
        // to the same ad-hoc-signature staleness as the other three — a ticked box pointing at a
        // signature no longer in use.
        for service in PrivacyPane.allCases.map(\.tccService) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", service, identifier]
            do {
                try process.run()
                process.waitUntilExit()
                murmurLog(.info, Log.permissions, "permissions",
                          "tccutil reset \(service) -> exit \(process.terminationStatus)")
            } catch {
                murmurLog(.error, Log.permissions, "permissions",
                          "tccutil reset \(service) failed: \(error.localizedDescription)")
            }
        }
        relaunch()
    }

    /// Show Murmur.app selected in Finder.
    ///
    /// Needed more often than it should be: macOS frequently declines to auto-populate an
    /// ad-hoc signed app into the Accessibility and Input Monitoring lists, leaving the `+`
    /// button and a file picker as the only route. Revealing the bundle means the user can drag
    /// it straight in rather than hunting for it.
    public func revealAppInFinder() {
        let url = Bundle.main.bundleURL
        murmurLog(.info, Log.permissions, "permissions", "revealing \(url.path) in Finder")
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// The path a user has to point the file picker at.
    public var appPath: String {
        Bundle.main.bundleURL.path
    }

    public func openSettings(for permission: Permission) {
        openSettings(for: permission.pane)
    }

    public func openSettings(for pane: PrivacyPane) {
        murmurLog(.info, Log.permissions, "permissions", "opening settings pane for \(pane.rawValue)")
        SystemSettingsLink.open(pane)
    }

    // MARK: - Permission rows

    /// Carry out a permission row's button. "Take me there" only navigates: it never shows a
    /// prompt, so nothing can pop up over the pane the user was sent to.
    public func perform(_ action: PermissionAction, for pane: PrivacyPane) async {
        murmurLog(.info, Log.permissions, "permissions", "\(action.title) for \(pane.rawValue)")
        switch action {
        case .takeMeThere:
            openSettings(for: pane)
        case .askSystem:
            switch pane {
            case .microphone: await request(.microphone)
            case .accessibility: await request(.accessibility)
            case .inputMonitoring: await request(.inputMonitoring)
            case .screenRecording: requestScreenRecording()
            }
        case .quitAndReopen:
            relaunch()
        }
    }

    // MARK: - Polling

    /// Watch for changes while a permissions UI is on screen, so the user can flip a switch in
    /// System Settings and see Murmur notice without clicking "Recheck".
    ///
    /// Needed on top of the app-active and window-key rechecks: `AXIsProcessTrusted` and
    /// `IOHIDCheckAccess` change the moment the switch flips, while Murmur is still in the
    /// background behind System Settings, with no notification at all. Counted, so each
    /// `startPolling()` needs its own `stopPolling()`.
    public func startPolling(interval: TimeInterval = 1.0) {
        pollClients += 1
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    public func stopPolling() {
        pollClients = max(0, pollClients - 1)
        guard pollClients == 0 else { return }
        pollTimer?.invalidate()
        pollTimer = nil
    }

    var isPolling: Bool { pollTimer != nil }

    // MARK: - Relaunch

    /// Quit and start this copy of Murmur again. Used after Accessibility, Input Monitoring or
    /// Screen Recording are granted, because a live process keeps the access it started with.
    ///
    /// The new copy is started by a small helper that waits for this process to be gone, rather
    /// than alongside it: two copies with one bundle identifier briefly fight over the hotkey tap
    /// and the menu bar item, and only a fresh process gets the new grant anyway. If quitting is
    /// cancelled, the helper gives up after `relaunchWaitLimit` seconds instead of opening a
    /// second copy whenever Murmur does eventually quit.
    public func relaunch() {
        let url = Bundle.main.bundleURL
        let pid = ProcessInfo.processInfo.processIdentifier
        murmurLog(.info, Log.permissions, "permissions", "relaunching \(url.path) (pid \(pid))")

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = Self.relaunchArguments(pid: pid, appPath: url.path)
        do {
            try helper.run()
        } catch {
            murmurLog(.error, Log.permissions, "permissions",
                      "relaunch helper failed: \(error.localizedDescription); reopening alongside")
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in }
        }
        NSApplication.shared.terminate(nil)
    }

    nonisolated static let relaunchWaitLimit = 30

    /// `/bin/sh` arguments: wait while `pid` lives (0.2 s ticks, up to `relaunchWaitLimit`
    /// seconds), then open `appPath`.
    nonisolated static func relaunchArguments(pid: Int32, appPath: String) -> [String] {
        let script = """
            i=0
            while kill -0 "$1" 2>/dev/null; do
              i=$((i + 1))
              [ "$i" -ge "$3" ] && exit 1
              sleep 0.2
            done
            exec /usr/bin/open "$2"
            """
        return ["-c", script, "murmur-relaunch", String(pid), appPath, String(relaunchWaitLimit * 5)]
    }
}

extension PermissionsManager: PermissionStateProviding {
    public func condition(of pane: PrivacyPane) -> PermissionCondition {
        Self.condition(
            of: pane,
            microphone: microphoneAccess,
            accessibility: accessibility,
            inputMonitoring: inputMonitoring,
            screenRecording: screenRecordingGranted,
            screenRecordingNeedsRelaunch: screenRecordingNeedsRelaunch
        )
    }

    /// What macOS reports, mapped to a row's condition. Pure, for the tests.
    nonisolated static func condition(
        of pane: PrivacyPane,
        microphone: MicrophoneAccess,
        accessibility: Status,
        inputMonitoring: Status,
        screenRecording: Bool,
        screenRecordingNeedsRelaunch: Bool
    ) -> PermissionCondition {
        func from(_ status: Status) -> PermissionCondition {
            switch status {
            case .granted: return .allowed
            case .notDetermined: return .notAsked
            case .denied: return .notAllowed
            }
        }
        switch pane {
        case .microphone:
            switch microphone {
            case .granted: return .allowed
            case .notDetermined: return .notAsked
            case .denied: return .notAllowed
            case .restricted: return .restricted
            }
        case .accessibility:
            return from(accessibility)
        case .inputMonitoring:
            return from(inputMonitoring)
        case .screenRecording:
            if !screenRecording { return .notAllowed }
            return screenRecordingNeedsRelaunch ? .needsRestart : .allowed
        }
    }
}
