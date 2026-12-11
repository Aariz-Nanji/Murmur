import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// The offer as the menu-bar popover answers it: which offer a click belongs to, the deadline it
/// shows and can extend, and when a manual Start has to wait.
@MainActor
final class MeetingPromptFollowUpTests: XCTestCase {

    private var starts = 0

    private func makeController(timeout: TimeInterval = 30) -> MeetingPromptController {
        let controller = MeetingPromptController(timeout: timeout, diskSpace: {
            DiskSpaceGuard(bytesPerSecond: DiskSpaceGuard.meetingBytesPerSecond, provider: { 100_000_000_000 })
        })
        controller.onStartRecording = { [weak self] _ in self?.starts += 1 }
        return controller
    }

    // MARK: - A click belongs to the offer it was drawn from

    /// The bug: the popover kept the `Presentation` it drew and compared values at click time. An
    /// offer for the same app a moment later is an *equal* value, so a click meant for the first
    /// one was taken as an answer to the second.
    func testAClickOnAnOfferThatHasBeenReplacedIsIgnoredEvenIfTheNewOneLooksTheSame() {
        let controller = makeController()
        controller.offer(bundleID: "us.zoom.xos")
        let drawn = controller.presentation
        let drawnGeneration = controller.generation
        controller.perform(.notNow)
        controller.offer(bundleID: "us.zoom.xos")
        XCTAssertEqual(controller.presentation, drawn, "the replacement is indistinguishable by value")

        controller.perform(.record, ifCurrent: drawnGeneration)

        XCTAssertEqual(starts, 0)
        XCTAssertNotNil(controller.presentation, "the new offer is still waiting for its own answer")
    }

    func testAClickOnTheCurrentOfferIsAnswered() {
        let controller = makeController()
        controller.offer(bundleID: "us.zoom.xos")
        controller.perform(.record, ifCurrent: controller.generation)
        XCTAssertEqual(starts, 1)
    }

    // MARK: - The deadline, and more time

    func testAnOfferHasADeadlineAndAMessageDoesNot() {
        let controller = makeController(timeout: 30)
        let before = Date()
        controller.offer(bundleID: "us.zoom.xos")
        let deadline = try? XCTUnwrap(controller.deadline)
        XCTAssertEqual(deadline?.timeIntervalSince(before) ?? 0, 30, accuracy: 1)

        controller.dismiss()
        XCTAssertNil(controller.deadline)
        controller.showProblem(title: "No room", detail: "Free some space.")
        XCTAssertNil(controller.deadline)
    }

    /// Someone answering from the keyboard or VoiceOver can ask for more time, and the timer that
    /// was armed for the old deadline no longer closes the offer.
    func testMoreTimeMovesTheDeadlineAndDisarmsTheOldTimer() {
        let controller = makeController(timeout: 30)
        controller.offer(bundleID: "us.zoom.xos")
        let firstGeneration = controller.generation
        let firstDeadline = controller.deadline!

        Thread.sleep(forTimeInterval: 0.05)
        controller.extendDeadline()

        XCTAssertGreaterThan(controller.deadline!, firstDeadline)
        controller.timeoutFired(generation: firstGeneration)
        XCTAssertNotNil(controller.presentation, "the old timer must not close an extended offer")
        XCTAssertEqual(controller.offeredBundleID, "us.zoom.xos")
    }

    func testMoreTimeDoesNothingToAMessageThatDoesNotExpire() {
        let controller = makeController()
        controller.showProblem(title: "No room", detail: "Free some space.")
        let generation = controller.generation
        controller.extendDeadline()
        XCTAssertEqual(controller.generation, generation)
        XCTAssertNil(controller.deadline)
    }

    // MARK: - Manual Start while something must be read

    /// `startManually` silently refuses while a non-expiring message is up, so the popover has to
    /// know, or it draws an enabled Start that does nothing.
    func testAMessageThatMustBeReadBlocksManualStartAndAnOfferDoesNot() {
        let controller = makeController()
        XCTAssertFalse(controller.blocksManualStart)
        controller.offer(bundleID: "us.zoom.xos")
        XCTAssertFalse(controller.blocksManualStart)
        controller.dismiss()
        controller.showProblem(title: "No room", detail: "Free some space.")
        XCTAssertTrue(controller.blocksManualStart)

        controller.startManually()
        XCTAssertEqual(starts, 0)
    }
}
