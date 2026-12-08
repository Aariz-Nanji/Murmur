#if DEBUG
import AppKit
import MurmurKit
import SwiftUI

/// Debug-build-only: draws the menu-bar surfaces in every state to PNG files, then quits.
///
/// `MURMUR_DEBUG_DESIGN_SNAPSHOTS=/path/to/dir` on launch. The views are the shipped ones, fed
/// fixture values, hosted in windows placed off the screen and drawn by the app itself
/// (`cacheDisplay`), so it needs no Screen Recording permission and shows nothing on screen.
///
/// It starts nothing: no hotkeys, meeting watcher, speech model, outbox or Keychain read, so it is
/// safe to run beside the installed copy, which shares this bundle id. It exists because half of
/// these states cannot be reached by hand without a real recording, a full disk or a missing
/// permission.
@MainActor
enum DesignSnapshots {

    static func runIfAsked() -> Bool {
        guard let path = ProcessInfo.processInfo.environment["MURMUR_DEBUG_DESIGN_SNAPSHOTS"] else {
            return false
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task { @MainActor in
            await drawEverything(into: directory)
            murmurLog(.info, Log.ui, "ui", "design snapshots written to \(directory.path)")
            NSApplication.shared.terminate(nil)
        }
        return true
    }

    // MARK: - The list

    private static func drawEverything(into directory: URL) async {
        for (name, model, meter) in popovers {
            await draw(PopoverBody(model: model, meter: meter, actions: PopoverActions()), "popover-\(name)", directory)
        }
        for (name, presentation) in offers {
            await draw(
                MeetingPromptView(presentation: presentation, perform: { _ in }).padding(24),
                "offer-\(name)", directory
            )
        }
        for (name, presentation, level, elapsed) in huds {
            let model = HUDModel()
            for step in 0..<24 { model.apply(presentation, level: level(step), elapsed: elapsed) }
            await draw(
                HUDContentView(model: model).frame(width: 240, height: 56).padding(16),
                "hud-\(name)", directory
            )
        }
        let drive = DriveSettingsModel(api: { nil }, library: { nil }, authenticate: { _, _ in nil })
        for tab in SettingsTab.allCases {
            let navigation = SettingsNavigation()
            navigation.tab = tab
            await draw(
                SettingsView(state: .shared, navigation: navigation, drive: drive, enrolledOverride: true)
                    .frame(width: PastelChrome.settingsWidth, height: tab == .general ? 860 : 640),
                "settings-\(tab.rawValue)", directory
            )
        }
        let navigation = SettingsNavigation()
        navigation.tab = .thisMac
        await draw(
            SettingsView(state: .shared, navigation: navigation, drive: drive, enrolledOverride: false)
                .frame(width: PastelChrome.settingsWidth, height: 640),
            "settings-thisMac-not-connected", directory
        )
    }

    // MARK: - Fixtures

    private static func model(
        _ content: PopoverContent, startRefusal: String? = nil,
        screenRecording: PopoverModel.ScreenRecording = .granted,
        action: WaitingSectionText.Action? = nil, recents: [PopoverRecent] = []
    ) -> PopoverModel {
        PopoverModel(
            content: content, startRefusal: startRefusal, hotkeyName: "Right ⌥",
            screenRecording: screenRecording, recordingSource: PopoverText.recordingSource(appName: "Zoom"),
            recordingStarted: "Started 09:05", waitingAction: action, isFinishingTranscription: false,
            recents: recents, isDictationRecording: false, canStartDictation: true, hasLastRecording: false
        )
    }

    private static let recents = [
        PopoverRecent(id: "1", title: "Integration by parts", meta: "Today · 09:05 · 52 min", tint: .slate),
        PopoverRecent(id: "2", title: "The French Revolution, part 2", meta: "Yesterday · 14:10 · 1h 18m", tint: .clay),
    ]

    private static func strip(_ stages: [StageProgress], _ words: String, attention: Bool = false) -> StageStrip {
        StageStrip(stages: stages, words: words, needsAttention: attention)
    }

    private static let classes = [
        PopoverClass(id: UUID(), title: "Zoom call — Tue 09:05",
                     strip: strip([.done, .current, .pending, .pending], "Transcribing here…")),
        PopoverClass(id: UUID(), title: "Teams call — Mon 14:00",
                     strip: strip([.done, .done, .current, .pending], "Waiting to upload")),
    ]

    private static let stuck = [
        PopoverClass(
            id: UUID(), title: "Zoom call — Tue 09:05",
            strip: strip([.done, .current, .pending, .pending],
                         "Not transcribed — the speech model is not on this Mac", attention: true)
        ),
        classes[1],
    ]

    private static var liveMeter: RecordingMeter {
        RecordingMeter(
            levels: (0..<22).map { Float(0.25 + 0.6 * abs(sin(Double($0) * 0.9))) }, elapsed: 23 * 60 + 14
        )
    }

    private static var popovers: [(String, PopoverModel, RecordingMeter)] {
        [
            ("idle", model(.idle, recents: recents), RecordingMeter()),
            ("idle-no-screen-recording", model(.idle, screenRecording: .notGranted), RecordingMeter()),
            ("idle-while-dictating", model(.idle, startRefusal: "Finish dictating first."), RecordingMeter()),
            ("recording", model(.recording(writeFailure: nil)), liveMeter),
            ("recording-disk-failing",
             model(.recording(writeFailure: "The disk is full.")), liveMeter),
            ("writing-up", model(.writingUp(classes)), RecordingMeter()),
            ("writing-up-you-must-act", model(.writingUp(stuck), action: .getSpeechModel), RecordingMeter()),
            ("not-connected", model(.notConnected), RecordingMeter()),
            ("speech-model-missing",
             model(.speechModelMissing(reason: "The download did not finish.")), RecordingMeter()),
            ("getting-speech-model",
             model(.gettingSpeechModel(detail: "Downloading model (3 of 12 files)…")), RecordingMeter()),
        ]
    }

    private typealias Presentation = MeetingPromptController.Presentation

    private static var offers: [(String, Presentation)] {
        [
            ("offer", Presentation(
                title: MeetingPromptText.title(for: "us.zoom.xos"), body: MeetingPromptText.body,
                actions: [.record, .notNow, .never(bundleID: "us.zoom.xos")], kind: .offer, expiresAfter: 30
            )),
            ("no-screen-recording", Presentation(
                title: MeetingPromptText.noScreenRecordingTitle, body: MeetingPromptText.noScreenRecordingBody,
                actions: [.openScreenRecordingSettings, .dismiss]
            )),
            ("no-room", Presentation(
                title: MeetingPromptText.noRoomTitle, body: MeetingPromptText.noRoomBody(minutes: 13),
                actions: [.recordAnyway, .notNow]
            )),
            ("start-failed", Presentation(
                title: MeetingPromptText.startFailedTitle,
                body: "The audio device could not be opened.", actions: [.dismiss]
            )),
            ("disk-failing", Presentation(
                title: MeetingPromptText.writeFailureTitle,
                body: MeetingPromptText.writeFailureBody("The disk is full."),
                actions: [.stopRecording, .dismiss]
            )),
            ("not-connected", Presentation(
                title: MeetingPromptText.notConnectedTitle, body: MeetingPromptText.notConnectedBody,
                actions: [.dismiss]
            )),
        ]
    }

    private static var huds: [(String, HUDModel.Presentation, (Int) -> Float, TimeInterval)] {
        let speech: (Int) -> Float = { Float(0.2 + 0.7 * abs(sin(Double($0) * 0.8))) }
        let silent: (Int) -> Float = { _ in 0 }
        return [
            ("dictation-holding", .recording(isToggle: false), speech, 3),
            ("dictation-hands-free", .recording(isToggle: true), speech, 12),
            ("transcribing", .transcribing, silent, 0),
            ("inserting", .inserting, silent, 0),
            ("didnt-catch-that", .empty, silent, 0),
            ("error", .error("The speech model isn't loaded."), silent, 0),
        ]
    }

    // MARK: - Drawing

    private static func draw<Content: View>(_ view: Content, _ name: String, _ directory: URL) async {
        let hosting = NSHostingView(rootView: view.background(PastelCards.sidebar))
        let size = hosting.fittingSize
        let window = NSWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: size.width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(500))
        hosting.layoutSubtreeIfNeeded()

        if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: directory.appendingPathComponent("\(name).png"))
            }
        }
        window.orderOut(nil)
        window.close()
    }
}
#endif
