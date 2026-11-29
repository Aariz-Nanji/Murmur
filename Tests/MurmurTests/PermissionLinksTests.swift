import Foundation
import XCTest
@testable import MurmurCore

/// "Take me there": which System Settings URL each permission opens on each macOS, the fallback
/// when one is refused, and which buttons each permission state shows.
///
/// Nothing here opens System Settings or reads TCC except the polling test, whose
/// `PermissionsManager` only preflights (never prompts).
@MainActor
final class PermissionLinksTests: XCTestCase {

    private func os(_ major: Int, _ minor: Int = 0) -> OperatingSystemVersion {
        OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
    }

    /// A provider with a fixed answer per permission, standing in for TCC.
    private final class FakeProvider: PermissionStateProviding {
        var conditions: [PrivacyPane: PermissionCondition]
        init(_ conditions: [PrivacyPane: PermissionCondition]) { self.conditions = conditions }
        func condition(of pane: PrivacyPane) -> PermissionCondition { conditions[pane] ?? .notAllowed }
    }

    // MARK: - URL mapping

    func testEachPaneOpensItsOwnAnchorFirst() {
        let expected: [PrivacyPane: String] = [
            .microphone: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
            .accessibility: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            .inputMonitoring: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent",
            .screenRecording: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
        ]
        for version in [os(14), os(15), os(26), os(27)] {
            for pane in PrivacyPane.allCases {
                XCTAssertEqual(SystemSettingsLink.url(for: pane, on: version).absoluteString, expected[pane],
                               "\(pane) on macOS \(version.majorVersion)")
            }
        }
    }

    /// From macOS 13 the System Settings extension form is the fallback, then Privacy & Security.
    func testFallbackOrderOnSupportedVersions() {
        for version in [os(14), os(14, 6), os(15), os(26), os(27)] {
            XCTAssertEqual(SystemSettingsLink.candidates(for: .inputMonitoring, on: version).map(\.absoluteString), [
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent",
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent",
                "x-apple.systempreferences:com.apple.preference.security",
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
            ])
        }
    }

    /// Before macOS 13 there is no System Settings extension to name.
    func testBeforeVenturaOnlyTheOldFormIsTried() {
        XCTAssertEqual(SystemSettingsLink.candidates(for: .microphone, on: os(12)).map(\.absoluteString), [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
            "x-apple.systempreferences:com.apple.preference.security",
        ])
    }

    func testRootOnlyWhenNoPane() {
        XCTAssertEqual(SystemSettingsLink.candidates(for: nil, on: os(14)).map(\.absoluteString), [
            "x-apple.systempreferences:com.apple.preference.security",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
        ])
    }

    func testTheExistingLinksAreTheCentralOnes() {
        for permission in PermissionsManager.Permission.allCases {
            XCTAssertEqual(permission.settingsURL, SystemSettingsLink.url(for: permission.pane))
        }
        XCTAssertEqual(MicrophoneSettingsLink.url, SystemSettingsLink.url(for: .microphone))
        XCTAssertEqual(PermissionsManager.Permission.accessibility.pane, .accessibility)
        XCTAssertEqual(PermissionsManager.Permission.inputMonitoring.pane, .inputMonitoring)
    }

    func testTCCServiceNames() {
        XCTAssertEqual(PrivacyPane.allCases.map(\.tccService),
                       ["Microphone", "Accessibility", "ListenEvent", "ScreenCapture"])
    }

    // MARK: - Opening, with fallback

    func testOpenStopsAtTheFirstURLThatOpens() {
        var tried: [String] = []
        let opened = SystemSettingsLink.open(.screenRecording, on: os(14)) { url in
            tried.append(url.absoluteString)
            return true
        }
        XCTAssertEqual(tried, ["x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"])
        XCTAssertEqual(opened?.absoluteString, tried.first)
    }

    func testARefusedPaneFallsBackToTheNewFormThenTheRoot() {
        var tried: [String] = []
        let opened = SystemSettingsLink.open(.accessibility, on: os(15)) { url in
            tried.append(url.absoluteString)
            return !url.absoluteString.contains("?")
        }
        XCTAssertEqual(tried.count, 3)
        XCTAssertEqual(opened?.absoluteString, "x-apple.systempreferences:com.apple.preference.security")
    }

    func testNothingOpensReturnsNil() {
        var count = 0
        XCTAssertNil(SystemSettingsLink.open(.microphone, on: os(27)) { _ in count += 1; return false })
        XCTAssertEqual(count, 4)
    }

    // MARK: - Pane names

    func testPaneNamesFollowTheOS() {
        XCTAssertEqual(PrivacyPane.accessibility.systemSettingsName(on: os(14)), "Accessibility")
        XCTAssertEqual(PrivacyPane.accessibility.systemSettingsName(on: os(26)), "Accessibility")
        XCTAssertEqual(PrivacyPane.accessibility.systemSettingsName(on: os(27)), "Device Control and Data Access")
        XCTAssertEqual(PrivacyPane.screenRecording.systemSettingsName(on: os(14)), "Screen Recording")
        XCTAssertEqual(PrivacyPane.screenRecording.systemSettingsName(on: os(15)), "Screen & System Audio Recording")
        XCTAssertEqual(PrivacyPane.inputMonitoring.systemSettingsName(on: os(27)), "Input Monitoring")
        XCTAssertEqual(PrivacyPane.microphone.systemSettingsName(on: os(27)), "Microphone")
    }

    // MARK: - State to buttons

    func testTheButtonIsLabelledExactly() {
        XCTAssertEqual(PermissionAction.takeMeThere.title, "Take me there")
        for pane in PrivacyPane.allCases {
            XCTAssertEqual(PermissionAction.takeMeThere.title(for: pane), "Take me there")
        }
        XCTAssertEqual(PermissionAction.quitAndReopen.title, "Quit & Reopen Murmur")
        XCTAssertEqual(PermissionAction.askSystem.title(for: .inputMonitoring), "Allow Input Monitoring")
        // Onboarding's denied-microphone button is the same button.
        XCTAssertEqual(MicrophoneStepAction.openSystemSettings.title, "Take me there")
    }

    func testAllowedAndRestrictedShowNoButton() {
        for pane in PrivacyPane.allCases {
            XCTAssertEqual(PermissionRowModel.actions(for: pane, condition: .allowed), [])
            XCTAssertEqual(PermissionRowModel.actions(for: pane, condition: .restricted), [])
        }
    }

    func testNotAllowedShowsTakeMeThere() {
        for pane in PrivacyPane.allCases {
            XCTAssertEqual(PermissionRowModel.actions(for: pane, condition: .notAllowed), [.takeMeThere])
        }
    }

    /// A microphone that was never asked is asked, not sent to a list Murmur isn't in yet.
    func testNeverAskedMicrophoneAsksAndDoesNotSendToSettings() {
        XCTAssertEqual(PermissionRowModel.actions(for: .microphone, condition: .notAsked), [.askSystem])
        XCTAssertEqual(PermissionRowModel.actions(for: .inputMonitoring, condition: .notAsked),
                       [.askSystem, .takeMeThere])
    }

    /// Granted but not live yet: Quit & Reopen, never a pretend "Allowed".
    func testNeedsRestartOffersQuitAndReopenOnly() {
        let row = PermissionRowModel(pane: .screenRecording, condition: .needsRestart)
        XCTAssertEqual(row.actions, [.quitAndReopen])
        XCTAssertEqual(row.statusText, "Needs restart")
        XCTAssertFalse(row.condition.isEffective)
    }

    func testStatusWords() {
        XCTAssertEqual(PermissionCondition.allowed.statusText, "Allowed")
        XCTAssertEqual(PermissionCondition.notAllowed.statusText, "Not allowed")
        XCTAssertEqual(PermissionCondition.notAsked.statusText, "Not allowed")
        XCTAssertEqual(PermissionCondition.needsRestart.statusText, "Needs restart")
    }

    func testRowsFromAFakeProviderFollowItsState() {
        let provider = FakeProvider([
            .microphone: .notAllowed,
            .accessibility: .allowed,
            .inputMonitoring: .notAsked,
            .screenRecording: .needsRestart,
        ])
        var rows = PermissionRowModel.all(from: provider)
        XCTAssertEqual(rows.map(\.pane), [.microphone, .accessibility, .inputMonitoring, .screenRecording])
        XCTAssertEqual(rows.map(\.statusText), ["Not allowed", "Allowed", "Not allowed", "Needs restart"])
        XCTAssertEqual(rows.map(\.actions), [[.takeMeThere], [], [.askSystem, .takeMeThere], [.quitAndReopen]])

        // The user comes back from System Settings: the next read draws the new state.
        provider.conditions[.microphone] = .allowed
        provider.conditions[.screenRecording] = .allowed
        rows = PermissionRowModel.all(from: provider)
        XCTAssertEqual(rows[0].actions, [])
        XCTAssertEqual(rows[3].statusText, "Allowed")
    }

    // MARK: - What macOS reports, mapped

    private func condition(
        _ pane: PrivacyPane,
        microphone: MicrophoneAccess = .granted,
        accessibility: PermissionsManager.Status = .granted,
        inputMonitoring: PermissionsManager.Status = .granted,
        screen: Bool = true,
        screenNeedsRelaunch: Bool = false
    ) -> PermissionCondition {
        PermissionsManager.condition(
            of: pane, microphone: microphone, accessibility: accessibility,
            inputMonitoring: inputMonitoring, screenRecording: screen,
            screenRecordingNeedsRelaunch: screenNeedsRelaunch
        )
    }

    func testMicrophoneConditions() {
        XCTAssertEqual(condition(.microphone, microphone: .granted), .allowed)
        XCTAssertEqual(condition(.microphone, microphone: .notDetermined), .notAsked)
        XCTAssertEqual(condition(.microphone, microphone: .denied), .notAllowed)
        XCTAssertEqual(condition(.microphone, microphone: .restricted), .restricted)
    }

    func testAccessibilityAndInputMonitoringConditions() {
        XCTAssertEqual(condition(.accessibility, accessibility: .denied), .notAllowed)
        XCTAssertEqual(condition(.accessibility, accessibility: .granted), .allowed)
        XCTAssertEqual(condition(.inputMonitoring, inputMonitoring: .notDetermined), .notAsked)
        XCTAssertEqual(condition(.inputMonitoring, inputMonitoring: .denied), .notAllowed)
        XCTAssertEqual(condition(.inputMonitoring, inputMonitoring: .granted), .allowed)
    }

    func testScreenRecordingGrantedMidSessionNeedsRestart() {
        XCTAssertEqual(condition(.screenRecording, screen: false), .notAllowed)
        XCTAssertEqual(condition(.screenRecording, screen: true, screenNeedsRelaunch: true), .needsRestart)
        XCTAssertEqual(condition(.screenRecording, screen: true, screenNeedsRelaunch: false), .allowed)
    }

    // MARK: - Polling and relaunch

    /// Onboarding and Settings can both be open; closing one must not stop the other's poll.
    func testPollingIsCountedPerView() {
        let permissions = PermissionsManager(log: PermissionsManager.silent)
        permissions.startPolling()
        permissions.startPolling()
        permissions.stopPolling()
        XCTAssertTrue(permissions.isPolling)
        permissions.stopPolling()
        XCTAssertFalse(permissions.isPolling)
        permissions.stopPolling()
        XCTAssertFalse(permissions.isPolling)
    }

    func testRelaunchHelperWaitsForThisProcessThenOpensTheApp() {
        let args = PermissionsManager.relaunchArguments(pid: 4242, appPath: "/tmp/Murmur.app")
        XCTAssertEqual(args.first, "-c")
        XCTAssertEqual(Array(args.dropFirst(2)), ["murmur-relaunch", "4242", "/tmp/Murmur.app", "150"])
        XCTAssertTrue(args[1].contains("kill -0"))
        XCTAssertTrue(args[1].contains("exec /usr/bin/open \"$2\""))
    }

    /// The helper gives up, without opening anything, if Murmur doesn't quit in time.
    func testRelaunchHelperGivesUpWhileThePidLives() throws {
        var args = PermissionsManager.relaunchArguments(
            pid: ProcessInfo.processInfo.processIdentifier, appPath: "/nonexistent/Murmur.app")
        args[args.count - 1] = "2"
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = args
        try helper.run()
        helper.waitUntilExit()
        XCTAssertEqual(helper.terminationStatus, 1)
    }
}
