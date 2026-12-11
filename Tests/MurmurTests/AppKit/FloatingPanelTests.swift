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

    // MARK: - Finding 23: HUD Top right position and non-spinner Transcribing glyph

    func testHUDPositionIncludesTopRight() {
        XCTAssertTrue(HUDPosition.allCases.contains(.topRight))
        XCTAssertEqual(HUDPosition.topRight.displayName, "Top right")
    }

    func testHUDTopRightPositionsNearUpperRightCorner() {
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 340, height: 84)
        let topRight = RecordingHUDController.origin(for: .topRight, in: frame, size: size)
        let topCenter = RecordingHUDController.origin(for: .topCenter, in: frame, size: size)
        let bottomRight = RecordingHUDController.origin(for: .bottomRight, in: frame, size: size)

        XCTAssertEqual(topRight, CGPoint(x: 1440 - 340 - 16, y: 900 - 84 - 16))
        XCTAssertGreaterThan(topRight.x, topCenter.x)
        XCTAssertGreaterThan(topRight.y, topCenter.y)
        XCTAssertGreaterThan(topRight.y, bottomRight.y)
    }

    func testHUDPositionsOnNonzeroOriginDisplay() {
        // Secondary display to the left and shifted vertically.
        let frame = CGRect(x: -1440, y: 120, width: 1440, height: 875)
        let size = CGSize(width: 340, height: 84)

        XCTAssertEqual(
            RecordingHUDController.origin(for: .topRight, in: frame, size: size),
            CGPoint(x: frame.maxX - size.width - 16, y: frame.maxY - size.height - 16)
        )
        XCTAssertEqual(
            RecordingHUDController.origin(for: .bottomCenter, in: frame, size: size),
            CGPoint(x: frame.midX - size.width / 2, y: frame.minY + 120)
        )
        XCTAssertEqual(
            RecordingHUDController.origin(for: .topCenter, in: frame, size: size),
            CGPoint(x: frame.midX - size.width / 2, y: frame.maxY - 120 - size.height)
        )
        XCTAssertEqual(
            RecordingHUDController.origin(for: .bottomRight, in: frame, size: size),
            CGPoint(x: frame.maxX - size.width - 32, y: frame.minY + 120)
        )
    }

    func testHUDTopRightOnNotchReducedVisibleFrame() {
        // 14" MacBook Pro visibleFrame below a 37pt notch menu bar and above a 72pt Dock.
        let visibleFrame = CGRect(x: 0, y: 72, width: 1512, height: 873)
        let size = CGSize(width: 340, height: 84)

        let origin = RecordingHUDController.origin(for: .topRight, in: visibleFrame, size: size)
        XCTAssertEqual(origin, CGPoint(x: 1512 - 340 - 16, y: 945 - 84 - 16))
        XCTAssertTrue(visibleFrame.contains(CGRect(origin: origin, size: size)))
    }

    func testTranscribingHUDUsesStaticWaveformGlyphAndFitsInPanel() {
        XCTAssertEqual(HUDContentView.transcribingSymbol, "waveform")
        let size = hudSize(.transcribing)
        XCTAssertGreaterThan(size.width, 0)
        XCTAssertLessThanOrEqual(size.width, RecordingHUDController.windowWidth)
    }

    // MARK: - Finding 6: the offer's countdown and announcement

    /// The bug: under Reduce Motion the words said "Closes in 30 s" for the whole 30 seconds.
    func testTheCountdownCountsDown() {
        let shown = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(MeetingPromptView.secondsLeft(of: 30, shownAt: shown, now: shown), 30)
        XCTAssertEqual(MeetingPromptView.secondsLeft(of: 30, shownAt: shown, now: shown + 4.2), 26)
        XCTAssertEqual(MeetingPromptView.secondsLeft(of: 30, shownAt: shown, now: shown + 29.5), 1)
        XCTAssertEqual(MeetingPromptView.secondsLeft(of: 30, shownAt: shown, now: shown + 45), 0)
        XCTAssertEqual(MeetingPromptView.countdownText(26), "Closes in 26 s")
        XCTAssertEqual(MeetingPromptView.countdownLabel(26), "Closes in 26 seconds if you do nothing")
    }

    /// VoiceOver hears the offer when it appears, and where to answer it from the keyboard.
    func testTheOfferIsAnnouncedWithWhereToAnswerIt() {
        let offer = MeetingPromptController.Presentation(
            title: "Zoom meeting started", body: "Record it and write up notes?",
            actions: [.record, .notNow], kind: .offer, expiresAfter: 30
        )
        let text = MeetingPromptPanelController.announcement(for: offer)
        XCTAssertTrue(text.hasPrefix("Zoom meeting started. Record it and write up notes?"))
        XCTAssertTrue(text.contains("menu bar"), text)

        let problem = MeetingPromptController.Presentation(title: "No room", body: "Free some space.", actions: [.dismiss])
        XCTAssertTrue(MeetingPromptPanelController.announcement(for: problem).hasPrefix("No room. Free some space."))
    }
}
