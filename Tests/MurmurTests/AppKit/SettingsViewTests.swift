import AppKit
import CoreGraphics
import SwiftUI
import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// Unit tests for the Settings window's tab consolidation, custom shortcut validation, and
/// dictation mode guardrails (`SettingsView.swift`).
@MainActor
final class SettingsViewTests: XCTestCase {

    // MARK: - SettingsTab consolidation and keyboard stepping

    func testSettingsTabConsolidatesToFiveTabs() {
        XCTAssertEqual(SettingsTab.allCases, [
            .general, .dictation, .recording, .permissions, .syncAndDrive,
        ])
        XCTAssertEqual(SettingsTab.allCases.map(\.title), [
            "General", "Dictation", "Recording", "Permissions", "Sync & Drive",
        ])
    }

    func testLegacySettingsTabAliasesRouteToConsolidatedTabs() {
        XCTAssertEqual(SettingsTab.speechModel, .dictation)
        XCTAssertEqual(SettingsTab.thisMac, .syncAndDrive)
        XCTAssertEqual(SettingsTab.drive, .syncAndDrive)
        XCTAssertEqual(SettingsTab.advanced, .general)
    }

    func testSettingsTabSteppedMovesAndClampsAtEnds() {
        XCTAssertEqual(SettingsTab.general.stepped(by: -1), .general)
        XCTAssertEqual(SettingsTab.general.stepped(by: 1), .dictation)
        XCTAssertEqual(SettingsTab.dictation.stepped(by: 1), .recording)
        XCTAssertEqual(SettingsTab.recording.stepped(by: -1), .dictation)
        XCTAssertEqual(SettingsTab.syncAndDrive.stepped(by: 1), .syncAndDrive)
        XCTAssertEqual(SettingsTab.syncAndDrive.stepped(by: -1), .permissions)
    }

    // MARK: - Custom dictation shortcut validation

    func testEscapeWithNoModifiersCancelsShortcutRecording() {
        XCTAssertEqual(
            DictationShortcutValidator.evaluate(keyCode: HotkeyConfig.escapeKeyCode, modifiers: 0),
            .cancel
        )
    }

    func testBareLetterKeyIsRejected() {
        let outcome = DictationShortcutValidator.evaluate(keyCode: 0x00, modifiers: 0)
        XCTAssertEqual(outcome, .reject(reason: DictationShortcutValidator.rejectBareKeyMessage))
    }

    func testShiftOnlyLetterKeyIsRejected() {
        let shift = CGEventFlags.maskShift.rawValue
        let outcome = DictationShortcutValidator.evaluate(keyCode: 0x00, modifiers: shift)
        XCTAssertEqual(outcome, .reject(reason: DictationShortcutValidator.rejectBareKeyMessage))
    }

    func testModifiedKeyIsAccepted() {
        let mods = CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        XCTAssertEqual(
            DictationShortcutValidator.evaluate(keyCode: 0x02, modifiers: mods),
            .accept(keyCode: 0x02, modifiers: mods)
        )
    }

    func testBareFunctionKeyIsAccepted() {
        let f5: UInt16 = 0x60
        let f12: UInt16 = 0x6F
        XCTAssertEqual(
            DictationShortcutValidator.evaluate(keyCode: f5, modifiers: 0),
            .accept(keyCode: f5, modifiers: 0)
        )
        XCTAssertEqual(
            DictationShortcutValidator.evaluate(keyCode: f12, modifiers: 0),
            .accept(keyCode: f12, modifiers: 0)
        )
    }

    // MARK: - Dictation modes policy

    func testCannotTurnOffLastActiveDictationMode() {
        let holdOff = DictationModesPolicy.settingHold(false, currentHold: true, currentToggle: false)
        XCTAssertTrue(holdOff.hold)
        XCTAssertFalse(holdOff.toggle)
        XCTAssertEqual(holdOff.note, DictationModesPolicy.keptOneActiveNote)

        let toggleOff = DictationModesPolicy.settingToggle(false, currentHold: false, currentToggle: true)
        XCTAssertFalse(toggleOff.hold)
        XCTAssertTrue(toggleOff.toggle)
        XCTAssertEqual(toggleOff.note, DictationModesPolicy.keptOneActiveNote)
    }

    func testCanTurnOffOneModeWhenOtherIsActive() {
        let holdOff = DictationModesPolicy.settingHold(false, currentHold: true, currentToggle: true)
        XCTAssertFalse(holdOff.hold)
        XCTAssertTrue(holdOff.toggle)
        XCTAssertNil(holdOff.note)

        let toggleOff = DictationModesPolicy.settingToggle(false, currentHold: true, currentToggle: true)
        XCTAssertTrue(toggleOff.hold)
        XCTAssertFalse(toggleOff.toggle)
        XCTAssertNil(toggleOff.note)
    }

    func testCanTurnOnEitherModeWhenBothWereOff() {
        let holdOn = DictationModesPolicy.settingHold(true, currentHold: false, currentToggle: false)
        XCTAssertTrue(holdOn.hold)
        XCTAssertFalse(holdOn.toggle)
        XCTAssertNil(holdOn.note)

        let toggleOn = DictationModesPolicy.settingToggle(true, currentHold: false, currentToggle: false)
        XCTAssertFalse(toggleOn.hold)
        XCTAssertTrue(toggleOn.toggle)
        XCTAssertNil(toggleOn.note)
    }

    // MARK: - Escape is reserved in every variant

    /// HotkeyManager treats keycode 53 as Escape before it looks at the configured shortcut, so a
    /// shortcut on ⌘Esc, ⌥Esc, ⌃Esc or ⇧Esc would be saved and then never fire.
    func testModifiedEscapeIsRejectedAsReserved() {
        let variants: [UInt64] = [
            CGEventFlags.maskCommand.rawValue,
            CGEventFlags.maskAlternate.rawValue,
            CGEventFlags.maskControl.rawValue,
            CGEventFlags.maskShift.rawValue,
            CGEventFlags.maskCommand.rawValue | CGEventFlags.maskShift.rawValue,
        ]
        for modifiers in variants {
            XCTAssertEqual(
                DictationShortcutValidator.evaluate(keyCode: HotkeyConfig.escapeKeyCode, modifiers: modifiers),
                .reject(reason: DictationShortcutValidator.escapeReservedMessage),
                "modifiers \(modifiers)"
            )
        }
    }

    // MARK: - Drive section follows this Mac's enrolment

    private static let account = GoogleConnection(
        status: .active, email: "student@example.com", connectedAt: Date(timeIntervalSince1970: 0),
        defaultFolder: nil
    )

    /// The Drive section stays mounted under "Connect this Mac" in Sync & Drive. After the Mac is
    /// disconnected, the shared model can still hold the old account (or a reply that lands
    /// late); the section must draw "not enrolled", not that account.
    func testDriveSectionShowsNotEnrolledOnceTheMacIsDisconnected() {
        XCTAssertEqual(
            DriveSettingsPresentation.connection(.connected(Self.account), isEnrolled: false),
            .notEnrolled
        )
        XCTAssertEqual(
            DriveSettingsPresentation.connection(.needsReconnect(Self.account), isEnrolled: false),
            .notEnrolled
        )
    }

    /// Just enrolled: a "not enrolled" answer from before is stale, so the section shows it is
    /// checking until the refresh tied to the new enrolment answers.
    func testDriveSectionDiscardsNotEnrolledOnceTheMacIsConnected() {
        XCTAssertEqual(DriveSettingsPresentation.connection(.notEnrolled, isEnrolled: true), .loading)
        XCTAssertEqual(
            DriveSettingsPresentation.connection(.connected(Self.account), isEnrolled: true),
            .connected(Self.account)
        )
    }

    /// The design snapshots pass no enrolment; the model is drawn as it is.
    func testDriveSectionWithUnknownEnrolmentDrawsTheModel() {
        XCTAssertEqual(DriveSettingsPresentation.connection(.notEnrolled, isEnrolled: nil), .notEnrolled)
        XCTAssertEqual(
            DriveSettingsPresentation.connection(.connected(Self.account), isEnrolled: nil),
            .connected(Self.account)
        )
    }

    // MARK: - Onboarding relaunch for Accessibility and Input Monitoring

    /// Granted, but rebuilding the event tap failed: macOS often applies the permission only to a
    /// fresh process, so Quit & Reopen is the way on and must be shown.
    func testRelaunchShowsWhenGrantedButListenerUnavailable() {
        XCTAssertTrue(OnboardingRelaunchPolicy.showsRelaunch(
            permissionGranted: true, hotkeyPermissionsGranted: true, listenerRunning: false, needsRelaunch: false
        ))
        XCTAssertTrue(OnboardingRelaunchPolicy.showsRelaunch(
            permissionGranted: true, hotkeyPermissionsGranted: true, listenerRunning: false, needsRelaunch: true
        ))
    }

    func testRelaunchHiddenWhenGrantedAndListening() {
        XCTAssertFalse(OnboardingRelaunchPolicy.showsRelaunch(
            permissionGranted: true, hotkeyPermissionsGranted: true, listenerRunning: true, needsRelaunch: true
        ))
    }

    /// Accessibility granted with Input Monitoring still off: the tap cannot start yet and a
    /// relaunch would not change that, so the next step is the next permission, not a relaunch.
    func testRelaunchHiddenWhileTheOtherHotkeyPermissionIsMissing() {
        XCTAssertFalse(OnboardingRelaunchPolicy.showsRelaunch(
            permissionGranted: true, hotkeyPermissionsGranted: false, listenerRunning: false, needsRelaunch: true
        ))
    }

    func testRelaunchWhileNotGrantedFollowsNeedsRelaunch() {
        XCTAssertTrue(OnboardingRelaunchPolicy.showsRelaunch(
            permissionGranted: false, hotkeyPermissionsGranted: false, listenerRunning: false, needsRelaunch: true
        ))
        XCTAssertFalse(OnboardingRelaunchPolicy.showsRelaunch(
            permissionGranted: false, hotkeyPermissionsGranted: false, listenerRunning: false, needsRelaunch: false
        ))
    }

    // MARK: - Re-download copy

    /// `ModelManager.redownload()` deletes every compiled model directory and the download size
    /// depends on the engine, so the confirmation says "every" and names no fixed size.
    func testRedownloadCopyDescribesEveryModelAndNoFixedSize() {
        let message = SpeechModelText.redownloadMessage(onDisk: "1.2 GB")
        XCTAssertTrue(message.contains("every speech model"))
        XCTAssertTrue(message.contains("1.2 GB on disk"))
        XCTAssertFalse(message.contains("600 MB"))
        XCTAssertFalse(SpeechModelText.redownloadTitle.contains("600"))
    }

    // MARK: - Finding 22: Settings titlebar and connected This Mac rows

    func testSettingsWindowTitleSyncUpdatesHostingWindowTitle() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = "Murmur Settings"

        let titleView = SettingsWindowTitleSync.TitleView(title: SettingsTab.recording.title)
        window.contentView = titleView
        XCTAssertEqual(window.title, "Recording")

        titleView.title = SettingsTab.syncAndDrive.title
        titleView.apply()
        XCTAssertEqual(window.title, "Sync & Drive")
    }

    func testAccountSettingsWaitingSummaryFormatting() {
        XCTAssertEqual(AccountSettingsPresentation.waitingSummary(count: 0), "None")
        XCTAssertEqual(AccountSettingsPresentation.waitingSummary(count: 1), "1 class")
        XCTAssertEqual(AccountSettingsPresentation.waitingSummary(count: 3), "3 classes")
    }

    func testTrimmedDeviceNameRejectsBlankAndTrimsWhitespace() {
        XCTAssertNil(AccountSettingsPresentation.trimmedDeviceName(""))
        XCTAssertNil(AccountSettingsPresentation.trimmedDeviceName("   "))
        XCTAssertNil(AccountSettingsPresentation.trimmedDeviceName(" \t\n "))
        XCTAssertEqual(AccountSettingsPresentation.trimmedDeviceName("  Study MacBook  "), "Study MacBook")
    }

    func testConnectedDeviceNamePrefersStoredNameAndFallsBackToSystemName() {
        XCTAssertEqual(
            AccountSettingsPresentation.connectedDeviceName(stored: "Study MacBook", systemName: "MacBook Pro"),
            "Study MacBook"
        )
        XCTAssertEqual(
            AccountSettingsPresentation.connectedDeviceName(stored: nil, systemName: "MacBook Pro"),
            "MacBook Pro"
        )
        XCTAssertEqual(
            AccountSettingsPresentation.connectedDeviceName(stored: "   ", systemName: "MacBook Pro"),
            "MacBook Pro"
        )
        XCTAssertEqual(
            AccountSettingsPresentation.connectedDeviceName(stored: nil, systemName: nil),
            "Mac"
        )
    }

    func testEnrolledDeviceNamePersistsInAppSettingsWithSafeNilDefault() {
        let suite = "com.murmur.tests.enrolledDeviceName.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertNil(settings.enrolledDeviceName)

        settings.enrolledDeviceName = "  Study MacBook  "
        XCTAssertEqual(settings.enrolledDeviceName, "Study MacBook")

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.enrolledDeviceName, "Study MacBook")

        reloaded.enrolledDeviceName = nil
        XCTAssertNil(AppSettings(defaults: defaults).enrolledDeviceName)
    }

    // MARK: - Review item 1: DownloadBar keeps native determinate progress semantics

    func testDownloadBarKeepsStableLabelClampsFractionAndRendersAtFivePoints() {
        XCTAssertEqual(DownloadBar.defaultLabel, "Speech model download")
        XCTAssertEqual(DownloadBar.clampedFraction(-0.2), 0)
        XCTAssertEqual(DownloadBar.clampedFraction(0.42), 0.42, accuracy: 0.0001)
        XCTAssertEqual(DownloadBar.clampedFraction(1.4), 1)

        let bar = DownloadBar(fraction: 0.42)
        XCTAssertEqual(bar.label, "Speech model download")
        let hosting = NSHostingView(rootView: bar.frame(width: 240))
        XCTAssertEqual(hosting.fittingSize.height, 5, accuracy: 0.5)
    }
}
