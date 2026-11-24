#if DEBUG
import AppKit
import MurmurKit

/// Debug-build-only checks of the onboarding window, run from inside the app so they need no
/// Screen Recording or Accessibility permission for whatever launched it.
///
/// - `MURMUR_DEBUG_SNAPSHOT_DIR=/path` writes a PNG of the window (drawn by the app itself, via
///   `cacheDisplay`) — of every step, or with `MURMUR_DEBUG_SNAPSHOT_STEPS=current` of the step it
///   opened on. `MURMUR_DEBUG_SNAPSHOT_PREFIX` prefixes the file names.
/// - `MURMUR_DEBUG_KEYBOARD_SELFTEST=walk` sends real key events (Tab, Space, Return, ⌘[) through
///   `NSApp.sendEvent`, so they take AppKit's ordinary key-equivalent and focus paths, and logs
///   what each one did. `=escape` presses Escape once and logs whether the window closed.
///
/// Steps whose default button would act on the real system (Grant Access, Download Model) are
/// moved past with the flow, not with Return, and the log says so.
@MainActor
enum OnboardingDebugDriver {

    /// The title of the `PastelButton` that last took focus.
    static var focusedTitle: String?

    static func runIfAsked(
        flow: OnboardingFlow,
        modelReady: @escaping @MainActor () -> Bool,
        permissionGranted: @escaping @MainActor (OnboardingStep) -> Bool
    ) {
        let env = ProcessInfo.processInfo.environment
        let snapshotDir = env["MURMUR_DEBUG_SNAPSHOT_DIR"]
        let selfTest = env["MURMUR_DEBUG_KEYBOARD_SELFTEST"]
        guard snapshotDir != nil || selfTest != nil else { return }
        let prefix = env["MURMUR_DEBUG_SNAPSHOT_PREFIX"] ?? ""

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            let snap: (String) -> Void = { name in
                guard let snapshotDir else { return }
                write(to: URL(fileURLWithPath: snapshotDir).appendingPathComponent("\(prefix)\(name).png"))
            }

            switch selfTest {
            case "walk":
                await walk(flow: flow, modelReady: modelReady, permissionGranted: permissionGranted, snap: snap)
            case "escape":
                log("escape: window visible before = \(window?.isVisible ?? false), step \(flow.step)")
                await press(53, "\u{1b}")
                try? await Task.sleep(for: .milliseconds(600))
                log("escape: window visible after = \(window?.isVisible ?? false), completed = \(flow.hasCompleted)")
            default:
                if env["MURMUR_DEBUG_SNAPSHOT_STEPS"] == "current" {
                    snap(stepName(flow.step))
                } else {
                    for step in OnboardingFlow.steps {
                        flow.jump(to: step)
                        try? await Task.sleep(for: .milliseconds(700))
                        snap("\(step.rawValue + 1)-\(stepName(step))")
                    }
                }
                log("snapshots written")
            }
        }
    }

    private static func walk(
        flow: OnboardingFlow, modelReady: @MainActor () -> Bool,
        permissionGranted: @MainActor (OnboardingStep) -> Bool, snap: (String) -> Void
    ) async {
        func expect(_ step: OnboardingStep, _ what: String) {
            log("walk: \(what) -> step \(flow.step) \(flow.step == step ? "OK" : "UNEXPECTED (wanted \(step))")")
        }

        snap("k01-welcome")
        await press(48, "\t"); snap("k02-welcome-tab1")
        await press(48, "\t"); snap("k03-welcome-tab2")
        await press(36, "\r")
        expect(.microphone, "Return on Welcome")
        snap("k04-microphone-\(flow.microphone.rawValue)")

        log("walk: microphone is \(flow.microphone.rawValue), default button \(flow.microphoneActions.primary.title)")
        await press(33, "[", modifiers: .command)
        expect(.welcome, "⌘[ on Microphone")
        await press(36, "\r")
        expect(.microphone, "Return on Welcome again")

        if flow.microphone == .denied {
            await press(36, "\r")
            expect(.microphone, "Return (Open System Settings) on denied Microphone")
            snap("k05-microphone-denied-focus")
            log("walk: focus starts on \(focusedTitle ?? "nothing")")
            var order: [String] = []
            for _ in 0..<8 where focusedTitle != "Continue Without It" || order.isEmpty {
                await press(48, "\t")
                order.append(focusedTitle ?? "?")
            }
            log("walk: Tab order seen: \(order.joined(separator: " → "))")
            snap("k05b-microphone-denied-tabbed")
            await press(49, " ")
            expect(.accessibility, "Tab to Continue Without It, then Space")
        } else if flow.microphone == .granted || flow.microphone == .restricted {
            await press(36, "\r")
            expect(.accessibility, "Return (Continue) on Microphone")
        } else {
            log("walk: microphone not determined; not pressing Return (it would show the real prompt)")
            flow.advance(from: .microphone)
        }

        for step in [OnboardingStep.accessibility, .inputMonitoring] where flow.step == step {
            snap("k06-\(stepName(step))")
            if permissionGranted(step) {
                await press(36, "\r")
                log("walk: Return (Continue) on granted \(step) -> step \(flow.step)")
            } else {
                log("walk: \(step) not granted; moved on by the flow (Return is Grant Access, a real request)")
                flow.advance(from: step)
            }
        }

        if flow.step == .speechModel {
            snap("k07-speechModel")
            if modelReady() {
                await press(36, "\r")
                expect(.firstRecording, "Return (Continue) on Speech model")
            } else {
                log("walk: speech model not ready; moved on by the flow (Return would start the download)")
                flow.advance(from: .speechModel)
            }
        }

        snap("k08-firstRecording")
        await press(36, "\r")
        expect(.classRecording, "Return (Continue) on First recording")
        snap("k09-classRecording")
        await press(36, "\r")
        try? await Task.sleep(for: .milliseconds(500))
        log("walk: Return (Finish) -> completed = \(flow.hasCompleted), window visible = \(window?.isVisible ?? false)")
    }

    // MARK: - Plumbing

    private static var window: NSWindow? {
        NSApp.windows.first { $0.title == "Welcome to Murmur" }
    }

    private static func press(_ keyCode: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) async {
        guard let window else { log("no onboarding window"); return }
        if !window.isKeyWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: keyCode
            ) else { continue }
            NSApp.sendEvent(event)
        }
        try? await Task.sleep(for: .milliseconds(450))
        log("key \(keyCode): key window = \(window.isKeyWindow), focused button = \(focusedTitle ?? "none")")
    }

    private static func write(to url: URL) {
        guard let window, let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            log("snapshot failed: no window"); return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        do {
            try data.write(to: url)
            log("snapshot \(url.lastPathComponent)")
        } catch {
            log("snapshot failed: \(error.localizedDescription)")
        }
    }

    private static func stepName(_ step: OnboardingStep) -> String { "\(step)" }

    private static func log(_ message: String) {
        murmurLog(.info, Log.ui, "onboarding-debug", message)
        print("[onboarding-debug] \(message)")
        fflush(stdout)
    }
}
#endif
