import XCTest
@testable import MurmurCore

/// When Murmur has a Dock icon.
///
/// The rule is one line and it guards two failures that are both invisible until they happen: a
/// Dock icon left behind after every window is closed, and a Settings window that loses its Dock
/// presence — and its place in Cmd-Tab — because the *Library* closed on top of it.
///
/// Pure, so both runners cover it. What neither covers is whether the policy is actually applied
/// at the right moments; that is `WindowPresenter`'s job and it is eyes-on.
final class LibraryActivationTests: XCTestCase {

    /// The whole point of FR-6: with nothing open, Murmur is a menu bar icon and nothing else.
    func testNothingOpenIsAccessory() {
        XCTAssertEqual(LibraryActivation.policy(forOpen: []), .accessory)
    }

    /// The Library is a document you read for twenty minutes. It needs Cmd-Tab, which needs
    /// `.regular`.
    func testTheLibraryOpenIsRegular() {
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.library]), .regular)
    }

    /// Both open: still regular, obviously — and this is the case the naive rule gets right by
    /// accident.
    func testTheLibraryAndSettingsTogetherAreRegular() {
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.library, .settings]), .regular)
    }

    /// **The case a "did the Library close?" rule gets wrong.** Closing the Library while Settings
    /// is still open must leave the app regular, or Settings loses its Dock icon and its place in
    /// Cmd-Tab while the user is in the middle of using it.
    func testSettingsLeftOpenKeepsTheDockIcon() {
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.settings]), .regular)
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.onboarding]), .regular)
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.settings, .onboarding]), .regular)
    }

    /// Stated as the rule rather than as four examples, so a fourth window added later cannot be
    /// forgotten here: any non-empty set is regular, and only the empty set is not.
    func testAnyOpenWindowMeansRegularAndOnlyAnEmptySetDoesNot() {
        for count in 1...MurmurWindow.allCases.count {
            for combination in combinations(of: MurmurWindow.allCases, taking: count) {
                XCTAssertEqual(
                    LibraryActivation.policy(forOpen: Set(combination)), .regular,
                    "\(combination.map(\.rawValue))"
                )
            }
        }
        XCTAssertEqual(LibraryActivation.policy(forOpen: Set()), .accessory)
    }

    /// "Show in Dock" is a floor: on, the app stays regular with every window closed.
    func testShowInDockIsAFloor() {
        XCTAssertEqual(LibraryActivation.policy(forOpen: [], showInDock: true), .regular)
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.library], showInDock: true), .regular)
        XCTAssertEqual(LibraryActivation.policy(forOpen: [], showInDock: false), .accessory)
    }

    /// **The whole table.** Every subset of normal windows, with the toggle off and on. Regular
    /// exactly when the toggle is on or the subset is non-empty; nothing else matters.
    func testEveryCombinationOfWindowsAndTheToggle() {
        for count in 0...MurmurWindow.allCases.count {
            for combination in combinations(of: MurmurWindow.allCases, taking: count) {
                let open = Set(combination)
                for showInDock in [false, true] {
                    let expected: ActivationPolicy =
                        showInDock || !open.isEmpty ? .regular : .accessory
                    XCTAssertEqual(
                        LibraryActivation.policy(forOpen: open, showInDock: showInDock), expected,
                        "\(combination.map(\.rawValue)) showInDock=\(showInDock)"
                    )
                }
            }
        }
    }

    /// Onboarding and Settings on their own earn the Dock icon — the bug was that only the
    /// Library ever asked. First launch is onboarding alone, with the toggle at its default (off).
    func testOnboardingOrSettingsAloneIsRegularWithTheToggleOff() {
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.onboarding], showInDock: false), .regular)
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.settings], showInDock: false), .regular)
    }

    /// The recording HUD and the meeting offer are non-activating panels: alone, or together, they
    /// never give Murmur a Dock icon, and alongside a window they change nothing.
    func testPanelsNeverEarnADockIcon() {
        let panels: [MurmurSurface] = [.recordingHUD, .meetingOffer]
        XCTAssertFalse(MurmurSurface.recordingHUD.countsForDock)
        XCTAssertFalse(MurmurSurface.meetingOffer.countsForDock)
        for window in MurmurWindow.allCases {
            XCTAssertTrue(MurmurSurface.window(window).countsForDock, window.rawValue)
        }
        for count in 0...panels.count {
            for chosen in combinations(of: panels, taking: count) {
                XCTAssertEqual(
                    LibraryActivation.policy(forOnScreen: Set(chosen), showInDock: false),
                    .accessory, "\(chosen)"
                )
                XCTAssertEqual(
                    LibraryActivation.policy(forOnScreen: Set(chosen), showInDock: true),
                    .regular, "\(chosen) with the toggle on"
                )
                for window in MurmurWindow.allCases {
                    XCTAssertEqual(
                        LibraryActivation.policy(
                            forOnScreen: Set(chosen + [.window(window)]), showInDock: false
                        ),
                        .regular, "\(chosen) + \(window.rawValue)"
                    )
                }
            }
        }
    }

    /// The window being shown is not yet visible when the policy is applied, so it must be counted
    /// explicitly or a Library opened alone (showInDock off) stays `.accessory`.
    func testTheWindowBeingOpenedCountsAsOpenBeforeItIsVisible() {
        let open = LibraryActivation.openSet(
            visible: [], minimised: [], closing: nil, opening: .library
        )
        XCTAssertEqual(open, [.library])
        XCTAssertEqual(LibraryActivation.policy(forOpen: open, showInDock: false), .regular)
    }

    /// And the closing window is still removed, so the last close returns to accessory.
    func testTheWindowBeingClosedIsExcluded() {
        let open = LibraryActivation.openSet(
            visible: [.library], minimised: [], closing: .library, opening: nil
        )
        XCTAssertEqual(LibraryActivation.policy(forOpen: open, showInDock: false), .accessory)
    }

    /// A minimised window is still open: it is in the Dock, waiting to come back.
    ///
    /// `NSWindow.isVisible` is false for a miniaturised window, so a set built from visibility
    /// alone drops it. The case that strands it: the Library minimised, Settings open, close
    /// Settings — the app goes `.accessory` and the minimised Library loses its Dock tile.
    func testAMinimisedWindowCountsAsOpen() {
        let alone = LibraryActivation.openSet(
            visible: [], minimised: [.library], closing: nil, opening: nil
        )
        XCTAssertEqual(alone, [.library])
        XCTAssertEqual(LibraryActivation.policy(forOpen: alone, showInDock: false), .regular)

        let closingSettings = LibraryActivation.openSet(
            visible: [.settings], minimised: [.library], closing: .settings, opening: nil
        )
        XCTAssertEqual(closingSettings, [.library])
        XCTAssertEqual(
            LibraryActivation.policy(forOpen: closingSettings, showInDock: false), .regular
        )
    }

    // MARK: - Clicking the Dock icon

    /// With nothing visible and nothing minimised (reachable when "Show in Dock" is on), a Dock or
    /// Launchpad click opens the Library — the app's main window.
    func testAReopenWithNothingOpenShowsTheLibrary() {
        XCTAssertEqual(
            LibraryActivation.windowToReopen(hasVisibleWindows: false, minimised: []),
            .library
        )
        XCTAssertEqual(
            LibraryActivation.windowToReopen(
                hasVisibleWindows: false, minimised: [], hasCompletedOnboarding: true
            ),
            .library
        )
    }

    /// Unless onboarding is unfinished: then the click resumes onboarding, since the Library has
    /// nothing to show a Mac that is not set up yet.
    func testAReopenWithNothingOpenBeforeOnboardingShowsOnboarding() {
        XCTAssertEqual(
            LibraryActivation.windowToReopen(
                hasVisibleWindows: false, minimised: [], hasCompletedOnboarding: false
            ),
            .onboarding
        )
    }

    /// **The case this exists for.** The Library minimised, then the Dock icon clicked to get it
    /// back: it must come back, rather than onboarding appearing on top of it.
    func testAReopenWithTheLibraryMinimisedShowsTheLibrary() {
        XCTAssertEqual(
            LibraryActivation.windowToReopen(hasVisibleWindows: false, minimised: [.library]),
            .library
        )
        XCTAssertEqual(
            LibraryActivation.windowToReopen(
                hasVisibleWindows: false, minimised: [.settings, .library]
            ),
            .library
        )
    }

    /// Any other minimised window comes back too, rather than onboarding being drawn over it.
    func testAReopenWithOnlySettingsMinimisedShowsSettings() {
        XCTAssertEqual(
            LibraryActivation.windowToReopen(hasVisibleWindows: false, minimised: [.settings]),
            .settings
        )
    }

    /// Something already on screen: the click is a plain activation and nothing new is shown.
    func testAReopenWithAVisibleWindowShowsNothing() {
        XCTAssertNil(LibraryActivation.windowToReopen(hasVisibleWindows: true, minimised: []))
        XCTAssertNil(
            LibraryActivation.windowToReopen(hasVisibleWindows: true, minimised: [.library])
        )
    }

    private func combinations<T>(of items: [T], taking count: Int) -> [[T]] {
        guard count > 0 else { return [[]] }
        guard let first = items.first else { return [] }
        let rest = Array(items.dropFirst())
        return combinations(of: rest, taking: count - 1).map { [first] + $0 }
            + combinations(of: rest, taking: count)
    }
}
