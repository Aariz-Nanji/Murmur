import Foundation
import Observation

/// Where onboarding remembers that it is done.
///
/// `AppSettings` is the real one (`hasCompletedOnboarding` in the app's defaults); tests use an
/// in-memory value so the launch rule can be checked without touching anyone's preferences.
@MainActor
public protocol OnboardingCompletionStoring: AnyObject {
    var hasCompletedOnboarding: Bool { get set }
}

extension AppSettings: OnboardingCompletionStoring {}

/// First-run setup, in order.
///
/// These are the steps the shipped flow already had — nothing here asks for a permission the app
/// did not already ask for. Screen Recording comes last and gates nothing: someone who only ever
/// dictates does not need it.
public enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
    case welcome
    case microphone
    case accessibility
    case inputMonitoring
    case speechModel
    case firstRecording
    case classRecording

    public var id: Int { rawValue }

    /// The stage's name. Steps are named, never shown as a percentage.
    public var title: String {
        switch self {
        case .welcome: return "Welcome"
        case .microphone: return "Microphone"
        case .accessibility: return "Accessibility"
        case .inputMonitoring: return "Input Monitoring"
        case .speechModel: return "Speech model"
        case .firstRecording: return "First recording"
        case .classRecording: return "Recording classes"
        }
    }
}

/// What the microphone step offers, for each of the four answers macOS can give.
public enum MicrophoneStepAction: Equatable, Sendable {
    /// Show the system prompt. Only while macOS has never been asked.
    case askSystem
    /// Open System Settings › Privacy & Security › Microphone.
    case openSystemSettings
    /// Move on to the next step.
    case continueSetup
    /// Move on without the microphone. Offered beside Open System Settings, so a denied user is
    /// never trapped on this step.
    case continueWithout

    public var title: String {
        switch self {
        case .askSystem: return "Allow Microphone"
        case .openSystemSettings: return "Open System Settings"
        case .continueSetup: return "Continue"
        case .continueWithout: return "Continue Without It"
        }
    }
}

/// The onboarding state machine, with no view in it.
///
/// Owns the current step, the microphone answer and the decision of when setup is finished.
/// Everything the window does is a call on this, so the order, the launch rule and the denied
/// path are all unit-tested (`OnboardingFlowTests`).
@MainActor
@Observable
public final class OnboardingFlow {

    public private(set) var step: OnboardingStep
    public private(set) var microphone: MicrophoneAccess
    /// Set while the system prompt is up, so its button cannot be pressed twice.
    public private(set) var isAskingForMicrophone = false

    @ObservationIgnored private let microphonePermission: any MicrophonePermissionProviding
    @ObservationIgnored private let completion: any OnboardingCompletionStoring

    public init(
        microphone: any MicrophonePermissionProviding,
        completion: any OnboardingCompletionStoring,
        startingAt step: OnboardingStep = .welcome
    ) {
        self.microphonePermission = microphone
        self.completion = completion
        self.step = step
        self.microphone = microphone.current
    }

    // MARK: - Launch

    /// Whether the onboarding window opens by itself at launch.
    ///
    /// Only until setup is finished once. A permission that goes missing later is reported where
    /// it bites (the menu, the HUD) and fixed from "Permissions & Setup…" in the menu, rather than
    /// by putting the whole of setup back in front of someone at every launch.
    public static func shouldPresentAtLaunch(hasCompletedOnboarding: Bool) -> Bool {
        !hasCompletedOnboarding
    }

    // MARK: - Moving between steps

    public static let steps = OnboardingStep.allCases

    /// 1-based, for "Step 2 of 7".
    public var position: Int { step.rawValue + 1 }
    public var count: Int { Self.steps.count }
    public var canGoBack: Bool { step != Self.steps.first }
    public var isLastStep: Bool { step == Self.steps.last }

    /// "Step 2 of 7 · Microphone". Named, not a percentage.
    public var stepLabel: String { "Step \(position) of \(count) · \(step.title)" }

    /// Go forward from `from`. Ignored if the window has already moved on, so a key repeat or a
    /// click and a Return landing together cannot skip a step.
    public func advance(from: OnboardingStep) {
        guard from == step, let next = OnboardingStep(rawValue: step.rawValue + 1) else { return }
        step = next
    }

    public func goBack(from: OnboardingStep) {
        guard from == step, let previous = OnboardingStep(rawValue: step.rawValue - 1) else { return }
        step = previous
    }

    /// Debug and tests: open on a given step.
    public func jump(to step: OnboardingStep) {
        self.step = step
    }

    /// Finish: setup will not open by itself again.
    public func finish() {
        completion.hasCompletedOnboarding = true
    }

    public var hasCompleted: Bool { completion.hasCompletedOnboarding }

    // MARK: - Microphone

    /// Read the microphone again. Reading never prompts, so this is safe to call as often as
    /// anything likes; it only writes when the answer changed, so observers see real transitions
    /// and nothing else.
    public func refreshMicrophone() {
        let now = microphonePermission.current
        if now != microphone { microphone = now }
    }

    /// The app became active again — what happens when the user comes back from System Settings.
    public func applicationDidBecomeActive() {
        refreshMicrophone()
    }

    /// The onboarding window became key — the user clicked back into it, which for an accessory
    /// app is not always an activation.
    public func windowDidBecomeKey() {
        refreshMicrophone()
    }

    /// The default (Return) button and the secondary one on the microphone step.
    public var microphoneActions: (primary: MicrophoneStepAction, secondary: MicrophoneStepAction?) {
        Self.microphoneActions(for: microphone)
    }

    /// Whether the microphone step's default button can be pressed.
    ///
    /// Only Allow Microphone is held while the system prompt is up, so it cannot be pressed twice.
    /// Every other action stays live: if the answer arrives by another route first (the app
    /// becomes active, the poll sees it), Continue must work at once, not wait on the prompt's
    /// callback.
    public var isMicrophonePrimaryEnabled: Bool {
        !(isAskingForMicrophone && microphoneActions.primary == .askSystem)
    }

    public static func microphoneActions(
        for access: MicrophoneAccess
    ) -> (primary: MicrophoneStepAction, secondary: MicrophoneStepAction?) {
        switch access {
        case .notDetermined: return (.askSystem, nil)
        case .granted: return (.continueSetup, nil)
        // Denied: the only fix is System Settings, so that is the default button; moving on is
        // offered too, because nobody should be stuck in setup over a permission.
        case .denied: return (.openSystemSettings, .continueWithout)
        // Restricted: System Settings cannot change it either, so there is nothing to open.
        case .restricted: return (.continueSetup, nil)
        }
    }

    /// Carry out a microphone-step action.
    ///
    /// `.askSystem` shows the system prompt **only if macOS has never been asked**. Every other
    /// answer is re-read first: a user who said no is sent to System Settings and is never shown
    /// the prompt again.
    public func perform(_ action: MicrophoneStepAction) async {
        switch action {
        case .askSystem:
            refreshMicrophone()
            guard microphone == .notDetermined, !isAskingForMicrophone else { return }
            isAskingForMicrophone = true
            let answer = await microphonePermission.requestAccess()
            isAskingForMicrophone = false
            if answer != microphone { microphone = answer }
        case .openSystemSettings:
            microphonePermission.openSystemSettings()
        case .continueSetup, .continueWithout:
            advance(from: .microphone)
        }
    }
}
