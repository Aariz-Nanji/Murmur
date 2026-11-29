import AppKit
import Foundation
import MurmurKit

/// The four privacy permissions Murmur can send someone to System Settings for, and nothing else.
///
/// Murmur does not use process taps (CATap) or Automation, so neither has a pane here.
public enum PrivacyPane: String, CaseIterable, Identifiable, Sendable {
    case microphone
    case accessibility
    case inputMonitoring
    /// ScreenCaptureKit, which is how Murmur hears the other side of a class.
    case screenRecording

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .microphone: return "Microphone"
        case .accessibility: return "Accessibility"
        case .inputMonitoring: return "Input Monitoring"
        case .screenRecording: return "Screen Recording"
        }
    }

    /// One line on what Murmur does with it. Short enough for a Settings row.
    public var why: String {
        switch self {
        case .microphone: return "To hear you while you dictate, and your voice in a class recording."
        case .accessibility: return "To type the transcribed text into the app you're using."
        case .inputMonitoring: return "To notice your dictation key in any app."
        case .screenRecording: return "To record a class: the lecturer's voice comes out of your speakers."
        }
    }

    /// What System Settings calls the pane, for instructions that name it.
    ///
    /// macOS 15 renamed Screen Recording to "Screen & System Audio Recording", and macOS 27 shows
    /// the Accessibility list under "Device Control and Data Access" (seen on 27.0 when opening
    /// `Privacy_Accessibility`).
    public func systemSettingsName(
        on os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> String {
        switch self {
        case .accessibility where os.majorVersion >= 27: return "Device Control and Data Access"
        case .screenRecording where os.majorVersion >= 15: return "Screen & System Audio Recording"
        default: return title
        }
    }

    /// The anchor System Settings understands. The same string in both URL forms.
    public var anchor: String {
        switch self {
        case .microphone: return "Privacy_Microphone"
        case .accessibility: return "Privacy_Accessibility"
        case .inputMonitoring: return "Privacy_ListenEvent"
        case .screenRecording: return "Privacy_ScreenCapture"
        }
    }

    /// tccutil's service name, for `resetAllAndRelaunch` and anyone testing by hand.
    public var tccService: String {
        switch self {
        case .microphone: return "Microphone"
        case .accessibility: return "Accessibility"
        case .inputMonitoring: return "ListenEvent"
        case .screenRecording: return "ScreenCapture"
        }
    }
}

/// Every System Settings deep link Murmur opens, in one place.
///
/// There are two URL forms. The old one, `com.apple.preference.security?Privacy_…`, names the
/// System Preferences pane that macOS 13 replaced; the new one,
/// `com.apple.settings.PrivacySecurity.extension?Privacy_…`, names the System Settings extension
/// that replaced it. macOS 13 and later accept both.
///
/// Measured on macOS 27.0 (26A425), 2026-11-28, by opening each URL and reading System Settings'
/// window title through System Events: both forms land on the same pane for all four anchors
/// (Microphone; "Device Control and Data Access", which is what macOS 27 calls the Accessibility
/// list; Input Monitoring; "Screen & System Audio Recording"). The old form goes first because it
/// is the one every macOS from 10.14 to 27 is known to accept, so it is the safer bet on the
/// versions between 14.0 (`LSMinimumSystemVersion`) and 27 that were not measured; the new form is
/// the fallback. An unknown anchor lands on Privacy & Security itself rather than failing, so the
/// root links below only matter if the URL scheme itself is refused.
///
/// Note for anyone checking by hand: when System Settings already shows a privacy pane, opening
/// the bare root URL leaves it where it is, and a sheet left open in System Settings (such as
/// "Quit & Reopen") stops every deep link from navigating until it is dismissed.
public enum SystemSettingsLink {

    static let legacyHost = "com.apple.preference.security"
    static let extensionHost = "com.apple.settings.PrivacySecurity.extension"

    /// The URLs to try for `pane`, best first, ending with Privacy & Security itself. `nil` asks
    /// for Privacy & Security only.
    public static func candidates(
        for pane: PrivacyPane?,
        on os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> [URL] {
        // The System Settings extension identifier exists from macOS 13 (Ventura).
        let hosts = os.majorVersion >= 13 ? [legacyHost, extensionHost] : [legacyHost]
        var strings: [String] = []
        if let pane {
            strings += hosts.map { "x-apple.systempreferences:\($0)?\(pane.anchor)" }
        }
        strings += hosts.map { "x-apple.systempreferences:\($0)" }
        return strings.compactMap(URL.init(string:))
    }

    /// The URL tried first for `pane`.
    public static func url(
        for pane: PrivacyPane,
        on os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> URL {
        candidates(for: pane, on: os)[0]
    }

    /// Open `pane`, falling back through `candidates` while the opener refuses. Returns the URL
    /// that opened, or `nil` if none did. Logs only when it really opens something, so tests with
    /// a stand-in opener leave the app's log alone.
    @MainActor
    @discardableResult
    public static func open(
        _ pane: PrivacyPane?,
        on os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        opener: ((URL) -> Bool)? = nil
    ) -> URL? {
        let open = opener ?? { NSWorkspace.shared.open($0) }
        for url in candidates(for: pane, on: os) {
            if open(url) {
                if opener == nil {
                    murmurLog(.info, Log.permissions, "permissions",
                              "opened System Settings for \(pane?.rawValue ?? "privacy") at \(url.absoluteString)")
                }
                return url
            }
            if opener == nil {
                murmurLog(.error, Log.permissions, "permissions", "System Settings refused \(url.absoluteString)")
            }
        }
        return nil
    }
}
