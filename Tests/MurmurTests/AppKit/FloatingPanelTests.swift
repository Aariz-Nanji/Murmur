import AppKit
import SwiftUI
import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// The dictation HUD and the floating meeting offer.
///
/// Lives in `AppKit/` because it hosts SwiftUI views, which the bundled harness cannot.
@MainActor
final class FloatingPanelTests: XCTestCase {

    // MARK: - Finding 8: the HUD

    private func hudSize(_ presentation: HUDModel.Presentation) -> CGSize {
        let model = HUDModel()
        model.apply(presentation, level: 0, elapsed: 0)
        return NSHostingView(rootView: HUDContentView(model: model)).fittingSize
    }

    /// The bug: `.fixedSize()` after `.frame(maxWidth: 240)` asked for the whole message on one
    /// line, so a long error was cut off at the panel's edge instead of wrapping.
    func testALongErrorWrapsOntoASecondLineInsteadOfClipping() {
        let short = hudSize(.error("Mic unavailable"))
        let long = hudSize(.error(
            "Murmur couldn't use the microphone. Another app may be using it, or it was unplugged. Check Sound in System Settings."
        ))
        XCTAssertGreaterThan(long.height, short.height, "a long error should take a second line")
        XCTAssertLessThanOrEqual(long.width, RecordingHUDController.windowWidth)
    }

    /// The pill takes no clicks, so it must not say "tap to stop" as if it could be clicked.
    func testHandsFreeSaysWhichKeyStopsIt() {
        XCTAssertEqual(HUDContentView.toggleHint(hotkey: "Right ⌥"), "tap Right ⌥ to stop")
        XCTAssertNotEqual(HUDContentView.toggleHint(hotkey: "Right ⌥"), "tap to stop")
    }

}
