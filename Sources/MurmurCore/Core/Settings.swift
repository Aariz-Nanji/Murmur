import Foundation
import MurmurKit
import Observation
import ServiceManagement

/// Everything the user can change, persisted in `UserDefaults` (FR-7).
///
/// One observable object rather than `@AppStorage` scattered through the views, so that
/// non-UI code (the engine, the hotkey manager) can read settings without pretending to be
/// a SwiftUI view, and so defaults live in exactly one place.
@MainActor
@Observable
public final class AppSettings {
    public static let shared = AppSettings()

    private let defaults: UserDefaults

    private enum Key {
        static let hotkey = "hotkey"
        static let holdEnabled = "holdToTalkEnabled"
        static let toggleEnabled = "toggleModeEnabled"
        static let minRecordingDuration = "minRecordingDuration"
        static let maxRecordingDuration = "maxRecordingDuration"
        static let playSounds = "playSounds"
        static let hudPosition = "hudPosition"
        static let engine = "transcriptionEngine"
        static let insertionStrategy = "insertionStrategy"
        static let pasteboardRestoreDelay = "pasteboardRestoreDelay"
        static let verboseLogging = "verboseLogging"
        static let requireSameTarget = "requireSameTarget"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let showInDock = "showInDock"
        static let appIcon = "appIcon"
        static let enrolledDeviceName = "enrolledDeviceName"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.holdEnabled: true,
            Key.toggleEnabled: true,
            Key.minRecordingDuration: 0.3,
            Key.maxRecordingDuration: 300.0,
            Key.playSounds: false,
            Key.hudPosition: HUDPosition.bottomCenter.rawValue,
            Key.engine: TranscriptionEngine.parakeet.rawValue,
            Key.insertionStrategy: InjectionStrategy.clipboard.rawValue,
            Key.pasteboardRestoreDelay: 0.15,
            Key.verboseLogging: false,
            Key.requireSameTarget: false,
            Key.hasCompletedOnboarding: false,
            Key.showInDock: false,
        ])
        LogFile.shared.verbose = defaults.bool(forKey: Key.verboseLogging)
    }

    // MARK: - Dictation

    public var hotkey: HotkeyConfig {
        get {
            guard let data = defaults.data(forKey: Key.hotkey),
                  let decoded = try? JSONDecoder().decode(HotkeyConfig.self, from: data)
            else { return .default }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Key.hotkey)
            }
        }
    }

    /// Hold the key to talk. Turning this off leaves double-tap toggle as the only trigger.
    public var holdEnabled: Bool {
        get { defaults.bool(forKey: Key.holdEnabled) }
        set { defaults.set(newValue, forKey: Key.holdEnabled) }
    }

    /// Double-tap to start a hands-free session.
    public var toggleEnabled: Bool {
        get { defaults.bool(forKey: Key.toggleEnabled) }
        set { defaults.set(newValue, forKey: Key.toggleEnabled) }
    }

    /// Recordings shorter than this are thrown away as accidental taps (§3.1).
    public var minRecordingDuration: TimeInterval {
        get { defaults.double(forKey: Key.minRecordingDuration) }
        set { defaults.set(newValue, forKey: Key.minRecordingDuration) }
    }

    /// Recordings hit this ceiling, auto-stop, and transcribe what was captured (§3.1).
    public var maxRecordingDuration: TimeInterval {
        get { defaults.double(forKey: Key.maxRecordingDuration) }
        set { defaults.set(newValue, forKey: Key.maxRecordingDuration) }
    }

    // MARK: - General

    public var playSounds: Bool {
        get { defaults.bool(forKey: Key.playSounds) }
        set { defaults.set(newValue, forKey: Key.playSounds) }
    }

    /// Show a Dock icon and appear in the ⌘-Tab switcher.
    ///
    /// Off by default: Murmur is designed to be invisible until you talk to it (goal G4), and
    /// a dictation tool you never click doesn't earn a Dock tile. But "invisible" also means
    /// "hard to find when you *do* want it", so this is a switch rather than a decree.
    public var showInDock: Bool {
        get { defaults.bool(forKey: Key.showInDock) }
        set { defaults.set(newValue, forKey: Key.showInDock) }
    }

    /// The Dock icon while Murmur runs (Settings › General › App icon).
    ///
    /// Stored as `AppIconVariant.rawValue`. Nothing stored, or a value this build does not know,
    /// reads as the default, so a domain written by an older or newer build never fails to load.
    /// Applied by `AppIconDock`; the bundle's own icon is never touched.
    public var appIcon: AppIconVariant {
        get { defaults.string(forKey: Key.appIcon).flatMap(AppIconVariant.init(rawValue:)) ?? .default }
        set {
            if newValue.isDefault {
                defaults.removeObject(forKey: Key.appIcon)
            } else {
                defaults.set(newValue.rawValue, forKey: Key.appIcon)
            }
        }
    }

    public var hudPosition: HUDPosition {
        get { HUDPosition(rawValue: defaults.string(forKey: Key.hudPosition) ?? "") ?? .bottomCenter }
        set { defaults.set(newValue.rawValue, forKey: Key.hudPosition) }
    }

    /// Start Murmur when the user logs in.
    ///
    /// `SMAppService` is the modern replacement for login items; the toggle writes straight
    /// through to the system, so the getter reads the system's opinion rather than our own.
    public var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                murmurLog(.info, Log.app, "app", "launch at login: \(newValue)")
            } catch {
                murmurLog(.error, Log.app, "app", "launch at login failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Model

    public var engine: TranscriptionEngine {
        get { TranscriptionEngine(rawValue: defaults.string(forKey: Key.engine) ?? "") ?? .parakeet }
        set { defaults.set(newValue.rawValue, forKey: Key.engine) }
    }

    // MARK: - Advanced

    public var insertionStrategy: InjectionStrategy {
        get { InjectionStrategy(rawValue: defaults.string(forKey: Key.insertionStrategy) ?? "") ?? .clipboard }
        set { defaults.set(newValue.rawValue, forKey: Key.insertionStrategy) }
    }

    public var pasteboardRestoreDelay: TimeInterval {
        get { defaults.double(forKey: Key.pasteboardRestoreDelay) }
        set { defaults.set(newValue, forKey: Key.pasteboardRestoreDelay) }
    }

    public var verboseLogging: Bool {
        get { defaults.bool(forKey: Key.verboseLogging) }
        set {
            defaults.set(newValue, forKey: Key.verboseLogging)
            LogFile.shared.verbose = newValue
        }
    }

    /// Refuse to insert if the user switched apps while Murmur was transcribing (FR-4).
    public var requireSameTarget: Bool {
        get { defaults.bool(forKey: Key.requireSameTarget) }
        set { defaults.set(newValue, forKey: Key.requireSameTarget) }
    }

    // MARK: - Onboarding

    public var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: Key.hasCompletedOnboarding) }
        set { defaults.set(newValue, forKey: Key.hasCompletedOnboarding) }
    }

    /// The device name submitted when this Mac connected to Murmur (`Settings › Sync & Drive`).
    /// Nil for older enrolments or when disconnected; callers fall back to the system name.
    public var enrolledDeviceName: String? {
        get {
            guard let stored = defaults.string(forKey: Key.enrolledDeviceName)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !stored.isEmpty
            else { return nil }
            return stored
        }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty {
                defaults.set(trimmed, forKey: Key.enrolledDeviceName)
            } else {
                defaults.removeObject(forKey: Key.enrolledDeviceName)
            }
        }
    }

    /// The timing rules the hotkey state machine should use, derived from the settings above.
    public var hotkeyStateMachineConfiguration: HotkeyStateMachine.Configuration {
        HotkeyStateMachine.Configuration(
            holdThreshold: 0.4,
            doubleTapWindow: toggleEnabled ? 0.4 : 0,
            maxRecordingDuration: maxRecordingDuration
        )
    }
}

/// Where the recording HUD sits (FR-7, General).
public enum HUDPosition: String, CaseIterable, Identifiable, Sendable {
    case bottomCenter
    case topCenter
    case topRight
    case bottomRight

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bottomCenter: return "Bottom center"
        case .topCenter: return "Top center"
        case .topRight: return "Top right"
        case .bottomRight: return "Bottom right"
        }
    }
}
