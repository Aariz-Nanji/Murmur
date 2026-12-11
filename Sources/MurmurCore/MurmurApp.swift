import AppKit
import MurmurKit
import SwiftUI

/// Murmur's entry point.
///
/// `LSUIElement` in Info.plist launches the process as an "accessory" app, so the only permanent
/// UI is the menu bar item. Murmur gains a Dock icon and a place in ⌘-Tab while any normal window
/// (onboarding, Library, Settings) is open, or always if "Show Murmur in the Dock" is on — see
/// `LibraryActivation`. The windows are opened on demand by `WindowPresenter`.
public struct MurmurApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = AppState.shared
    @State private var updater = AppUpdater.shared  // created here so Sparkle starts at launch
    @State private var icon = MenuBarIconDriver.shared

    public init() {}

    public var body: some Scene {
        MenuBarExtra {
            MenuBarView(state: state)
        } label: {
            // Icon 4 as a template image, so the menu bar tints it (see MenuBarIcon.swift). The
            // status item's spoken title is set by `MenuBarIconDriver`: SwiftUI titles it
            // "Murmur" whatever this label says.
            Image(nsImage: MenuBarIconArt.image(icon.frame))
                .accessibilityLabel(icon.frame.state.accessibilityLabel)
        }
        // A window, not a menu: the popover draws cards, stages and a timer (Design D).
        .menuBarExtraStyle(.window)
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

        #if DEBUG
        // Draws every menu-bar surface and state to PNGs and quits, starting nothing else.
        if DesignSnapshots.runIfAsked() { return }
        #endif

        // A second copy of Murmur beside the installed one, for checking the status item: no
        // hotkeys, meeting watcher, model, outbox or Keychain, since all of those are shared by
        // bundle id with the installed copy (a differently signed build reading the device key
        // raises a Keychain prompt, and two drains of one outbox race). Only the menu bar item.
        if ProcessInfo.processInfo.environment["MURMUR_DEBUG_MENUBAR_ONLY"] != nil {
            murmurLog(.info, Log.app, "app", "MURMUR_DEBUG_MENUBAR_ONLY: status item only")
            MenuBarIconDriver.shared.start(following: AppState.shared)
            return
        }

        AppState.shared.start()
        MenuBarIconDriver.shared.start(following: AppState.shared)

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

    /// Every Quit comes through here: the popover's, ⌘Q in any Murmur window, the Dock, an update
    /// install, a relaunch. While a class is recording it asks first, then stops and saves it
    /// before quitting, and gives up waiting after `QuitGuard.stopBound`, so a teardown that hangs
    /// can never make Murmur impossible to quit. Even then nothing that was captured is dropped:
    /// the recorder still owns its mixer, so `applicationWillTerminate` flushes and closes the
    /// file, and orphan adoption picks the class up at the next launch.
    ///
    /// **What the bound covers.** The two ways a stop is known to hang, both tested in
    /// `QuitDuringRecordingTests`: a stop that is suspended (the system-audio stream never
    /// answering), and a mixer queue stuck in a write. The deadline is a main-actor task, so it
    /// fires only while the main thread is free; `MeetingRecorder.stop` awaits its flush instead
    /// of blocking on the mixer's queue for that reason. It does not cover some other call
    /// blocking the main thread itself (`AVAudioEngine.stop`, say): nothing here force-exits.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let state = AppState.shared
        guard QuitGuard.needsConfirmation(isRecordingMeeting: state.isRecordingMeeting) else {
            return .terminateNow
        }
        guard QuitGuard.confirm() else { return .terminateCancel }
        Task { @MainActor in
            let stopped = await BoundedWait.run(timeout: QuitGuard.stopBound) {
                await state.stopMeetingRecording()
            }
            if !stopped {
                murmurLog(.error, Log.app, "app",
                          "recording did not stop within the quit bound; quitting, it is recovered at next launch")
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    public func applicationWillTerminate(_ notification: Notification) {
        murmurLog(.info, Log.app, "app", "terminating")
        AppState.shared.engine.shutdown()
        // Synchronous, and that is the whole reason it exists: this delegate method returns into
        // `exit`, so a `Task { await recorder.stop() }` started here is never run and the file is
        // abandoned mid-write. Closing it leaves a properly finalised CAF instead of one that is
        // merely recoverable, and waits at most `MeetingRecorder.terminationFlushBound` for the
        // mixer's queue, so a stalled disk cannot hold the quit. The class itself is picked up by orphan
        // adoption on the next launch — which has to work regardless, because `kill -9` calls
        // none of this.
        AppState.shared.meetingRecorder.closeFileForTermination()
    }

    /// Clicking the Dock or Launchpad icon with nothing on screen brings a minimised window back,
    /// or opens the Library (onboarding, if it is unfinished) when there is none, rather than
    /// doing nothing. Reachable with no window at all when "Show Murmur in the Dock" is on.
    ///
    /// `hasVisibleWindows` does not count a minimised window, and since the Library gives Murmur a
    /// Dock icon, "minimise it, click the Dock to get it back" is the ordinary way to reach this —
    /// which used to draw onboarding on top of the Library. The decision is
    /// `LibraryActivation.windowToReopen`, where both test runners reach it.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let window = LibraryActivation.windowToReopen(
            hasVisibleWindows: hasVisibleWindows, minimised: WindowPresenter.minimisedWindows(),
            hasCompletedOnboarding: AppState.shared.settings.hasCompletedOnboarding
        ) {
            WindowPresenter.presenter(for: window).show()
        }
        return true
    }
}

/// Asking before a Quit ends a class that is recording.
@MainActor
enum QuitGuard {
    /// How long a quit waits for the recording to stop and save before quitting anyway.
    static let stopBound: Duration = .seconds(8)

    static func needsConfirmation(isRecordingMeeting: Bool) -> Bool { isRecordingMeeting }

    /// "Keep Recording" is the default, so a stray Return never ends a class.
    static func confirm() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "A class is recording"
        alert.informativeText = "Quitting stops the recording and saves what has been recorded so far."
        alert.addButton(withTitle: "Keep Recording")
        alert.addButton(withTitle: "Stop and Quit")
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// Runs `operation`, waiting for it at most `timeout`. True if it finished in time. The operation
/// is left running if it does not; the caller only stops waiting for it.
///
/// Both tasks are on the main actor, so the timeout is only as good as the operation's manners:
/// one that blocks the main thread instead of suspending takes the timeout down with it.
@MainActor
enum BoundedWait {
    static func run(timeout: Duration, _ operation: @escaping @MainActor () async -> Void) async -> Bool {
        let once = Once()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            Task { @MainActor in
                await operation()
                once.finish(true)
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                once.finish(false)
            }
        }
    }

    @MainActor
    private final class Once {
        var continuation: CheckedContinuation<Bool, Never>?
        func finish(_ value: Bool) {
            continuation?.resume(returning: value)
            continuation = nil
        }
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
