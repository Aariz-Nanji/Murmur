import AppKit
import SwiftUI

/// Murmur's entry point.
///
/// There is no main window and no dock icon: `LSUIElement` in Info.plist makes the process an
/// "accessory" app, so the only permanent UI is the menu bar item. The Settings and Onboarding
/// scenes are opened on demand.
public struct MurmurApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = AppState.shared

    public init() {}

    public var body: some Scene {
        MenuBarExtra {
            MenuBarView(state: state)
        } label: {
            Image(systemName: state.engine.state.menuBarSymbol)
                .accessibilityLabel("Murmur")
        }

        Settings {
            SettingsView(state: state)
        }
    }
}

/// AppKit lifecycle hooks that SwiftUI's `App` protocol doesn't expose.
///
/// `@MainActor` because `NSApplicationDelegate` is a main-actor protocol: without it, Swift 6
/// rejects the conformance rather than silently letting these run off the main thread.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {

    public func applicationDidFinishLaunching(_ notification: Notification) {
        guard AppState.isAppleSilicon else {
            AppState.showUnsupportedHardwareAlert()
            return
        }

        // Accessory: menu bar item, no Dock tile, never becomes the "active app" in the way a
        // normal app does. `LSUIElement` already does this; setting it explicitly also covers
        // the case where the binary is run outside a bundle during development.
        NSApp.setActivationPolicy(.accessory)

        murmurLog(.info, Log.app, "app",
                  "Murmur \(Bundle.main.shortVersion) launched on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")

        AppState.shared.start()

        if AppState.shared.isShowingOnboarding {
            OnboardingPresenter.show()
        }

        if ProcessInfo.processInfo.environment["MURMUR_SELFTEST_CLICK"] != nil {
            SelfTest.clickOnboardingButtons()
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        murmurLog(.info, Log.app, "app", "terminating")
        AppState.shared.engine.shutdown()
    }

    /// Menu bar apps have no windows to reopen, so clicking the icon in Launchpad should
    /// surface onboarding rather than doing nothing.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            OnboardingPresenter.show()
        }
        return true
    }
}

/// Owns the onboarding window.
///
/// Deliberately an `NSWindow` we create ourselves rather than a SwiftUI `Window` scene: an
/// accessory app (`LSUIElement`) has no reliable way to ask SwiftUI to open a scene from
/// AppKit code, and a menu bar app needs to open this window from a menu item, at first
/// launch, and when the user re-opens the app from Finder. Owning the window makes all three
/// paths the same one line.
@MainActor
public final class OnboardingPresenter {
    public static let shared = OnboardingPresenter()
    private var window: NSWindow?

    public static func show() { shared.present() }

    public func present() {
        AppState.shared.isShowingOnboarding = true

        if let window {
            // An accessory app must activate itself, or the window opens behind everything.
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 560),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to Murmur"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(
            rootView: OnboardingView(state: AppState.shared)
                .frame(width: 620, height: 560)
        )
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    public func close() {
        window?.close()
        AppState.shared.isShowingOnboarding = false
    }
}

extension Bundle {
    var shortVersion: String {
        (object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
    }
}

extension DictationEngine.State {
    /// The menu bar glyph for each state (FR-6).
    var menuBarSymbol: String {
        switch self {
        case .idle: return "mic"
        case .recording: return "mic.fill"
        case .transcribing, .inserting: return "waveform"
        case .empty: return "mic.slash"
        case .error: return "exclamationmark.triangle"
        }
    }

    var summary: String {
        switch self {
        case .idle: return "Ready"
        case .recording(let isToggle): return isToggle ? "Recording (hands-free)" : "Recording"
        case .transcribing: return "Transcribing…"
        case .inserting: return "Inserting text…"
        case .empty: return "Didn't catch that"
        case .error(let message): return message
        }
    }
}
