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

        /// Deep link into the exact System Settings pane. These URLs are stable across
        /// macOS 13–26 even though the Settings app was rewritten in between.
        public var settingsURL: URL? {
            switch self {
            case .microphone:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
            case .accessibility:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            case .inputMonitoring:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
            }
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

    /// Set once we observe a permission flip from denied → granted while running, meaning the
    /// event tap probably needs to be rebuilt or the app relaunched.
    public private(set) var needsRelaunch = false

    private var pollTimer: Timer?
    private var lastAccessibility: Status = .notDetermined
    private var lastInputMonitoring: Status = .notDetermined
    private var lastScreenRecording = false

    public init() {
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
        microphone = Self.microphoneStatus()
        accessibility = AXIsProcessTrusted() ? .granted : .denied
        inputMonitoring = Self.inputMonitoringStatus()
        // Preflight only — the request variant below shows a prompt, and `refresh()` runs on a
        // timer while the permissions UI is open, so checking must stay side-effect free.
        screenRecordingGranted = CGPreflightScreenCaptureAccess()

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
    private static func microphoneStatus() -> Status {
        switch MicrophoneAuthorization.current() {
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
                openSettings(for: .microphone)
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
                openSettings(for: .accessibility)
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
                        openSettings(for: .inputMonitoring)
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

    /// The same deep-link form as `Permission.settingsURL`, kept beside its sibling flag rather
    /// than in that enum for the reason `screenRecordingGranted` explains.
    public func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        murmurLog(.info, Log.permissions, "permissions", "opening settings pane for screenRecording")
        NSWorkspace.shared.open(url)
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
        for service in ["Microphone", "Accessibility", "ListenEvent", "ScreenCapture"] {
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
        guard let url = permission.settingsURL else { return }
        murmurLog(.info, Log.permissions, "permissions", "opening settings pane for \(permission.rawValue)")
        NSWorkspace.shared.open(url)
    }

    // MARK: - Polling

    /// Watch for changes while a permissions UI is on screen, so the user can flip a switch in
    /// System Settings and see Murmur notice without clicking "Recheck".
    public func startPolling(interval: TimeInterval = 1.0) {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    public func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // MARK: - Relaunch

    /// Relaunch the app in place. Used after Accessibility / Input Monitoring are granted,
    /// because a live process keeps the access level it had when its event tap was created.
    public func relaunch() {
        let url = Bundle.main.bundleURL
        murmurLog(.info, Log.permissions, "permissions", "relaunching \(url.path)")

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            Task { @MainActor in
                NSApplication.shared.terminate(nil)
            }
        }
    }
}
