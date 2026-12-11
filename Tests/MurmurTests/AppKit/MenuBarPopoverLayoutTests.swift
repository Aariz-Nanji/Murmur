import AppKit
import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// What the menu-bar popover draws in each state, its footer, and its gear menu.
///
/// `PopoverBody` cannot be inspected from a test, so it draws from `PopoverLayout`, and the gear
/// menu is built by `PastelMenu.makeMenu`; these pin both. Lives in `AppKit/` because the
/// bundled harness has no AppKit.
@MainActor
final class MenuBarPopoverLayoutTests: XCTestCase {

    // MARK: - Finding 1: a state card and nothing of idle under it

    /// The bug: not connected, model missing and getting the model each drew the whole idle view
    /// under their card, so "Hold Right ⌥ to dictate" sat under "Dictation waits for it".
    func testSetupStatesDrawTheirCardAndOnlyTheCompactStartUnderIt() {
        let states: [(PopoverContent, PopoverLayout.Block)] = [
            (.notConnected, .notConnected),
            (.speechModelMissing(reason: nil), .speechModelMissing),
            (.speechModelMissing(reason: "No network."), .speechModelMissing),
            (.gettingSpeechModel(detail: "Downloading the speech model… 40%"), .gettingSpeechModel),
        ]
        for (content, card) in states {
            let layout = PopoverLayout.of(content, hasRecents: true)
            XCTAssertEqual(layout.blocks, [card, .startRecording], "\(content)")
            XCTAssertFalse(layout.blocks.contains(.dictation), "\(content)")
            XCTAssertFalse(layout.blocks.contains(.offerExplanation), "\(content)")
            XCTAssertFalse(layout.blocks.contains(.recents), "\(content)")
        }
    }

    func testIdleKeepsItsBlocksAndShowsRecentsOnlyWhenThereAreSome() {
        XCTAssertEqual(
            PopoverLayout.of(.idle, hasRecents: true).blocks,
            [.dictation, .offerExplanation, .startRecording, .recents]
        )
        XCTAssertEqual(
            PopoverLayout.of(.idle, hasRecents: false).blocks,
            [.dictation, .offerExplanation, .startRecording]
        )
    }

    // MARK: - Finding 2: no Quit beside Open library while a class records

    func testRecordingAndWritingUpHaveNoGearAndNoQuit() {
        for content: PopoverContent in [.recording(writeFailure: nil), .writingUp([])] {
            let footer = PopoverLayout.of(content, hasRecents: true).footer
            XCTAssertFalse(footer.showsGear, "\(content)")
            XCTAssertFalse(footer.showsQuit, "\(content)")
        }
    }

    /// The power button leaves Open library's side, but Quit stays findable: a quiet "Quit
    /// Murmur…" under the footer, which (like every Quit) asks before ending a recording.
    func testRecordingAndWritingUpKeepADiscoverableQuitAwayFromOpenLibrary() {
        for content: PopoverContent in [.recording(writeFailure: nil), .writingUp([])] {
            XCTAssertTrue(PopoverLayout.of(content, hasRecents: false).footer.showsQuitLink, "\(content)")
        }
        XCTAssertFalse(PopoverLayout.of(.idle, hasRecents: false).footer.showsQuitLink)
    }

    // MARK: - Manual Start while a message must be read

    /// The bug: the controller silently refuses a manual start while a message that must be read
    /// is up, and the popover drew Start enabled beside it.
    func testStartIsRefusedWithAReasonWhileAMessageMustBeRead() {
        XCTAssertNil(PopoverStart.refusal(base: nil, promptBlocksStart: false))
        XCTAssertEqual(
            PopoverStart.refusal(base: nil, promptBlocksStart: true), PopoverStart.answerMessageFirst
        )
        XCTAssertEqual(
            PopoverStart.refusal(base: "Murmur is already recording.", promptBlocksStart: true),
            "Murmur is already recording."
        )
    }

    func testOtherStatesKeepGearAndQuit() {
        let others: [PopoverContent] = [
            .idle, .notConnected, .speechModelMissing(reason: nil), .gettingSpeechModel(detail: "…"),
        ]
        for content in others {
            let footer = PopoverLayout.of(content, hasRecents: false).footer
            XCTAssertTrue(footer.showsGear, "\(content)")
            XCTAssertTrue(footer.showsQuit, "\(content)")
        }
    }

    // MARK: - Finding 6: the offer, reachable from the popover

    /// The floating offer never takes the keyboard, so the popover (which can be reached from the
    /// keyboard and by VoiceOver) carries it too, first, with the same buttons.
    func testAPendingOfferLeadsThePopover() {
        XCTAssertEqual(PopoverLayout.of(.idle, hasRecents: false, pendingPrompt: true).blocks.first, .pendingPrompt)
        XCTAssertEqual(PopoverLayout.of(.notConnected, hasRecents: false, pendingPrompt: true).blocks.first, .pendingPrompt)
        XCTAssertFalse(PopoverLayout.of(.idle, hasRecents: false).blocks.contains(.pendingPrompt))
    }

    /// The recording card already says the disk has stopped taking the class.
    func testAWriteFailureIsNotSaidTwice() {
        let layout = PopoverLayout.of(.recording(writeFailure: "The disk is full."), hasRecents: false, pendingPrompt: true)
        XCTAssertFalse(layout.blocks.contains(.pendingPrompt))
    }

    // MARK: - Finding 5: a recent card opens its own lecture

    func testARecentCardOpensThatLecture() {
        var opened: [String] = []
        var openedLibrary = 0
        let actions = PopoverActions(
            openLibrary: { openedLibrary += 1 },
            openCapture: { opened.append($0) }
        )
        let card = PopoverRecent(id: "cap-42", title: "Integration by parts", meta: "Today · 09:05 · 52 min", tint: .none)
        actions.open(card)
        XCTAssertEqual(opened, ["cap-42"])
        XCTAssertEqual(openedLibrary, 0)
    }

    // MARK: - Finding 21: Speech model missing

    func testAFailedDownloadLeadsWithItsReasonUnderADownloadFailedChip() {
        let message = PopoverModelMessage(reason: "No network connection.")
        XCTAssertEqual(message.chip, "Download failed")
        XCTAssertEqual(message.lead, "No network connection.")
        XCTAssertFalse(message.body.contains("No network connection."))
        XCTAssertEqual(message.actionTitle, PopoverText.tryAgain)
    }

    func testAMissingModelWithNoFailureHasNoChip() {
        let message = PopoverModelMessage(reason: nil)
        XCTAssertNil(message.chip)
        XCTAssertEqual(message.lead, PopoverText.speechModelMissingTitle)
        XCTAssertEqual(message.actionTitle, "Get the speech model")
    }

    /// A blank reason is not a reason: no chip and no empty lead line.
    func testABlankReasonIsTreatedAsNone() {
        XCTAssertNil(PopoverModelMessage(reason: "  ").chip)
    }

    // MARK: - Finding 18: the gear menu

    private func gearItems(hasLastRecording: Bool = true) -> [PastelMenuItem] {
        PopoverGearMenu.items(
            isDictationRecording: false, canStartDictation: true, hasLastRecording: hasLastRecording,
            canCheckForUpdates: true, actions: PopoverActions()
        )
    }

    func testTheGearMenuHasNoQuitAndTucksDebugToolsIntoTroubleshooting() {
        let menu = PastelMenu.makeMenu(gearItems())
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertFalse(titles.contains("Quit Murmur"))
        XCTAssertFalse(titles.contains("Open Log"))
        XCTAssertFalse(titles.contains("Open Meeting Recordings"))
        XCTAssertLessThanOrEqual(titles.count, 6)

        let troubleshooting = try? XCTUnwrap(menu.items.first { $0.title == "Troubleshooting" }?.submenu)
        XCTAssertEqual(
            troubleshooting?.items.map(\.title),
            ["Open Meeting Recordings", "Open Log", "Save Last Recording to Downloads"]
        )
    }

    func testSaveLastRecordingOnlyWhenThereIsOne() {
        let menu = PastelMenu.makeMenu(gearItems(hasLastRecording: false))
        let troubleshooting = menu.items.first { $0.title == "Troubleshooting" }?.submenu
        XCTAssertEqual(troubleshooting?.items.map(\.title), ["Open Meeting Recordings", "Open Log"])
    }

    func testSettingsShowsItsShortcut() {
        let menu = PastelMenu.makeMenu(gearItems())
        let settings = menu.items.first { $0.title == "Settings…" }
        XCTAssertEqual(settings?.keyEquivalent, ",")
        XCTAssertEqual(settings?.keyEquivalentModifierMask, .command)
    }

    func testMenuItemsStillRunTheirAction() {
        var ran = 0
        let menu = PastelMenu.makeMenu([.submenu("More", [.action("Go") { ran += 1 }])])
        let item = menu.items[0].submenu!.items[0]
        _ = (item.target as? NSObject)?.perform(item.action)
        XCTAssertEqual(ran, 1)
    }
}
