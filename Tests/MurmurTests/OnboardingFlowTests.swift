import AVFoundation
import Observation
import XCTest
@testable import MurmurCore

/// The onboarding flow model: step order, the launch rule, and the four microphone answers.
///
/// Everything here runs against `StubMicrophonePermission` and an in-memory completion store, so
/// no test can show a system prompt, read TCC, or touch the app's real defaults.
@MainActor
final class OnboardingFlowTests: XCTestCase {

    private final class MemoryCompletion: OnboardingCompletionStoring {
        var hasCompletedOnboarding = false
    }

    private func makeFlow(
        _ access: MicrophoneAccess,
        answer: MicrophoneAccess = .granted,
        at step: OnboardingStep = .welcome
    ) -> (OnboardingFlow, StubMicrophonePermission, MemoryCompletion) {
        let mic = StubMicrophonePermission(access, answer: answer)
        let store = MemoryCompletion()
        return (OnboardingFlow(microphone: mic, completion: store, startingAt: step), mic, store)
    }

    // MARK: - Order

    func testStepsAreInTheShippedOrder() {
        XCTAssertEqual(OnboardingFlow.steps, [
            .welcome, .microphone, .accessibility, .inputMonitoring,
            .speechModel, .firstRecording, .classRecording,
        ])
    }

    /// The microphone is explained on its own step, after the welcome and before anything asks.
    func testMicrophoneComesStraightAfterWelcome() {
        let (flow, _, _) = makeFlow(.notDetermined)
        XCTAssertEqual(flow.step, .welcome)
        flow.advance(from: .welcome)
        XCTAssertEqual(flow.step, .microphone)
    }

    func testAdvancingWalksEveryStepAndStopsAtTheLast() {
        let (flow, _, _) = makeFlow(.granted)
        var seen: [OnboardingStep] = [flow.step]
        for _ in 0..<20 {
            flow.advance(from: flow.step)
            if seen.last != flow.step { seen.append(flow.step) }
        }
        XCTAssertEqual(seen, OnboardingFlow.steps)
        XCTAssertTrue(flow.isLastStep)
    }

    func testBackStopsAtWelcome() {
        let (flow, _, _) = makeFlow(.granted, at: .microphone)
        XCTAssertTrue(flow.canGoBack)
        flow.goBack(from: .microphone)
        XCTAssertEqual(flow.step, .welcome)
        XCTAssertFalse(flow.canGoBack)
        flow.goBack(from: .welcome)
        XCTAssertEqual(flow.step, .welcome)
    }

    /// A click and a Return landing together must not skip a step.
    func testAStaleAdvanceIsIgnored() {
        let (flow, _, _) = makeFlow(.granted)
        flow.advance(from: .welcome)
        flow.advance(from: .welcome)
        XCTAssertEqual(flow.step, .microphone)
    }

    /// Stages are named, never a percentage.
    func testStepLabelNamesTheStage() {
        let (flow, _, _) = makeFlow(.granted, at: .microphone)
        XCTAssertEqual(flow.stepLabel, "Step 2 of 7 · Microphone")
        XCTAssertFalse(flow.stepLabel.contains("%"))
    }

    // MARK: - Launch

    func testOnboardingShowsAtFirstLaunch() {
        XCTAssertTrue(OnboardingFlow.shouldPresentAtLaunch(hasCompletedOnboarding: false))
    }

    func testOnboardingIsSkippedOnceCompleted() {
        XCTAssertFalse(OnboardingFlow.shouldPresentAtLaunch(hasCompletedOnboarding: true))
    }

    func testFinishingRecordsCompletion() {
        let (flow, _, store) = makeFlow(.granted, at: .classRecording)
        XCTAssertFalse(store.hasCompletedOnboarding)
        flow.finish()
        XCTAssertTrue(store.hasCompletedOnboarding)
        XCTAssertTrue(flow.hasCompleted)
        XCTAssertFalse(OnboardingFlow.shouldPresentAtLaunch(hasCompletedOnboarding: store.hasCompletedOnboarding))
    }

    /// The real store: AppSettings over a throwaway suite, never `.standard`.
    func testAppSettingsPersistsCompletion() throws {
        let suite = "OnboardingFlowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.hasCompletedOnboarding)
        let flow = OnboardingFlow(microphone: StubMicrophonePermission(.granted), completion: settings)
        flow.finish()
        XCTAssertTrue(AppSettings(defaults: defaults).hasCompletedOnboarding)
    }

    // MARK: - Microphone: not determined

    func testNotDeterminedOffersTheSystemPromptOnly() {
        let actions = OnboardingFlow.microphoneActions(for: .notDetermined)
        XCTAssertEqual(actions.primary, .askSystem)
        XCTAssertNil(actions.secondary)
    }

    func testAskingPromptsOnceAndRecordsTheAnswer() async {
        let (flow, mic, _) = makeFlow(.notDetermined, answer: .granted, at: .microphone)
        await flow.perform(.askSystem)
        XCTAssertEqual(mic.requestCount, 1)
        XCTAssertEqual(flow.microphone, .granted)
        XCTAssertEqual(flow.microphoneActions.primary, .continueSetup)
        // Asking again after an answer does nothing.
        await flow.perform(.askSystem)
        XCTAssertEqual(mic.requestCount, 1)
    }

    // MARK: - Microphone: denied

    func testDeniedOffersSystemSettingsAndAWayOn() {
        let actions = OnboardingFlow.microphoneActions(for: .denied)
        XCTAssertEqual(actions.primary, .openSystemSettings)
        XCTAssertEqual(actions.secondary, .continueWithout)
    }

    func testDeniedIsNeverRePrompted() async {
        let (flow, mic, _) = makeFlow(.denied, at: .microphone)
        await flow.perform(.askSystem)
        XCTAssertEqual(mic.requestCount, 0)
        XCTAssertEqual(flow.microphone, .denied)
    }

    /// The prompt answered "Don't Allow": the step turns into the denied screen.
    func testAnsweringNoLeadsToTheDeniedPath() async {
        let (flow, mic, _) = makeFlow(.notDetermined, answer: .denied, at: .microphone)
        await flow.perform(flow.microphoneActions.primary)
        XCTAssertEqual(mic.requestCount, 1)
        XCTAssertEqual(flow.microphone, .denied)
        XCTAssertEqual(flow.microphoneActions.primary, .openSystemSettings)
        XCTAssertEqual(flow.step, .microphone)
    }

    func testOpenSystemSettingsOpensThePaneAndDoesNotPrompt() async {
        let (flow, mic, _) = makeFlow(.denied, at: .microphone)
        await flow.perform(.openSystemSettings)
        XCTAssertEqual(mic.openSettingsCount, 1)
        XCTAssertEqual(mic.requestCount, 0)
        XCTAssertEqual(flow.step, .microphone)
    }

    func testTheSettingsLinkIsTheMicrophonePane() {
        XCTAssertEqual(
            MicrophoneSettingsLink.url.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        )
    }

    /// Turned on in System Settings, then back to Murmur: the flow sees it without a click.
    func testBecomingActiveRechecksTheMicrophone() {
        let (flow, mic, _) = makeFlow(.denied, at: .microphone)
        mic.current = .granted
        XCTAssertEqual(flow.microphone, .denied)
        flow.applicationDidBecomeActive()
        XCTAssertEqual(flow.microphone, .granted)
        XCTAssertEqual(flow.microphoneActions.primary, .continueSetup)
        XCTAssertEqual(mic.requestCount, 0)
    }

    func testContinueWithoutMovesOn() async {
        let (flow, _, _) = makeFlow(.denied, at: .microphone)
        await flow.perform(.continueWithout)
        XCTAssertEqual(flow.step, .accessibility)
    }

    // MARK: - Microphone: restricted

    /// Restricted: System Settings cannot change it, so there is nothing to open and no prompt.
    func testRestrictedOnlyContinues() async {
        let actions = OnboardingFlow.microphoneActions(for: .restricted)
        XCTAssertEqual(actions.primary, .continueSetup)
        XCTAssertNil(actions.secondary)

        let (flow, mic, _) = makeFlow(.restricted, at: .microphone)
        await flow.perform(.askSystem)
        XCTAssertEqual(mic.requestCount, 0)
        await flow.perform(.continueSetup)
        XCTAssertEqual(flow.step, .accessibility)
    }

    func testGrantedJustContinues() {
        let actions = OnboardingFlow.microphoneActions(for: .granted)
        XCTAssertEqual(actions.primary, .continueSetup)
        XCTAssertNil(actions.secondary)
    }

    // MARK: - Microphone: every transition, and the rechecks that find them

    /// A provider whose system prompt stays up until the test answers it, so the window's
    /// in-between states — prompt showing, app reactivated before the callback — can be checked.
    private final class FakeMicrophone: MicrophonePermissionProviding {
        var current: MicrophoneAccess
        private(set) var requestCount = 0
        private(set) var openSettingsCount = 0
        private var pending: CheckedContinuation<MicrophoneAccess, Never>?

        init(_ current: MicrophoneAccess) { self.current = current }

        func requestAccess() async -> MicrophoneAccess {
            requestCount += 1
            return await withCheckedContinuation { pending = $0 }
        }

        var isPromptShowing: Bool { pending != nil }

        /// The user clicks a button on the system prompt. `status` is what TCC now says;
        /// `callback` is what the completion handler reports (they agree unless a test says not).
        func answer(_ status: MicrophoneAccess, callback: MicrophoneAccess? = nil) {
            current = status
            pending?.resume(returning: callback ?? status)
            pending = nil
        }

        func openSystemSettings() { openSettingsCount += 1 }
    }

    private func makeFakeFlow(
        _ access: MicrophoneAccess, at step: OnboardingStep = .microphone
    ) -> (OnboardingFlow, FakeMicrophone) {
        let mic = FakeMicrophone(access)
        return (OnboardingFlow(microphone: mic, completion: MemoryCompletion(), startingAt: step), mic)
    }

    /// Wait until the flow has handed the prompt to the provider.
    private func waitForPrompt(_ mic: FakeMicrophone) async {
        for _ in 0..<200 where !mic.isPromptShowing { await Task.yield() }
        XCTAssertTrue(mic.isPromptShowing, "the system prompt never appeared")
    }

    /// Already allowed at launch: the step opens on "on" with Continue live, and nothing asks.
    func testGrantedAtLaunchShowsGrantedWithContinueEnabled() {
        let (flow, mic) = makeFakeFlow(.granted)
        XCTAssertEqual(flow.microphone, .granted)
        XCTAssertEqual(flow.microphoneActions.primary, .continueSetup)
        XCTAssertTrue(flow.isMicrophonePrimaryEnabled)
        XCTAssertEqual(mic.requestCount, 0)
    }

    /// notDetermined → granted through the prompt: the answer lands without any other event,
    /// and Continue is live and moves on.
    func testPromptAllowEnablesContinueAndContinueAdvances() async {
        let (flow, mic) = makeFakeFlow(.notDetermined)
        let asking = Task { await flow.perform(flow.microphoneActions.primary) }
        await waitForPrompt(mic)
        XCTAssertTrue(flow.isAskingForMicrophone)
        XCTAssertFalse(flow.isMicrophonePrimaryEnabled, "Allow Microphone cannot be pressed twice")

        mic.answer(.granted)
        await asking.value
        XCTAssertFalse(flow.isAskingForMicrophone)
        XCTAssertEqual(flow.microphone, .granted)
        XCTAssertEqual(flow.microphoneActions.primary, .continueSetup)
        XCTAssertTrue(flow.isMicrophonePrimaryEnabled)

        await flow.perform(flow.microphoneActions.primary)
        XCTAssertEqual(flow.step, .accessibility)
        XCTAssertEqual(mic.requestCount, 1)
    }

    /// The prompt closes, Murmur becomes active again and rechecks *before* the completion
    /// handler has run. Continue must work at once rather than wait for the callback.
    func testContinueIsLiveWhenActivationSeesTheGrantBeforeTheCallback() async {
        let (flow, mic) = makeFakeFlow(.notDetermined)
        let asking = Task { await flow.perform(.askSystem) }
        await waitForPrompt(mic)

        mic.current = .granted          // TCC has the answer…
        flow.applicationDidBecomeActive() // …and Murmur is active again, callback still pending.
        XCTAssertEqual(flow.microphone, .granted)
        XCTAssertTrue(flow.isAskingForMicrophone)
        XCTAssertTrue(flow.isMicrophonePrimaryEnabled, "a stale 'asking' flag must not hold Continue")

        await flow.perform(.continueSetup)
        XCTAssertEqual(flow.step, .accessibility)

        mic.answer(.granted)
        await asking.value
        XCTAssertEqual(flow.microphone, .granted)
        XCTAssertEqual(flow.step, .accessibility, "the late callback must not move the window")
    }

    /// The callback says yes but the status read has not caught up: yes wins.
    func testPromptCallbackYesWinsOverAStaleStatus() {
        XCTAssertEqual(SystemMicrophonePermission.resolve(granted: true, status: .notDetermined), .granted)
        XCTAssertEqual(SystemMicrophonePermission.resolve(granted: true, status: .granted), .granted)
        XCTAssertEqual(SystemMicrophonePermission.resolve(granted: false, status: .denied), .denied)
        XCTAssertEqual(SystemMicrophonePermission.resolve(granted: false, status: .restricted), .restricted)
        // Prompt dismissed with no answer: still never asked, so the prompt stays on offer.
        XCTAssertEqual(SystemMicrophonePermission.resolve(granted: false, status: .notDetermined), .notDetermined)
    }

    /// notDetermined → denied through the prompt, then System Settings, then back: granted
    /// without a relaunch and without the prompt ever showing again.
    func testDeniedThenTurnedOnInSettingsThenBack() async {
        let (flow, mic) = makeFakeFlow(.notDetermined)
        let asking = Task { await flow.perform(.askSystem) }
        await waitForPrompt(mic)
        mic.answer(.denied)
        await asking.value
        XCTAssertEqual(flow.microphone, .denied)
        XCTAssertEqual(flow.microphoneActions.primary, .openSystemSettings)
        XCTAssertEqual(flow.microphoneActions.secondary, .continueWithout)

        await flow.perform(flow.microphoneActions.primary)
        XCTAssertEqual(mic.openSettingsCount, 1)

        // Still off when the user glances back: nothing changes, nothing prompts.
        flow.applicationDidBecomeActive()
        XCTAssertEqual(flow.microphone, .denied)

        mic.current = .granted
        flow.applicationDidBecomeActive()
        XCTAssertEqual(flow.microphone, .granted)
        XCTAssertEqual(flow.microphoneActions.primary, .continueSetup)
        XCTAssertTrue(flow.isMicrophonePrimaryEnabled)
        XCTAssertEqual(mic.requestCount, 1, "a denied microphone is never re-prompted")
    }

    /// The window becoming key is a recheck too (an accessory app is not always reactivated).
    func testWindowBecomingKeyRechecks() {
        let (flow, mic) = makeFakeFlow(.denied)
        mic.current = .granted
        flow.windowDidBecomeKey()
        XCTAssertEqual(flow.microphone, .granted)
    }

    /// Pressing Allow Microphone on a step whose status went stale: the press rechecks first,
    /// so a microphone already denied (or granted) elsewhere is never prompted.
    func testAskRechecksBeforePrompting() async {
        let (flow, mic) = makeFakeFlow(.notDetermined)
        mic.current = .denied
        await flow.perform(.askSystem)
        XCTAssertEqual(mic.requestCount, 0)
        XCTAssertEqual(flow.microphone, .denied)

        let (flow2, mic2) = makeFakeFlow(.notDetermined)
        mic2.current = .granted
        await flow2.perform(.askSystem)
        XCTAssertEqual(mic2.requestCount, 0)
        XCTAssertEqual(flow2.microphone, .granted)
    }

    /// Turned off again while setup is open: back to the denied path, never the prompt.
    func testGrantedThenRevokedGoesToTheDeniedPath() {
        let (flow, mic) = makeFakeFlow(.granted)
        mic.current = .denied
        flow.applicationDidBecomeActive()
        XCTAssertEqual(flow.microphoneActions.primary, .openSystemSettings)
    }

    /// Restricted ↔ granted both follow the system, and restricted never prompts or opens Settings.
    func testRestrictedTransitions() async {
        let (flow, mic) = makeFakeFlow(.restricted)
        XCTAssertEqual(flow.microphoneActions.primary, .continueSetup)
        XCTAssertTrue(flow.isMicrophonePrimaryEnabled)
        await flow.perform(.askSystem)
        XCTAssertEqual(mic.requestCount, 0)
        XCTAssertEqual(mic.openSettingsCount, 0)

        mic.current = .granted
        flow.applicationDidBecomeActive()
        XCTAssertEqual(flow.microphone, .granted)
    }

    /// Rechecks write only on a real change, so the view's `onChange(of: microphone)` side
    /// effects (pre-warming audio) run once per transition, not once per poll tick.
    func testRecheckingWithoutAChangeDoesNotWrite() {
        let (flow, mic) = makeFakeFlow(.denied)
        final class Counter: @unchecked Sendable { var value = 0 }
        let changes = Counter()
        withObservationTracking { _ = flow.microphone } onChange: { changes.value += 1 }
        flow.applicationDidBecomeActive()
        flow.windowDidBecomeKey()
        flow.refreshMicrophone()
        XCTAssertEqual(changes.value, 0)

        mic.current = .granted
        flow.refreshMicrophone()
        XCTAssertEqual(changes.value, 1)
    }

    /// The two system reads, combined. Each case is a state measured on macOS 27, where each
    /// API goes stale in its own direction (see `MicrophoneAuthorization`).
    func testTheTwoSystemReadsCombineIntoTheLiveAnswer() {
        let combine = MicrophoneAuthorization.combine
        // Never asked: both say so.
        XCTAssertEqual(combine(.notDetermined, .notDetermined), .notDetermined)
        // Answered in this process's prompt: only the capture status has heard.
        XCTAssertEqual(combine(.granted, .notDetermined), .granted)
        XCTAssertEqual(combine(.denied, .notDetermined), .denied)
        // Denied in the prompt, then turned on in System Settings: the capture status still says
        // denied. This exact pair is what kept onboarding stuck; it must read as granted.
        XCTAssertEqual(combine(.denied, .granted), .granted)
        // Allowed, then turned off in System Settings.
        XCTAssertEqual(combine(.granted, .denied), .denied)
        // Restricted is the capture side's word only, and survives a definite "no".
        XCTAssertEqual(combine(.restricted, .notDetermined), .restricted)
        XCTAssertEqual(combine(.restricted, .denied), .restricted)
        XCTAssertEqual(combine(.restricted, .granted), .granted)
    }

    /// The audio pre-warm that runs on "granted" only prepares an engine whose input is real;
    /// preparing one with no device raises an Objective-C exception Swift cannot catch.
    func testPrewarmOnlyPreparesAUsableInput() {
        XCTAssertTrue(AudioRecorder.canPrepare(sampleRate: 48_000, channels: 1))
        XCTAssertTrue(AudioRecorder.canPrepare(sampleRate: 44_100, channels: 2))
        XCTAssertFalse(AudioRecorder.canPrepare(sampleRate: 0, channels: 1))
        XCTAssertFalse(AudioRecorder.canPrepare(sampleRate: 48_000, channels: 0))
    }

    func testAVFoundationStatusesMapToFourAnswers() {
        XCTAssertEqual(SystemMicrophonePermission.map(.authorized), .granted)
        XCTAssertEqual(SystemMicrophonePermission.map(.notDetermined), .notDetermined)
        XCTAssertEqual(SystemMicrophonePermission.map(.denied), .denied)
        XCTAssertEqual(SystemMicrophonePermission.map(.restricted), .restricted)
    }

    // MARK: - Copy

    /// Privacy copy describes what happens today and promises nothing.
    func testNoBannedPhrasesInOnboardingCopy() throws {
        let banned = ["never leaves", "never uploaded", "nothing leaves", "never sent", "always stays"]
        // Walk up to the directory holding Package.swift rather than counting components: the
        // bundled harness compiles a copy from build/tests/tests/, two levels deeper than here.
        var root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
            let parent = root.deletingLastPathComponent()
            guard parent.path != root.path else {
                return XCTFail("could not find Package.swift above \(#filePath)")
            }
            root = parent
        }
        let files = [
            "Sources/MurmurCore/UI/Onboarding/OnboardingView.swift",
            "Sources/MurmurCore/UI/Onboarding/OnboardingFlow.swift",
            "Sources/MurmurCore/Permissions/PermissionsManager.swift",
            "Resources/Info.plist",
        ]
        for file in files {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8).lowercased()
            for phrase in banned {
                XCTAssertFalse(text.contains(phrase), "\(file) contains “\(phrase)”")
            }
        }
        for permission in PermissionsManager.Permission.allCases {
            for phrase in banned {
                XCTAssertFalse(permission.why.lowercased().contains(phrase))
            }
        }
    }
}
