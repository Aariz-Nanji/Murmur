import AppKit
import MurmurKit
import Observation

/// Feeds the menu-bar icon: works out its state from `AppState`, runs the timer that moves it, and
/// follows Reduce Motion. The status item's label reads `frame` and nothing else.
///
/// A timer runs only while something moves (recording, processing) and motion is allowed. It
/// reads the live input level on each tick rather than observing it, because neither recorder
/// publishes its level through Observation, and 10 redraws a second is all the menu bar needs.
@MainActor
@Observable
public final class MenuBarIconDriver {
    public static let shared = MenuBarIconDriver()

    /// What to draw now.
    public private(set) var frame: MenuBarIconFrame = .still(.ready)

    @ObservationIgnored private var animation = MenuBarIconAnimation()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var motionObserver: NSObjectProtocol?
    @ObservationIgnored private var appState: AppState?

    private init() {}

    /// Begin following `state`. Safe to call more than once.
    public func start(following state: AppState) {
        guard appState == nil else { return }
        appState = state
        animation.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        motionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.animation.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                self?.sync()
            }
        }
        follow()
        labelStatusItem()
    }

    /// Give the status item the state's label, so VoiceOver says "Murmur, recording a class"
    /// rather than "Murmur".
    ///
    /// Done on the AppKit side because `MenuBarExtra` titles its item with the app's name and
    /// ignores the label view's accessibility label: checked in the accessibility tree, AXTitle
    /// stayed "Murmur" with an `.accessibilityLabel`, with a `Label`, and on the item's image. The
    /// element VoiceOver reads is the content view of the item's `NSStatusBarWindow` (there is no
    /// `NSStatusBarButton` under SwiftUI), one window per menu bar. Matched by class name because
    /// the class is private; if a later macOS renames it this does nothing and the item is
    /// "Murmur" again, which is what it was before. Deferred a turn so SwiftUI has made the item.
    private func labelStatusItem() {
        let label = frame.state.accessibilityLabel
        DispatchQueue.main.async {
            for window in NSApp.windows where String(describing: type(of: window)) == "NSStatusBarWindow" {
                window.contentView?.setAccessibilityTitle(label)
            }
        }
    }

    /// Resolve the state, and ask to be told when anything it read changes. Observation calls
    /// back once per registration, so each change re-registers.
    private func follow() {
        guard let appState else { return }
        let state = withObservationTracking {
            MenuBarIconState.resolve(appState.menuBarIconInputs)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        animation.setState(state)
        sync()
    }

    private func sync() {
        if frame != animation.frame {
            frame = animation.frame
            // Every frame, not only on a state change: SwiftUI redraws the item for each one, and
            // re-applying a title is cheaper than finding out whether the redraw kept it.
            labelStatusItem()
        }
        if animation.needsTicks {
            guard timer == nil else { return }
            let timer = Timer(timeInterval: MenuBarIconAnimation.tickInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            // `.common`, so the icon keeps moving while its own menu is open.
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        guard let appState else { return }
        let level: Float
        switch animation.state {
        case .recordingDictation: level = appState.engine.recorder.level
        case .recordingClass: level = appState.meetingRecorder.level
        default: level = 0
        }
        animation.tick(level: level)
        sync()
    }
}

extension AppState {
    /// Everything the menu-bar icon depends on, read from observed properties only.
    var menuBarIconInputs: MenuBarIconState.Inputs {
        MenuBarIconState.Inputs(
            dictation: engine.state.menuBarIconDictation,
            model: engine.models.state,
            isRecordingClass: isRecordingMeeting,
            isTranscribingClasses: isFinishingTranscription,
            isConnected: isMacConnected
        )
    }
}

extension DictationEngine.State {
    var menuBarIconDictation: MenuBarIconState.Dictation {
        switch self {
        case .idle: return .idle
        case .recording: return .recording
        case .transcribing, .inserting: return .working
        case .empty: return .quiet
        case .error: return .failed
        }
    }
}
