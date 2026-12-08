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

    var body: some View {
        PopoverBody(model: model, meter: meter, actions: actions)
            .task { await loadRecents() }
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
            startRefusal: PopoverContent.startRecordingRefusal(inputs),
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
            hasLastRecording: !state.engine.lastSamples.isEmpty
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
            quit: { NSApplication.shared.terminate(nil) }
        )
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
}

struct PopoverActions {
    var startRecording: () -> Void = {}
    var stopRecording: () -> Void = {}
    var openLibrary: () -> Void = {}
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
            switch model.content {
            case .recording(let writeFailure):
                recording(writeFailure: writeFailure)
            case .writingUp(let classes):
                writingUp(classes)
            case .notConnected:
                notConnected
                idle(showsRecents: false)
            case .speechModelMissing(let reason):
                speechModelMissing(reason: reason)
                idle(showsRecents: false)
            case .gettingSpeechModel(let detail):
                gettingSpeechModel(detail: detail)
                idle(showsRecents: false)
            case .idle:
                idle(showsRecents: true)
            }
            footer
        }
        .padding(16)
        .frame(width: PastelChrome.popoverWidth, alignment: .leading)
        .background(PastelCards.charcoal)
        .background(DarkWindowAppearance())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.content.badge)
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

    /// Solid neutral rim on a raised panel: it needs the user.
    private func speechModelMissing(reason: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: PopoverText.speechModelMissingTitle)
                    .font(PastelType.popoverStatement.font)
                    .foregroundStyle(PastelCards.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                bodyText(PopoverText.speechModelMissingBody(reason: reason))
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
            HStack(spacing: 8) {
                Button(PopoverText.tryAgain, action: actions.retryModel)
                    .buttonStyle(PopoverControlStyle(kind: .primary))
                Button("Settings…") { actions.openSettings(.speechModel) }
                    .buttonStyle(PopoverControlStyle(kind: .secondary))
            }
        }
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

    @ViewBuilder
    private func idle(showsRecents: Bool) -> some View {
        dictationPanel
        VStack(alignment: .leading, spacing: 10) {
            bodyText(PopoverText.offerExplanation)
            startRecordingButton
        }
        .padding(.horizontal, 2)
        if showsRecents, !model.recents.isEmpty { recentCards }
    }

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
                Button(action: actions.openLibrary) {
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
        startRecordingButton.padding(.horizontal, 2)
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

            PastelMenuButton(accessibilityLabel: "More", items: { moreItems }) {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(PastelCards.textPrimary)
                    .frame(width: PastelChrome.controlSize, height: PastelChrome.controlSize)
                    .background(
                        RoundedRectangle(cornerRadius: PastelChrome.radiusControl, style: .continuous)
                            .fill(PastelCards.control)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: PastelChrome.radiusControl))
            }
            .help("Settings and more")

            RoundedControl(systemImage: "power", label: "Quit Murmur", action: actions.quit)
                .keyboardShortcut("q", modifiers: .command)
        }
        // ⌘, has no control of its own: Settings… is the first item of the gear's menu.
        .background(
            Button("Settings…") { actions.openSettings(nil) }
                .keyboardShortcut(",", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        )
    }

    /// Everything the old menu offered that has no control of its own, so no capability is lost.
    private var moreItems: [PastelMenuItem] {
        var items: [PastelMenuItem] = [
            .action("Settings…") { actions.openSettings(nil) },
            .action(UpdateText.checkForUpdates, isEnabled: AppUpdater.shared.canCheckForUpdates) {
                actions.checkForUpdates()
            },
            .action("Permissions & Setup…") { actions.openPermissions() },
            .action(DriveExportText.exportAllMenuCommand) { actions.exportAllToDrive() },
            .separator,
            .action(
                model.isDictationRecording ? "Stop Dictation" : "Start Dictation",
                isEnabled: model.canStartDictation || model.isDictationRecording
            ) { actions.toggleDictation() },
            .action("Open Meeting Recordings") { actions.openRecordings() },
            .action("Open Log") { actions.openLog() },
        ]
        if model.hasLastRecording {
            items.append(.action("Save Last Recording to Downloads") { actions.saveLastRecording() })
        }
        items.append(.separator)
        items.append(.action("Quit Murmur") { actions.quit() })
        return items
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
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PastelChrome.radiusControl, style: .continuous)
        configuration.label
            .font(PastelType.button.font)
            .foregroundStyle(kind == .primary ? PastelCards.inkOnCard : PastelCards.textPrimary)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(PastelCards.control, lineWidth: kind == .outline ? 1.5 : 0))
            .contentShape(shape)
            .onHover { isHovering = $0 }
    }

    private var fill: Color {
        let lit = isEnabled && (configuration.isPressed || isHovering)
        switch kind {
        case .primary: return lit ? PastelCards.primaryHover : PastelCards.primaryFill
        case .secondary: return lit ? PastelCards.controlHover : PastelCards.control
        case .outline: return lit ? PastelCards.raised : .clear
        }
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
