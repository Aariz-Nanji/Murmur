import AVFoundation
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
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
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
