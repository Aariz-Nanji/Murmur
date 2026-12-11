import AppKit
import MurmurKit
import SwiftUI

/// The popover that drops from the menu-bar icon (FR-6), in Design D · Pastel Cards.
///
/// This type only reads `AppState` and hands `PopoverBody` a value and a set of closures. Which
/// state is on screen is `PopoverContent.of` (MurmurKit, tested); every string is `PopoverText`,
/// `WaitingSectionText` or `MeetingPromptText`. Nothing here starts a recording except the two
/// buttons a person presses.
struct MenuBarView: View {
    @Bindable var state: AppState

    @State private var recents = PopoverRecents()
    @State private var meter = RecordingMeter()
    /// What the floating offer panel is showing, if anything. Read rather than observed:
    /// `MeetingPromptController` is deliberately not `@Observable`, so it is polled while the
    /// popover is open.
    @State private var pendingPrompt: PendingPrompt?

    var body: some View {
        PopoverBody(model: model, meter: meter, actions: actions)
            .task { await loadRecents() }
            .task { await followPrompt() }
            .onAppear { followRecording() }
            .onChange(of: state.isRecordingMeeting) { _, _ in followRecording() }
            .onDisappear { meter.stop() }
    }

    // MARK: - What to draw

    private var inputs: PopoverInputs {
        PopoverInputs(
            isRecordingMeeting: state.isRecordingMeeting,
            recordingWriteFailure: state.isRecordingMeeting
                ? state.meetingRecorder.writeFailure?.localizedDescription : nil,
            isDictating: state.engine.state.isBusy,
            isConnected: state.isMacConnected,
            speechModel: speechModel,
            waiting: state.waitingMeetings,
            isFinishingTranscription: state.isFinishingTranscription
        )
    }

    private var speechModel: PopoverSpeechModel {
        switch state.engine.models.state {
        case .ready: return .ready
        case .idle: return .missing
        case .failed(let message): return .failed(message)
        case .downloading, .loading, .warmingUp: return .preparing(state.engine.models.state.summary)
        }
    }

    private var model: PopoverModel {
        let inputs = inputs
        let permissions = state.engine.permissions
        return PopoverModel(
            content: PopoverContent.of(inputs),
            startRefusal: PopoverStart.refusal(
                base: PopoverContent.startRecordingRefusal(inputs),
                promptBlocksStart: state.meetingPromptController.blocksManualStart
            ),
            hotkeyName: state.settings.hotkey.displayName,
            screenRecording: permissions.screenRecordingNeedsRelaunch
                ? .needsRestart : (permissions.screenRecordingGranted ? .granted : .notGranted),
            recordingSource: PopoverText.recordingSource(appName: state.meetingAppName),
            recordingStarted: state.meetingStartedAt.map { PopoverText.started(at: $0) },
            waitingAction: WaitingSectionText.action(
                state.waitingMeetings, isSpeechModelReady: state.engine.models.state.isReady
            ),
            isFinishingTranscription: state.isFinishingTranscription,
            recents: recents.cards,
            isDictationRecording: state.engine.state.isRecording,
            canStartDictation: state.engine.models.state.isReady,
            hasLastRecording: !state.engine.lastSamples.isEmpty,
            canCheckForUpdates: AppUpdater.shared.canCheckForUpdates,
            pendingPrompt: pendingPrompt
        )
    }

    // MARK: - What the buttons do

    private var actions: PopoverActions {
        PopoverActions(
            // The manual start (user decision). A click, through the same door as the offer's
            // Record: the disk check, then the Screen Recording request, then the recorder.
            startRecording: { state.startManualRecording() },
            stopRecording: { Task { await state.stopMeetingRecording() } },
            openLibrary: { PopoverWindow.close(); WindowPresenter.library.show() },
            openCapture: { id in PopoverWindow.close(); WindowPresenter.showLibrary(selecting: id) },
            openSettings: { tab in
                PopoverWindow.close()
                if let tab { SettingsNavigation.shared.tab = tab }
                WindowPresenter.settings.show()
            },
            retryModel: { state.engine.models.load() },
            perform: { action in
                switch action {
                case .getSpeechModel:
                    // Settings is where the download lives, which is why the button goes there
                    // rather than starting one from a popover the user is about to dismiss.
                    PopoverWindow.close()
                    SettingsNavigation.shared.tab = .speechModel
                    WindowPresenter.settings.show()
                case .finishTranscribing:
                    state.finishTranscribingMeetings()
                case .retryUpload:
                    state.retryMeetingUploads()
                }
            },
            toggleDictation: { PopoverWindow.close(); state.engine.toggleFromMenu() },
            checkForUpdates: { PopoverWindow.close(); AppUpdater.shared.checkForUpdates() },
            openPermissions: { PopoverWindow.close(); OnboardingPresenter.show() },
            exportAllToDrive: {
                PopoverWindow.close()
                DriveSettingsModel.shared.librarySheet = .exportAll
                WindowPresenter.library.show()
            },
            openRecordings: { NSWorkspace.shared.open(MeetingAudioFile.directory()) },
            openLog: { revealLog() },
            saveLastRecording: { saveLastRecording() },
            quit: { NSApplication.shared.terminate(nil) },
            answerPrompt: { shown, action in
                // Only the offer that was on screen when the popover drew it, by generation: an
                // identical offer that has replaced it since must not take this click.
                state.meetingPromptController.perform(action, ifCurrent: shown.generation)
                pendingPrompt = currentPrompt()
            },
            extendPrompt: { shown in
                let controller = state.meetingPromptController
                guard controller.generation == shown.generation else { return }
                controller.extendDeadline()
                pendingPrompt = currentPrompt()
            }
        )
    }

    private func currentPrompt() -> PendingPrompt? {
        let controller = state.meetingPromptController
        return controller.presentation.map {
            PendingPrompt(presentation: $0, generation: controller.generation, deadline: controller.deadline)
        }
    }

    private func followPrompt() async {
        while !Task.isCancelled {
            let current = currentPrompt()
            if current != pendingPrompt { pendingPrompt = current }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func followRecording() {
        if state.isRecordingMeeting {
            let recorder = state.meetingRecorder
            meter.follow(level: { recorder.level }, elapsed: { recorder.elapsed })
        } else {
            meter.stop()
        }
    }

    /// The two most recent lectures, for the idle popover. Skipped when this Mac is not connected,
    /// and in the status-item-only debug launch, which must not read the Keychain.
    private func loadRecents() async {
        guard state.isMacConnected,
              ProcessInfo.processInfo.environment["MURMUR_DEBUG_MENUBAR_ONLY"] == nil,
              let reader = state.libraryReader
        else { return }
        await recents.load(from: reader)
    }

    private func revealLog() {
        let url = LogFile.shared.currentFileURL()
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: Data())
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func saveLastRecording() {
        do {
            let url = try WAVWriter.writeToDownloads(samples: state.engine.lastSamples)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            murmurLog(.error, Log.ui, "ui", "could not write WAV: \(error.localizedDescription)")
        }
    }
}

// MARK: - The value the popover draws

struct PopoverModel {
    enum ScreenRecording { case granted, notGranted, needsRestart }

    var content: PopoverContent
    /// Why Start recording cannot be pressed, or nil.
    var startRefusal: String?
    var hotkeyName: String
    var screenRecording: ScreenRecording
    var recordingSource: String
    var recordingStarted: String?
    var waitingAction: WaitingSectionText.Action?
    var isFinishingTranscription: Bool
    var recents: [PopoverRecent]
    var isDictationRecording: Bool
    var canStartDictation: Bool
    var hasLastRecording: Bool
    var canCheckForUpdates: Bool = true
    /// The floating offer or message, carried here too so it can be answered from the keyboard.
    var pendingPrompt: PendingPrompt? = nil
}

/// The floating offer as the popover carries it: what it says, which presentation it is (its
/// generation, so a click answers only that one) and when it closes by itself.
struct PendingPrompt: Equatable {
    var presentation: MeetingPromptController.Presentation
    var generation: Int
    var deadline: Date?
}

/// Whether the popover's Start recording can be pressed.
enum PopoverStart {
    static let answerMessageFirst = "Answer the message above first."
    static let moreTime = "More time"

    /// The base reason (already recording, dictating) wins; otherwise a message that has to be
    /// read blocks a manual start, which the controller would refuse without a word.
    static func refusal(base: String?, promptBlocksStart: Bool) -> String? {
        base ?? (promptBlocksStart ? answerMessageFirst : nil)
    }
}

struct PopoverActions {
    var startRecording: () -> Void = {}
    var stopRecording: () -> Void = {}
    var openLibrary: () -> Void = {}
    /// Opens the Library on one lecture.
    var openCapture: (String) -> Void = { _ in }
    var openSettings: (SettingsTab?) -> Void = { _ in }
    var retryModel: () -> Void = {}
    var perform: (WaitingSectionText.Action) -> Void = { _ in }
    var toggleDictation: () -> Void = {}
    var checkForUpdates: () -> Void = {}
    var openPermissions: () -> Void = {}
    var exportAllToDrive: () -> Void = {}
    var openRecordings: () -> Void = {}
    var openLog: () -> Void = {}
    var saveLastRecording: () -> Void = {}
    var quit: () -> Void = {}
    /// A button on the pending offer, with the presentation it was drawn from.
    var answerPrompt: (PendingPrompt, MeetingPromptController.Action) -> Void = { _, _ in }
    /// "More time" on the popover's copy of an offer.
    var extendPrompt: (PendingPrompt) -> Void = { _ in }

    /// A recent card: that lecture, not whatever the Library last showed.
    func open(_ card: PopoverRecent) { openCapture(card.id) }
}

// MARK: - What the popover draws, per state

/// Which blocks the popover stacks, and what its footer holds, for a state. A value so a test can
/// pin it; `PopoverBody` draws exactly this.
struct PopoverLayout: Equatable {
    enum Block: Hashable {
        case pendingPrompt
        case notConnected, speechModelMissing, gettingSpeechModel
        case recording, writingUp
        case dictation, offerExplanation, startRecording, recents
    }

    struct Footer: Equatable {
        /// The gear and its menu. Not while a class is recording or being written up: the
        /// boards draw Open library alone there.
        var showsGear: Bool
        /// The power button. Never beside Open library while a class is recording.
        var showsQuit: Bool
        /// A quiet "Quit Murmur…" under the footer instead, so Quit stays findable without sitting
        /// one misclick from Open library. Like every Quit, it asks before ending a recording.
        var showsQuitLink: Bool
    }

    var blocks: [Block]
    var footer: Footer

    static func of(_ content: PopoverContent, hasRecents: Bool, pendingPrompt: Bool = false) -> PopoverLayout {
        var blocks: [Block]
        var footer = Footer(showsGear: true, showsQuit: true, showsQuitLink: false)
        switch content {
        case .recording:
            blocks = [.recording]
            footer = Footer(showsGear: false, showsQuit: false, showsQuitLink: true)
        case .writingUp:
            blocks = [.writingUp, .startRecording]
            footer = Footer(showsGear: false, showsQuit: false, showsQuitLink: true)
        // The state card and its action, then only the compact Start (a recording still works
        // here; it waits on this Mac). Never the dictation card or the offer explanation, which
        // would contradict the card above them.
        case .notConnected: blocks = [.notConnected, .startRecording]
        case .speechModelMissing: blocks = [.speechModelMissing, .startRecording]
        case .gettingSpeechModel: blocks = [.gettingSpeechModel, .startRecording]
        case .idle:
            blocks = [.dictation, .offerExplanation, .startRecording]
            if hasRecents { blocks.append(.recents) }
        }
        // The recording card already says a write is failing; the panel's copy would repeat it.
        if case .recording(let failure?) = content, !failure.isEmpty {
        } else if pendingPrompt {
            blocks.insert(.pendingPrompt, at: 0)
        }
        return PopoverLayout(blocks: blocks, footer: footer)
    }
}

/// The words of the "Speech model missing" card. A failed download leads with its reason under a
/// "Download failed" chip, as the board draws it; a model that was never fetched says so.
struct PopoverModelMessage: Equatable {
    var chip: String?
    var lead: String
    var body: String
    var actionTitle: String

    static let downloadFailed = "Download failed"
    static let waitsForIt = "Dictation and transcription wait for it. Recordings are still saved."

    init(reason: String?) {
        let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let reason, !reason.isEmpty {
            chip = Self.downloadFailed
            lead = reason
            body = Self.waitsForIt
            actionTitle = PopoverText.tryAgain
        } else {
            chip = nil
            lead = PopoverText.speechModelMissingTitle
            body = Self.waitsForIt
            actionTitle = WaitingSectionText.Action.getSpeechModel.title
        }
    }
}

/// The gear's menu: six entries, with the file and log tools one level down.
@MainActor
enum PopoverGearMenu {
    static let troubleshooting = "Troubleshooting"

    static func items(
        isDictationRecording: Bool, canStartDictation: Bool, hasLastRecording: Bool,
        canCheckForUpdates: Bool, actions: PopoverActions
    ) -> [PastelMenuItem] {
        var tools: [PastelMenuItem] = [
            .action("Open Meeting Recordings") { actions.openRecordings() },
            .action("Open Log") { actions.openLog() },
        ]
        if hasLastRecording {
            tools.append(.action("Save Last Recording to Downloads") { actions.saveLastRecording() })
        }
        // No Quit: the footer's power button is the one place for it.
        return [
            .action("Settings…", shortcut: .command(",")) { actions.openSettings(nil) },
            .action(UpdateText.checkForUpdates, isEnabled: canCheckForUpdates) { actions.checkForUpdates() },
            .action("Permissions & Setup…") { actions.openPermissions() },
            .action(DriveExportText.exportAllMenuCommand) { actions.exportAllToDrive() },
            .separator,
            .action(
                isDictationRecording ? "Stop Dictation" : "Start Dictation",
                isEnabled: canStartDictation || isDictationRecording
            ) { actions.toggleDictation() },
            .separator,
            .submenu(troubleshooting, tools),
        ]
    }
}

// MARK: - The popover itself

/// 340pt wide, charcoal, 16pt padding, 14pt between blocks (DESIGN.md › Menu-bar popover).
struct PopoverBody: View {
    let model: PopoverModel
    var meter: RecordingMeter
    let actions: PopoverActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            ForEach(layout.blocks, id: \.self) { block($0) }
            footer
        }
        .padding(16)
        .frame(width: PastelChrome.popoverWidth, alignment: .leading)
        .background(PastelCards.charcoal)
        .background(DarkWindowAppearance())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.content.badge)
    }

    private var layout: PopoverLayout {
        PopoverLayout.of(model.content, hasRecents: !model.recents.isEmpty, pendingPrompt: model.pendingPrompt != nil)
    }

    @ViewBuilder
    private func block(_ block: PopoverLayout.Block) -> some View {
        switch (block, model.content) {
        case (.pendingPrompt, _):
            if let prompt = model.pendingPrompt { pendingPrompt(prompt) }
        case (.recording, .recording(let writeFailure)):
            recording(writeFailure: writeFailure)
        case (.writingUp, .writingUp(let classes)):
            writingUp(classes)
        case (.notConnected, _):
            notConnected
        case (.speechModelMissing, .speechModelMissing(let reason)):
            speechModelMissing(reason: reason)
        case (.gettingSpeechModel, .gettingSpeechModel(let detail)):
            gettingSpeechModel(detail: detail)
        case (.dictation, _):
            dictationPanel
        case (.offerExplanation, _):
            bodyText(PopoverText.offerExplanation).padding(.horizontal, 2)
        case (.startRecording, _):
            startRecordingButton.padding(.horizontal, 2)
        case (.recents, _):
            recentCards
        default:
            EmptyView()
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            Text(verbatim: PopoverText.title)
                .font(PastelType.popoverTitle.font)
                .foregroundStyle(PastelCards.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            PastelStatusBadge(badge: model.content.badge)
        }
    }

    // MARK: Messages

    /// Dashed neutral outline: this Mac is not registered yet. One action, full width, under it.
    private var notConnected: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: MeetingPromptText.notConnectedTitle)
                    .font(PastelType.offerTitle.font)
                    .foregroundStyle(PastelCards.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                bodyText(PopoverText.notConnectedBody)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: PastelChrome.radiusMessage, style: .continuous)
                    .strokeBorder(PastelCards.neutralRim, style: StrokeStyle(lineWidth: 2, dash: PastelChrome.dash))
            )
            Button(PopoverText.connectThisMac) { actions.openSettings(.thisMac) }
                .buttonStyle(PopoverControlStyle(kind: .primary))
        }
    }

    /// Solid neutral rim on a raised panel: it needs the user. A failed download carries the
    /// board's "Download failed" chip and leads with why; one full-width action under it (Settings
    /// is one click away in the gear).
    private func speechModelMissing(reason: String?) -> some View {
        let message = PopoverModelMessage(reason: reason)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                if let chip = message.chip {
                    PastelChip(text: chip, systemImage: "exclamationmark.circle")
                }
                Text(verbatim: message.lead)
                    .font(PastelType.popoverStatement.font)
                    .foregroundStyle(PastelCards.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                bodyText(message.body)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: PastelChrome.radiusMessage, style: .continuous).fill(PastelCards.raised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PastelChrome.radiusMessage, style: .continuous)
                    .strokeBorder(PastelCards.neutralRim, lineWidth: 2)
            )
            Button(message.actionTitle, action: actions.retryModel)
                .buttonStyle(PopoverControlStyle(kind: .primary))
        }
    }

    /// The floating offer (or message), again here: the panel never takes the keyboard, and this
    /// popover can be reached from it and by VoiceOver. Same words, same buttons, same deadline,
    /// and "More time" for someone still reading it.
    private func pendingPrompt(_ prompt: PendingPrompt) -> some View {
        let indexed = Array(prompt.presentation.actions.enumerated())
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: prompt.presentation.title)
                    .font(PastelType.offerTitle.font)
                    .foregroundStyle(PastelCards.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                bodyText(prompt.presentation.body)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { promptButtons(indexed, in: prompt) }
                VStack(alignment: .leading, spacing: 8) { promptButtons(indexed, in: prompt) }
            }
            if let deadline = prompt.deadline {
                promptCountdown(deadline, prompt: prompt)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous).fill(PastelCards.raised))
        .overlay(
            RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous)
                .strokeBorder(PastelCards.neutralRim, lineWidth: prompt.presentation.kind == .problem ? 2 : 0)
        )
        .accessibilityElement(children: .contain)
    }

    /// The panel's deadline in words, ticking once a second, with a way to push it back.
    private func promptCountdown(_ deadline: Date, prompt: PendingPrompt) -> some View {
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, Int(deadline.timeIntervalSince(context.date).rounded(.up)))
                Text(verbatim: MeetingPromptView.countdownText(left))
                    .font(PastelType.cardMetaNarrow.font.monospacedDigit())
                    .foregroundStyle(PastelCards.textTertiary)
                    .accessibilityLabel(MeetingPromptView.countdownLabel(left))
            }
            Spacer(minLength: 8)
            PastelButton(PopoverStart.moreTime) { actions.extendPrompt(prompt) }
                .pastelButton(.tertiary)
                .fixedSize()
                .accessibilityHint("Keeps this offer open for another 30 seconds")
        }
    }

    private func promptButtons(
        _ indexed: [(offset: Int, element: MeetingPromptController.Action)],
        in prompt: PendingPrompt
    ) -> some View {
        ForEach(indexed, id: \.offset) { index, action in
            PastelButton(action.label) { actions.answerPrompt(prompt, action) }
                .pastelButton(promptKind(action, at: index))
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    /// As on the panel: the first action is primary unless it only closes, "Never for …" is
    /// tertiary, the rest secondary.
    private func promptKind(_ action: MeetingPromptController.Action, at index: Int) -> PastelButtonStyle.Kind {
        if case .never = action { return .tertiary }
        return index == 0 && action != .dismiss && action != .notNow ? .primary : .secondary
    }

    /// No rim: nothing to do but wait.
    private func gettingSpeechModel(detail: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: detail)
                .font(PastelType.popoverMessageTitle.font)
                .foregroundStyle(PastelCards.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            bodyText(PopoverText.gettingSpeechModelBody)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous).fill(PastelCards.raised))
    }

    private func bodyText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(PastelType.popoverBody.font)
            .foregroundStyle(PastelCards.textSecondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Idle

    private var dictationPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(verbatim: "Hold")
                Text(verbatim: model.hotkeyName)
                    .font(PastelType.statusLine.font)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(PastelCards.control))
                Text(verbatim: "to dictate")
            }
            .font(PastelType.popoverCardTitle.font)
            .foregroundStyle(PastelCards.textPrimary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(PopoverText.dictationHint(hotkey: model.hotkeyName))
            Text(verbatim: PopoverText.dictationDetail)
                .font(PastelType.statusLine.font)
                .foregroundStyle(PastelCards.textTertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous).fill(PastelCards.raised))
    }

    /// The manual start, as the board draws it: an outlined 40pt control with the red dot, the
    /// words, and what it will hear. The dot is the record mark, not a status: it goes grey when
    /// the control cannot be pressed, and nothing here says a recording is running.
    private var startRecordingButton: some View {
        let refused = model.startRefusal != nil
        return VStack(alignment: .leading, spacing: 6) {
            Button(action: actions.startRecording) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(refused ? PastelChrome.stagePending : PastelChrome.recordingRed)
                        .frame(width: 10, height: 10)
                        .accessibilityHidden(true)
                    Text(verbatim: PopoverText.startRecording)
                        .foregroundStyle(refused ? PastelCards.textQuiet : PastelCards.textPrimary)
                    Spacer(minLength: 8)
                    Text(verbatim: PopoverText.startRecordingInputs)
                        .font(PastelType.statusLine.font)
                        .foregroundStyle(PastelCards.textQuiet)
                }
                .padding(.horizontal, 14)
            }
            .buttonStyle(PopoverControlStyle(kind: .outline))
            .disabled(refused)
            .help(model.startRefusal ?? PopoverText.startRecordingDetail)
            .accessibilityLabel(PopoverText.startRecording)
            .accessibilityHint(model.startRefusal ?? PopoverText.startRecordingDetail)

            if let note = startRecordingNote {
                Text(verbatim: note)
                    .font(PastelType.cardMetaNarrow.font)
                    .foregroundStyle(PastelCards.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Only when there is something to say: why it can't be pressed, or what macOS will ask.
    private var startRecordingNote: String? {
        if let refusal = model.startRefusal { return refusal }
        switch model.screenRecording {
        case .granted: return nil
        case .notGranted: return PopoverText.needsScreenRecording
        case .needsRestart: return PopoverText.screenRecordingNeedsRestart
        }
    }

    private var recentCards: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(model.recents) { card in
                let pastel = PastelChrome.pastel(for: card.tint)
                Button { actions.open(card) } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: card.title)
                            .font(PastelType.popoverCardTitle.font)
                            .foregroundStyle(PastelCards.inkOnCard)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)
                        Text(verbatim: card.when)
                            .font(PastelType.cardMetaNarrow.font.monospacedDigit())
                            .foregroundStyle(pastel.dateInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: PastelCards.radiusButton, style: .continuous).fill(pastel.fill)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: PastelCards.radiusButton))
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(card.title), \(card.meta), notes ready")
                .accessibilityAddTraits(.isButton)
            }
        }
    }

    // MARK: Recording

    @ViewBuilder
    private func recording(writeFailure: String?) -> some View {
        let pastel = PastelChrome.unfiled
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: model.recordingSource)
                        .font(PastelType.popoverCardTitle.font)
                        .foregroundStyle(PastelCards.inkOnCard)
                    Text(verbatim: PopoverText.recordingMeta(started: model.recordingStarted))
                        .font(PastelType.cardMetaNarrow.font.monospacedDigit())
                        .foregroundStyle(PastelChrome.inkOnCardSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Text(verbatim: PopoverText.timer(meter.elapsed))
                    .font(PastelType.popoverTimer.font)
                    .tracking(PastelType.popoverTimer.tracking * PastelType.popoverTimer.size)
                    .foregroundStyle(PastelCards.inkOnCard)
                    .fixedSize()
            }
            if let writeFailure {
                // The disk has stopped taking the recording. Said inside the card, on ink, because
                // this is where someone looks to find out whether a class is safe.
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(PastelCards.textPrimary)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: MeetingPromptText.writeFailureTitle)
                            .font(PastelType.popoverInsetTitle.font)
                            .foregroundStyle(PastelCards.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: MeetingPromptText.writeFailureBody(writeFailure))
                            .font(PastelType.statusLine.font)
                            .foregroundStyle(PastelCards.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: PastelCards.radiusButton, style: .continuous).fill(PastelCards.sidebar)
                )
            } else {
                LevelBars(levels: meter.levels, colour: PastelCards.inkOnCard, barWidth: 5, spacing: 3)
                    .frame(height: 26)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous).fill(pastel.fill))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Recording, \(model.recordingSource), \(PopoverText.timer(meter.elapsed))"
                + (writeFailure.map { _ in ". \(MeetingPromptText.writeFailureTitle)" } ?? "")
        )

        if writeFailure != nil {
            stopButton(title: MeetingPromptText.stopRecording)
        } else {
            bodyText(PopoverText.durability).padding(.horizontal, 2)
            stopButton(title: PopoverText.stopAndSave)
        }
    }

    /// Stop: the primary button, 44pt, with the red square (ringed in ink, since it sits on white).
    private func stopButton(title: String) -> some View {
        Button(action: actions.stopRecording) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(PastelChrome.recordingRed)
                    .frame(width: 11, height: 11)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .strokeBorder(PastelCards.inkOnCard, lineWidth: PastelChrome.recordingRingWidth)
                            .padding(-PastelChrome.recordingRingWidth)
                    )
                    .accessibilityHidden(true)
                Text(verbatim: title).font(PastelType.buttonLarge.font)
            }
        }
        .buttonStyle(PopoverControlStyle(kind: .primary, height: 44))
        .accessibilityLabel(title)
    }

    // MARK: Writing up

    @ViewBuilder
    private func writingUp(_ classes: [PopoverClass]) -> some View {
        let pastel = PastelChrome.unfiled
        // The one action sits inside the first card that needs a person, as the board draws it.
        let actionCard = model.waitingAction == nil ? nil : classes.first(where: \.strip.needsAttention)?.id
        bodyText(PopoverText.writingUpLead).padding(.horizontal, 2)

        // Every one of them, not a count: the question is "is *that* one safe?".
        VStack(spacing: 12) {
            ForEach(classes) { item in
                VStack(alignment: .leading, spacing: 10) {
                    // The words sit beside the title when both fit on a line, under it when not.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            classTitle(item).lineLimit(1)
                            Spacer(minLength: 0)
                            classWords(item, in: pastel).lineLimit(1)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            classTitle(item).lineLimit(2)
                            classWords(item, in: pastel).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    StageStripView(strip: item.strip, showsLabels: true)
                    if item.id == actionCard, let action = model.waitingAction {
                        waitingActionButton(action)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(
                    // Dashed pastel while it is on its way; a solid neutral rim once it needs a person.
                    RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous)
                        .strokeBorder(
                            item.strip.needsAttention ? PastelCards.neutralRim : pastel.fill,
                            style: StrokeStyle(lineWidth: 2, dash: item.strip.needsAttention ? [] : PastelChrome.dash)
                        )
                )
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(item.title). \(item.strip.accessibilityLabel)")
            }
        }

        // Waiting on the network needs no button: the queue retries by itself.
        if actionCard == nil, let action = model.waitingAction {
            waitingActionButton(action)
        }
    }

    private func classTitle(_ item: PopoverClass) -> some View {
        Text(verbatim: item.title)
            .font(PastelType.popoverCardTitle.font)
            .foregroundStyle(PastelCards.textPrimary)
    }

    private func classWords(_ item: PopoverClass, in pastel: PastelChrome.Pastel) -> some View {
        Text(verbatim: item.strip.words)
            .font(PastelType.statusLine.font)
            .foregroundStyle(pastel.fill)
    }

    private func waitingActionButton(_ action: WaitingSectionText.Action) -> some View {
        PastelButton(action.title) { actions.perform(action) }
            .pastelButton(.primary)
            .disabled(action == .finishTranscribing && model.isFinishingTranscription)
    }

    // MARK: Footer

    private var footer: some View {
        let footer = layout.footer
        return VStack(spacing: 10) {
            footerRow(footer)
            if footer.showsQuitLink { quitLink }
        }
    }

    /// Quit, kept findable while the footer is only Open library: quiet, under the row, and
    /// routed like every Quit through the app's confirmation while a class is recording.
    private var quitLink: some View {
        Button(action: actions.quit) {
            HStack(spacing: 6) {
                Text(verbatim: "Quit Murmur…")
                Text(verbatim: "⌘Q").foregroundStyle(PastelCards.textQuiet)
            }
            .font(PastelType.statusLine.font)
            .foregroundStyle(PastelCards.textTertiary)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("q", modifiers: .command)
        .accessibilityLabel("Quit Murmur")
    }

    private func footerRow(_ footer: PopoverLayout.Footer) -> some View {
        HStack(spacing: 8) {
            Button(action: actions.openLibrary) {
                HStack(spacing: 8) {
                    Text(verbatim: PopoverText.openLibrary)
                    Text(verbatim: "⌘L").foregroundStyle(PastelCards.textTertiary)
                }
            }
            .buttonStyle(PopoverControlStyle(kind: .secondary))
            .keyboardShortcut("l", modifiers: .command)
            .accessibilityLabel(PopoverText.openLibrary)

            if footer.showsGear {
                PastelMenuButton(
                    accessibilityLabel: "More", cornerRadius: PastelChrome.radiusControl, items: { gearItems }
                ) {
                    GearFace()
                }
                .help("Settings and more")
            }

            if footer.showsQuit {
                RoundedControl(systemImage: "power", label: "Quit Murmur", action: actions.quit)
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
        // ⌘, has no control of its own: Settings… is the first item of the gear's menu. It stays
        // bound while the gear is hidden.
        .background(
            Button("Settings…") { actions.openSettings(nil) }
                .keyboardShortcut(",", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        )
    }

    private var gearItems: [PastelMenuItem] {
        PopoverGearMenu.items(
            isDictationRecording: model.isDictationRecording, canStartDictation: model.canStartDictation,
            hasLastRecording: model.hasLastRecording, canCheckForUpdates: model.canCheckForUpdates,
            actions: actions
        )
    }
}

/// The gear's face: the 40pt rounded control, lightening on hover like Open library and Quit
/// beside it.
private struct GearFace: View {
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PastelChrome.radiusControl, style: .continuous)
        Image(systemName: "gearshape")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(PastelCards.textPrimary)
            .frame(width: PastelChrome.controlSize, height: PastelChrome.controlSize)
            .background(shape.fill(isHovering ? PastelCards.controlHover : PastelCards.control))
            .contentShape(shape)
            .onHover { isHovering = $0 }
    }
}

// MARK: - The popover's full-width controls

/// A full-width popover control at the 40pt control radius (12): white for the one action, grey
/// for the footer, outlined for Start recording. `PastelButtonStyle` is the 10-radius small
/// button; these are the boards' 40pt and 44pt ones.
struct PopoverControlStyle: ButtonStyle {
    enum Kind { case primary, secondary, outline }
    var kind: Kind
    var height: CGFloat = PastelChrome.controlSize

    func makeBody(configuration: Configuration) -> some View {
        PopoverControlBody(configuration: configuration, kind: kind, height: height)
    }
}

private struct PopoverControlBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: PopoverControlStyle.Kind
    let height: CGFloat

    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PastelChrome.radiusControl, style: .continuous)
        configuration.label
            .font(PastelType.button.font)
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(PastelCards.control, lineWidth: kind == .outline ? 1.5 : 0))
            .contentShape(shape)
            .onHover { isHovering = $0 }
            .focusable(isEnabled)
            .focused($isFocused)
            .focusEffectDisabled()
            .overlay {
                SelectionRing(radius: PastelChrome.radiusControl).opacity(isFocused && isEnabled ? 1 : 0)
            }
    }

    private var fill: Color {
        guard isEnabled else {
            return PastelButtonFace.disabledFill(face).map(Color.init(token:)) ?? .clear
        }
        let lit = configuration.isPressed || isHovering
        switch kind {
        case .primary: return lit ? PastelCards.primaryHover : PastelCards.primaryFill
        case .secondary: return lit ? PastelCards.controlHover : PastelCards.control
        case .outline: return lit ? PastelCards.raised : .clear
        }
    }

    private var foreground: Color {
        Color(token: isEnabled ? PastelButtonFace.label(face) : PastelButtonFace.disabledLabel(face))
    }

    private var face: PastelButtonFace.Kind {
        switch kind {
        case .primary: return .primary
        case .secondary: return .secondary
        case .outline: return .tertiary
        }
    }
}

private extension Color {
    init(token: HexColor) {
        self.init(.sRGB, red: token.red, green: token.green, blue: token.blue, opacity: 1)
    }
}

// MARK: - Live recording values

/// The elapsed time and a short history of levels for the recording panel.
///
/// `MeetingRecorder` is not observable and its one progress hook belongs to the menu-bar icon, so
/// this polls it while the popover is open: 20 times a second, or once a second under Reduce
/// Motion (DESIGN.md › Motion). Nothing runs while the popover is closed.
@MainActor
@Observable
final class RecordingMeter {
    private(set) var levels: [Float]
    private(set) var elapsed: TimeInterval

    @ObservationIgnored private var timer: Timer?

    init(levels: [Float] = Array(repeating: 0, count: 22), elapsed: TimeInterval = 0) {
        self.levels = levels
        self.elapsed = elapsed
    }

    func follow(level: @escaping @MainActor () -> Float, elapsed: @escaping @MainActor () -> TimeInterval) {
        stop()
        self.elapsed = elapsed()
        let interval = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1.0 : 0.05
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.levels.removeFirst()
                self.levels.append(level())
                self.elapsed = elapsed()
            }
        }
        // `.common`, so it keeps ticking while a menu or a drag is tracking.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

// MARK: - Recent lectures

/// The two most recent lectures with notes, as pastel cards in their folder's colour.
///
/// Read from the server when the popover opens; on any failure the popover simply shows no cards,
/// because "can't reach Murmur" is the Library's message to give, not this glance's.
@MainActor
@Observable
final class PopoverRecents {
    private(set) var cards: [PopoverRecent] = []

    func load(from reader: any LibraryReading) async {
        do {
            async let captures = reader.listCaptures(in: .all)
            async let folders = reader.listFolders()
            cards = PopoverRecent.pick(from: try await captures, folders: try await folders, now: Date())
        } catch {
            murmurLog(.debug, Log.ui, "ui", "popover recents not loaded: \(error.localizedDescription)")
        }
    }
}

// MARK: - Closing the popover

/// Closes the `MenuBarExtra` window before another window opens, so the popover is not left
/// floating over Settings or the Library.
@MainActor
enum PopoverWindow {
    static func close() {
        for window in NSApp.windows where window.isVisible && window.className.contains("MenuBarExtraWindow") {
            window.close()
        }
    }
}
