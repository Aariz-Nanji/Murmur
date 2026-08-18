import AppKit
// CGEvent is a Core Foundation type the SDK never annotated for Sendable. The tap
// callback is delivered on the main run loop, so passing it across is safe.
@preconcurrency import CoreGraphics
import Foundation
import MurmurKit

/// Owns the `CGEventTap` that lets Murmur see the dictation key even when it isn't the front
/// app, and feeds what it sees into `HotkeyStateMachine` (FR-1).
///
/// ### What an event tap is
/// A tap is a callback the window server invokes for every keyboard event system-wide, before
/// the event reaches the focused app. It is the only mechanism that reports a bare modifier
/// being held and released — `NSEvent` global monitors see modifier changes too, but a tap is
/// what survives full-screen apps and secure input mode, and it's what lets us swallow Escape.
///
/// ### The two things that break taps
/// 1. **Permissions.** Creating the tap needs Input Monitoring; the tap silently returns `nil`
///    without it. Accessibility is needed for the synthetic ⌘V later. Both are checked at the
///    moment of creation, which is why granting them usually requires a relaunch.
/// 2. **The system disables taps.** If a callback takes too long, macOS kills the tap and sends
///    `.tapDisabledByTimeout`. Screen lock and fast user switching produce
///    `.tapDisabledByUserInput`. Either way the tap goes quiet forever unless it is re-enabled.
///    This is the single most common cause of "it worked, then it stopped" — handled below.
@MainActor
public final class HotkeyManager {

    public enum TapState: Equatable, Sendable {
        case notStarted
        case running
        /// Creation failed — almost always missing Input Monitoring permission.
        case failed(String)
    }

    /// Emitted actions, already resolved from raw events by the state machine.
    public typealias ActionHandler = @MainActor (HotkeyStateMachine.Action) -> Void

    public private(set) var tapState: TapState = .notStarted
    public var configuration: HotkeyConfig {
        didSet {
            guard configuration != oldValue else { return }
            murmurLog(.info, Log.hotkey, "hotkey", "hotkey changed to \(configuration.displayName)")
            stateMachine = HotkeyStateMachine(configuration: stateMachine.configuration)
        }
    }

    /// Set to true only while an onboarding "test your hotkey" field is on screen.
    public var isCapturingForTest = false
    /// Called for raw key-down/key-up while `isCapturingForTest` is set, so onboarding can prove
    /// the tap really is receiving both edges (FR-1).
    public var testObserver: (@MainActor (HotkeyStateMachine.Event) -> Void)?

    private var onAction: ActionHandler?
    private var stateMachine: HotkeyStateMachine

    // `nonisolated(unsafe)` so `deinit` — which is never main-actor isolated — can still tear
    // the tap down. Core Foundation types aren't `Sendable`, but these two are only ever
    // touched from the main actor or from `deinit`, which by definition has no other referent.
    private nonisolated(unsafe) var tap: CFMachPort?
    private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?
    private var tickTimer: Timer?
    /// Tracks whether we believe the key is currently held, so a `flagsChanged` that no longer
    /// contains our modifier is recognised as a release even if we missed an edge.
    private var isKeyDown = false

    public init(
        configuration: HotkeyConfig = .default,
        stateMachineConfiguration: HotkeyStateMachine.Configuration = .default
    ) {
        self.configuration = configuration
        self.stateMachine = HotkeyStateMachine(configuration: stateMachineConfiguration)
    }

    deinit {
        // `stop()` is main-actor isolated; tear down the C resources directly.
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
    }

    // MARK: - Lifecycle

    /// Create the tap and start listening. Safe to call again; it rebuilds from scratch.
    @discardableResult
    public func start(onAction: @escaping ActionHandler) -> TapState {
        self.onAction = onAction
        stop()

        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)

        // `.defaultTap` (rather than `.listenOnly`) so we can swallow Escape while recording.
        // Every other event is returned untouched — see `handle(proxy:type:event:)`.
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                // The tap's run-loop source lives on the main run loop, so this callback is
                // always invoked on the main thread — `assumeIsolated` documents that fact
                // rather than paying for a hop we don't need on the latency path.
                return MainActor.assumeIsolated {
                    let manager = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
                    return manager.handle(proxy: proxy, type: type, event: event)
                }
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            let message = "Could not create the keyboard event tap. Input Monitoring is probably not granted."
            tapState = .failed(message)
            murmurLog(.error, Log.hotkey, "hotkey", message)
            return tapState
        }

        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        startTicking()
        tapState = .running
        murmurLog(.info, Log.hotkey, "hotkey",
                  "event tap running for \(configuration.displayName)")
        return tapState
    }

    public func stop() {
        tickTimer?.invalidate()
        tickTimer = nil
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        runLoopSource = nil
        tap = nil
        isKeyDown = false
        tapState = .notStarted
    }

    /// True when the tap exists and macOS still considers it enabled.
    public var isTapAlive: Bool {
        guard let tap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    /// Force the state machine back to idle — used when the app loses track of the key
    /// (screen lock, permission change, engine error).
    public func resetState() {
        isKeyDown = false
        let action = stateMachine.handle(.stateLost, at: now())
        deliver(action)
    }

    // MARK: - Timer

    /// Drives the state machine's time-based transitions (double-tap expiry, hold commit,
    /// max-duration watchdog). 50 ms is far finer than the 400 ms decisions it resolves.
    private func startTicking() {
        tickTimer?.invalidate()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let action = self.stateMachine.tick(at: self.now())
                self.deliver(action)
                self.recoverTapIfDisabled()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    /// Belt-and-braces companion to the `.tapDisabledBy*` events: if the tap went quiet for a
    /// reason that never produced an event, this notices within 50 ms and revives it.
    private func recoverTapIfDisabled() {
        guard let tap, tapState == .running, !CGEvent.tapIsEnabled(tap: tap) else { return }
        murmurLog(.error, Log.hotkey, "hotkey", "tap found disabled during tick; re-enabling")
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    // MARK: - The callback

    private func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Re-enable after macOS disables us. Nothing else in this app matters if we skip this.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            let reason = type == .tapDisabledByTimeout ? "timeout" : "user input"
            murmurLog(.error, Log.hotkey, "hotkey", "tap disabled by \(reason); re-enabled")
            // Our idea of the key state is now untrustworthy.
            resetState()
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        switch type {
        case .flagsChanged:
            handleFlagsChanged(keyCode: keyCode, flags: flags)

        case .keyDown:
            if keyCode == HotkeyConfig.escapeKeyCode {
                // §3.3: Escape aborts a recording. Swallow it *only* while we are actually
                // recording, so Escape keeps working normally the rest of the time.
                if stateMachine.isCapturing {
                    deliver(stateMachine.handle(.escape, at: now()))
                    murmurLog(.debug, Log.hotkey, "hotkey", "escape swallowed to cancel recording")
                    return nil
                }
            } else if !configuration.isModifier, keyCode == configuration.keyCode,
                      configuration.modifiersMatch(flags), !isKeyDown {
                isKeyDown = true
                report(.keyDown)
                deliver(stateMachine.handle(.keyDown, at: now()))
            }

        case .keyUp:
            if !configuration.isModifier, keyCode == configuration.keyCode, isKeyDown {
                isKeyDown = false
                report(.keyUp)
                deliver(stateMachine.handle(.keyUp, at: now()))
            }

        default:
            break
        }

        // FR-1: never swallow anything else. Returning the event unmodified keeps every other
        // app's shortcuts working — including the modifier we watch, which the user still needs
        // for ⌘C and friends.
        return Unmanaged.passUnretained(event)
    }

    private func handleFlagsChanged(keyCode: UInt16, flags: CGEventFlags) {
        guard configuration.isModifier else {
            // A custom combo can be abandoned by releasing its modifiers mid-hold.
            if isKeyDown, !configuration.modifiersMatch(flags) {
                isKeyDown = false
                deliver(stateMachine.handle(.keyUp, at: now()))
            }
            return
        }

        let held = configuration.isHeld(in: flags)

        if keyCode == configuration.keyCode {
            // The event is about our key: `held` tells us press vs release.
            if held, !isKeyDown {
                isKeyDown = true
                report(.keyDown)
                murmurLog(.debug, Log.hotkey, "hotkey", "key down (\(configuration.displayName))")
                deliver(stateMachine.handle(.keyDown, at: now()))
            } else if !held, isKeyDown {
                isKeyDown = false
                report(.keyUp)
                murmurLog(.debug, Log.hotkey, "hotkey", "key up (\(configuration.displayName))")
                deliver(stateMachine.handle(.keyUp, at: now()))
            }
        } else if isKeyDown, !held {
            // A *different* modifier changed and our key's bit has vanished from the flags —
            // we missed the release (app switch, screen lock). Treat it as a release rather
            // than recording forever. This is the "stale modifier" case from §7.1.
            isKeyDown = false
            report(.keyUp)
            murmurLog(.debug, Log.hotkey, "hotkey", "inferred key up from stale flags")
            deliver(stateMachine.handle(.keyUp, at: now()))
        }
    }

    // MARK: - Plumbing

    private func report(_ event: HotkeyStateMachine.Event) {
        guard isCapturingForTest else { return }
        testObserver?(event)
    }

    private func deliver(_ action: HotkeyStateMachine.Action) {
        guard action != .none else { return }
        murmurLog(.debug, Log.hotkey, "hotkey", "action: \(action)")
        onAction?(action)
    }

    /// A monotonic clock. `Date` would jump if the system clock changed mid-recording.
    private func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}
