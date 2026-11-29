import AVFoundation
import AppKit
import Foundation
import MurmurKit

/// What macOS says about Murmur and the microphone, with the four answers kept apart.
///
/// `PermissionsManager.Status` folds `.restricted` into `.denied`, which is right for the engine
/// (either way it cannot record) and wrong for onboarding: a denied microphone is one switch in
/// System Settings away, a restricted one is not the user's to change. They need different words
/// and different buttons, so onboarding reads its own four-way answer.
public enum MicrophoneAccess: String, Equatable, Sendable, CaseIterable {
    /// Never asked. Asking shows the system prompt — once.
    case notDetermined
    case granted
    /// The user said no, or turned it off later. Only System Settings can change it now, and
    /// macOS will not show the prompt again however often the app asks.
    case denied
    /// Screen Time or a device-management profile decides. The switch in System Settings is
    /// greyed out for the user.
    case restricted
}

/// The one place onboarding learns about, and asks for, the microphone.
///
/// A protocol so the flow's four branches are testable without TCC: tests and the debug launch
/// flag substitute a fixed answer, and nothing in a test can show a real system prompt.
@MainActor
public protocol MicrophonePermissionProviding: AnyObject {
    /// Read now. Cheap and side-effect free; called whenever Murmur becomes active again.
    var current: MicrophoneAccess { get }

    /// Show the system prompt. Only ever called while `current == .notDetermined` — the flow
    /// guarantees that, so a denied user is never re-prompted.
    func requestAccess() async -> MicrophoneAccess

    /// Open System Settings › Privacy & Security › Microphone.
    func openSystemSettings()
}

/// The deep link for the Microphone pane. Stable across macOS 13–26.
public enum MicrophoneSettingsLink {
    public static let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
}

/// The one read of "may Murmur use the microphone right now?", for every part of the app.
///
/// macOS has two APIs for this and, measured on macOS 27 (2026-11-28), **each goes stale in a
/// different direction** inside a running process:
///
/// - `AVCaptureDevice.authorizationStatus(for: .audio)` follows this process's own prompt
///   (notDetermined → granted or denied) but **does not see a change made in System Settings**:
///   denied in the prompt, turned on in Settings, and it still answers `.denied` until relaunch.
///   That is what kept onboarding on "The microphone is off" after the user had turned it on.
/// - `AVAudioApplication.shared.recordPermission` does see the System Settings change (it read
///   `granted` the moment the switch was flipped) but **not this process's own prompt answer**:
///   it was still `undetermined` after "Don't Allow".
///
/// So a definite answer from `AVAudioApplication` wins, and while it says undetermined the
/// capture status decides. Restricted exists only on the capture side and is kept.
public enum MicrophoneAuthorization {

    @MainActor
    public static func current() -> MicrophoneAccess {
        let capture = SystemMicrophonePermission.map(AVCaptureDevice.authorizationStatus(for: .audio))
        let record: MicrophoneAccess
        switch AVAudioApplication.shared.recordPermission {
        case .granted: record = .granted
        case .denied: record = .denied
        default: record = .notDetermined
        }
        return combine(capture: capture, record: record)
    }

    /// The rule above, pure, for the tests.
    nonisolated static func combine(capture: MicrophoneAccess, record: MicrophoneAccess) -> MicrophoneAccess {
        switch record {
        case .granted: return .granted
        case .denied, .restricted: return capture == .restricted ? .restricted : .denied
        case .notDetermined: return capture
        }
    }
}

/// The real answer, from AVFoundation.
@MainActor
public final class SystemMicrophonePermission: MicrophonePermissionProviding {
    public init() {}

    public var current: MicrophoneAccess {
        MicrophoneAuthorization.current()
    }

    public func requestAccess() async -> MicrophoneAccess {
        // The async form resumes on the caller's actor, which is the main actor here, so the
        // answer lands back in the flow on the main thread.
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        let result = Self.resolve(granted: granted, status: current)
        murmurLog(.info, Log.permissions, "onboarding",
                  "microphone prompt answered -> \(result.rawValue) (callback \(granted))")
        return result
    }

    /// The prompt's own answer wins over a status read that has not caught up with it.
    ///
    /// The completion's `true` is the user's click; the status is a cached read (see
    /// `MicrophoneAuthorization`) that must not be allowed to leave the step offering the prompt
    /// again after a "yes". A `false` is taken from the status, which tells a "Don't Allow"
    /// (`.denied`) apart from a restriction (`.restricted`).
    nonisolated static func resolve(granted: Bool, status: MicrophoneAccess) -> MicrophoneAccess {
        granted ? .granted : status
    }

    public func openSystemSettings() {
        murmurLog(.info, Log.permissions, "onboarding", "opening System Settings › Microphone")
        NSWorkspace.shared.open(MicrophoneSettingsLink.url)
    }

    nonisolated static func map(_ status: AVAuthorizationStatus) -> MicrophoneAccess {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }
}

/// A fixed answer, for previews and the debug launch flag (`MURMUR_DEBUG_MICROPHONE`).
///
/// `requestAccess()` moves a not-determined stub to whatever `answer` says, so the whole
/// prompt path can be walked on screen without touching TCC. Opening Settings is recorded, not
/// performed.
@MainActor
public final class StubMicrophonePermission: MicrophonePermissionProviding {
    public var current: MicrophoneAccess
    public var answer: MicrophoneAccess
    public private(set) var requestCount = 0
    public private(set) var openSettingsCount = 0

    public init(_ current: MicrophoneAccess, answer: MicrophoneAccess = .granted) {
        self.current = current
        self.answer = answer
    }

    public func requestAccess() async -> MicrophoneAccess {
        requestCount += 1
        if current == .notDetermined { current = answer }
        return current
    }

    public func openSystemSettings() {
        openSettingsCount += 1
    }
}

enum MicrophonePermissions {
    /// What the running app should use: the system, or — in a debug build only — the state named
    /// by `MURMUR_DEBUG_MICROPHONE` (`notDetermined`, `granted`, `denied`, `restricted`), so the
    /// denied and restricted screens can be looked at without changing privacy settings.
    @MainActor
    static func forLaunch(environment: [String: String] = ProcessInfo.processInfo.environment)
        -> any MicrophonePermissionProviding
    {
        #if DEBUG
        if let raw = environment["MURMUR_DEBUG_MICROPHONE"], let forced = MicrophoneAccess(rawValue: raw) {
            murmurLog(.info, Log.permissions, "onboarding", "debug: microphone forced to \(raw)")
            return StubMicrophonePermission(forced, answer: .denied)
        }
        #endif
        return SystemMicrophonePermission()
    }
}
