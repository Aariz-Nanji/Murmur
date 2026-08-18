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

    private init() {
        engine = DictationEngine(settings: AppSettings.shared)
    }

    public func start() {
        applyActivationPolicy()
        engine.start()
        if !settings.hasCompletedOnboarding || !engine.permissions.allGranted {
            isShowingOnboarding = true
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
