import AppKit
import MurmurKit
import SwiftUI

/// Murmur's entry point.
///
/// There is no main window and no dock icon: `LSUIElement` in Info.plist makes the process an
/// "accessory" app, so the only permanent UI is the menu bar item. The Settings and Onboarding
/// scenes are opened on demand.
public struct MurmurApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = AppState.shared
    @State private var updater = AppUpdater.shared  // created here so Sparkle starts at launch

    public init() {}

    public var body: some Scene {
        MenuBarExtra {
            MenuBarView(state: state)
        } label: {
            Image(systemName: state.engine.state.menuBarSymbol)
                .accessibilityLabel("Murmur")
        }
        // In the app's File menu while the Library has given Murmur one. Opens the same export
        // sheet as Settings → Drive, on the Library window.
        .commands {
            CommandGroup(after: .appInfo) { CheckForUpdatesButton(updater: updater) }
            CommandGroup(after: .importExport) {
                Button(DriveExportText.exportAllMenuCommand) {
                    DriveSettingsModel.shared.librarySheet = .exportAll
                    WindowPresenter.library.show()
                }
            }
        }

        // No `Settings` scene: an accessory app can't reliably open one. Settings is a plain
        // NSWindow, opened by WindowPresenter, same as onboarding.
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

        murmurLog(.info, Log.app, "app",
                  "Murmur \(Bundle.main.shortVersion) launched on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")

        // Before anything can open a window and give Murmur a Dock tile. Default needs nothing:
        // the bundle's icon is already the one shown.
        let appIcon = AppState.shared.settings.appIcon
        if !appIcon.isDefault { AppIconDock.apply(appIcon) }

        AppState.shared.start()

        // Exports advance only while Murmur is open, so one left going at quit carries on now
        // rather than when the Drive tab or the Library next opens.
        Task { await DriveSettingsModel.shared.resumeActiveExports() }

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
        // Synchronous, and that is the whole reason it exists: this delegate method returns into
        // `exit`, so a `Task { await recorder.stop() }` started here is never run and the file is
        // abandoned mid-write. Closing it costs one `queue.sync` and leaves a properly finalised
        // CAF instead of one that is merely recoverable. The class itself is picked up by orphan
        // adoption on the next launch — which has to work regardless, because `kill -9` calls
        // none of this.
        AppState.shared.meetingRecorder.closeFileForTermination()
    }

    /// Clicking the Dock or Launchpad icon with nothing on screen brings a minimised window back,
    /// or surfaces onboarding when there is none, rather than doing nothing.
    ///
    /// `hasVisibleWindows` does not count a minimised window, and since the Library gives Murmur a
    /// Dock icon, "minimise it, click the Dock to get it back" is the ordinary way to reach this —
    /// which used to draw onboarding on top of the Library. The decision is
    /// `LibraryActivation.windowToReopen`, where both test runners reach it.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let window = LibraryActivation.windowToReopen(
            hasVisibleWindows: hasVisibleWindows, minimised: WindowPresenter.minimisedWindows()
        ) {
            WindowPresenter.presenter(for: window).show()
        }
        return true
    }
}

/// Backwards-compatible shim for the onboarding window.
@MainActor
public enum OnboardingPresenter {
    public static func show() { WindowPresenter.onboarding.show() }
    public static func close() { WindowPresenter.onboarding.close() }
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
