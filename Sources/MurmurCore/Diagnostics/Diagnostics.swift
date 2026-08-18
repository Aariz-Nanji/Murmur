import AVFoundation
import AppKit
import Foundation
import MurmurKit
import Security

/// Produces the copyable block behind Settings → "Run Diagnostics" (FR-8).
///
/// The point is to make a GitHub issue answerable in one round trip: architecture, OS version,
/// all three permissions, whether the model is present, which microphone is selected, and
/// whether the event tap is actually alive. Nearly every "it doesn't work" report is explained
/// by one line of this.
@MainActor
public enum Diagnostics {

    public static func report(for engine: DictationEngine, settings: AppSettings = .shared) -> String {
        var lines: [String] = []

        lines.append("Murmur diagnostics")
        lines.append("==================")
        lines.append("Version:          \(Bundle.main.shortVersion) (build \(Bundle.main.buildVersion))")
        lines.append("Bundle ID:        \(Bundle.main.bundleIdentifier ?? "unknown")")
        lines.append("macOS:            \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("Architecture:     \(architecture)")
        lines.append("Apple Silicon:    \(AppState.isAppleSilicon ? "yes" : "no — unsupported")")
        lines.append("Signed:           \(signingSummary)")
        lines.append("")

        lines.append("Permissions")
        lines.append("-----------")
        for permission in PermissionsManager.Permission.allCases {
            let status = engine.permissions.status(for: permission)
            lines.append("\(permission.title.padding(toLength: 18, withPad: " ", startingAt: 0))\(describe(status))")
        }
        lines.append("")

        lines.append("Input")
        lines.append("-----")
        lines.append("Hotkey:           \(settings.hotkey.displayName)")
        lines.append("Event tap:        \(describeTap(engine.hotkeys))")
        lines.append("Hold to talk:     \(settings.holdEnabled ? "on" : "off")")
        lines.append("Double-tap toggle:\(settings.toggleEnabled ? " on" : " off")")
        lines.append("")

        lines.append("Audio")
        lines.append("-----")
        lines.append("Input device:     \(inputDeviceName)")
        lines.append("Recording:        \(engine.recorder.isRecording ? "yes" : "no")")
        lines.append("")

        lines.append("Model")
        lines.append("-----")
        lines.append("Engine:           \(engine.models.engine.displayName)")
        lines.append("State:            \(engine.models.state.summary)")
        lines.append("On disk:          \(engine.models.diskUsageDescription)")
        lines.append("Location:         \(AppPaths.models.path)")
        lines.append("")

        lines.append("Output")
        lines.append("------")
        lines.append("Insertion:        \(settings.insertionStrategy.displayName)")
        lines.append("Restore delay:    \(Int(settings.pasteboardRestoreDelay * 1000)) ms")
        if let latency = engine.lastLatencyMilliseconds {
            lines.append(String(format: "Last latency:     %.0f ms (target ≤ 800 ms)", latency))
        }
        if let result = engine.lastResult {
            lines.append(String(format: "Last inference:   %.0f ms (%.0f× real time)",
                                result.processingTime * 1000, result.realTimeFactor))
        }
        lines.append("")
        lines.append("Log file:         \(LogFile.shared.currentFileURL().path)")

        return lines.joined(separator: "\n")
    }

    // MARK: - Pieces

    private static func describe(_ status: PermissionsManager.Status) -> String {
        switch status {
        case .granted: return "granted"
        case .denied: return "DENIED — dictation will not work"
        case .notDetermined: return "not yet requested"
        }
    }

    private static func describeTap(_ manager: HotkeyManager) -> String {
        switch manager.tapState {
        case .notStarted: return "not started"
        case .running: return manager.isTapAlive ? "running" : "created but DISABLED"
        case .failed(let message): return "FAILED — \(message)"
        }
    }

    private static var architecture: String {
        var info = utsname()
        uname(&info)
        let machine = withUnsafePointer(to: &info.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return machine
    }

    private static var inputDeviceName: String {
        // `AVCaptureDevice` reports the device macOS will actually hand to the audio engine.
        if let device = AVCaptureDevice.default(for: .audio) {
            return device.localizedName
        }
        return "none found"
    }

    private static var signingSummary: String {
        // Ad-hoc signed builds have no team identifier. Worth showing, because a change of
        // signature is what silently resets TCC grants (§6).
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess,
              let code else { return "unknown" }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let dictionary = information as? [String: Any] else { return "unsigned" }
        if let identifier = dictionary["identifier"] as? String {
            let team = dictionary["teamid"] as? String
            return team.map { "\(identifier) (team \($0))" } ?? "\(identifier) (ad-hoc)"
        }
        return "unsigned"
    }
}

extension Bundle {
    var buildVersion: String {
        (object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
    }
}
