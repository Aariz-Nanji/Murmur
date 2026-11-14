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

    /// The window being shown is not yet visible when the policy is applied, so it must be counted
    /// explicitly or a Library opened alone (showInDock off) stays `.accessory`.
    func testTheWindowBeingOpenedCountsAsOpenBeforeItIsVisible() {
        let open = LibraryActivation.openSet(visible: [], closing: nil, opening: .library)
        XCTAssertEqual(open, [.library])
        XCTAssertEqual(LibraryActivation.policy(forOpen: open, showInDock: false), .regular)
    }

    /// And the closing window is still removed, so the last close returns to accessory.
    func testTheWindowBeingClosedIsExcluded() {
        let open = LibraryActivation.openSet(visible: [.library], closing: .library, opening: nil)
        XCTAssertEqual(LibraryActivation.policy(forOpen: open, showInDock: false), .accessory)
    }

    private func combinations<T>(of items: [T], taking count: Int) -> [[T]] {
        guard count > 0 else { return [[]] }
        guard let first = items.first else { return [] }
        let rest = Array(items.dropFirst())
        return combinations(of: rest, taking: count - 1).map { [first] + $0 }
            + combinations(of: rest, taking: count)
    }
}
