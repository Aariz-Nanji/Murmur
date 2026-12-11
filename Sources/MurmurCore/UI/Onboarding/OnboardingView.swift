import AppKit
import Combine
import MurmurKit
import SwiftUI

/// First-run setup (§3.4, M1), in Design D · Pastel Cards.
///
/// The view draws; `OnboardingFlow` decides. Every step shows its real current status, explains a
/// permission before macOS asks for it, and offers the exact System Settings pane when the answer
/// was no. The microphone is re-read whenever Murmur becomes active again — which is what happens
/// when someone comes back from System Settings — and a denied microphone is never re-prompted.
///
/// Keyboard: Return is the default (white) button, Escape is Set Up Later, Tab reaches every
/// button and draws the D selection ring on it, Space presses the focused one.
struct OnboardingView: View {
    @Bindable var state: AppState
    @State private var flow: OnboardingFlow

    @State private var testFieldText = ""
    @State private var sawKeyDown = false
    @State private var sawKeyUp = false
    @State private var confirmsPermissionReset = false
    /// Whether the hotkey's event tap is up, as of the last time this view started it or looked.
    /// `HotkeyManager` is not observable, so the answer is kept here for the permission steps.
    @State private var listenerRunning = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(state: AppState) {
        self.state = state
        let flow = OnboardingFlow(
            microphone: MicrophonePermissions.forLaunch(),
            completion: state.settings
        )
        #if DEBUG
        // `MURMUR_DEBUG_ONBOARDING_STEP=microphone` opens on that step, for screenshots.
        if let raw = ProcessInfo.processInfo.environment["MURMUR_DEBUG_ONBOARDING_STEP"],
           let step = OnboardingStep.allCases.first(where: { "\($0)" == raw }) {
            flow.jump(to: step)
        }
        #endif
        _flow = State(initialValue: flow)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                content
                    .id(flow.step)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 4)))
                    .padding(.horizontal, 32)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollContentBackground(.hidden)
            Rectangle().fill(PastelCards.hairline).frame(height: 1)
            footer
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: flow.step)
        .background(PastelCards.charcoal)
        .foregroundStyle(PastelCards.textPrimary)
        .background(DarkWindowAppearance())
        .environment(\.colorScheme, .dark)
        // Back from System Settings, by any route, every permission is read again. See the
        // modifier for why there are three routes.
        .rechecksPermissionsOnReturn(state.engine.permissions, source: "onboarding") {
            flow.refreshMicrophone()
        }
        .onAppear {
            flow.refreshMicrophone()
            updateHotkeyCapture()
            #if DEBUG
            OnboardingDebugDriver.runIfAsked(
                flow: flow,
                modelReady: { state.engine.models.state.isReady },
                permissionGranted: { step in
                    switch step {
                    case .accessibility: return state.engine.permissions.status(for: .accessibility).isGranted
                    case .inputMonitoring: return state.engine.permissions.status(for: .inputMonitoring).isGranted
                    default: return false
                    }
                }
            )
            #endif
        }
        .onDisappear {
            state.engine.hotkeys.isCapturingForTest = false
        }
        // The permissions poll (1 Hz while this window is open) sees a switch flipped in System
        // Settings even while Murmur stays in the background beside it.
        .onChange(of: state.engine.permissions.microphone) { _, _ in flow.refreshMicrophone() }
        // Accessibility or Input Monitoring just turned on: try rebuilding the event tap in place,
        // which often works without a relaunch. Continue is already showing either way.
        .onChange(of: state.engine.permissions.accessibility) { _, now in
            if now.isGranted { Task { @MainActor in restartHotkeys() } }
        }
        .onChange(of: state.engine.permissions.inputMonitoring) { _, now in
            if now.isGranted { Task { @MainActor in restartHotkeys() } }
        }
        .onAppear { listenerRunning = state.engine.hotkeys.isTapAlive }
        .onChange(of: flow.step) { _, _ in
            listenerRunning = state.engine.hotkeys.isTapAlive
            updateHotkeyCapture()
        }
        .onChange(of: flow.microphone) { old, access in
            murmurLog(.info, Log.permissions, "onboarding", "microphone \(old.rawValue) -> \(access.rawValue)")
            // Out of the view update, deliberately. Both of these reach into AppKit and
            // AVFoundation, and AVAudioEngine reports a bad graph by raising an Objective-C
            // exception; raised from inside SwiftUI's update, AppKit swallows it halfway through
            // that update — which is how this step got stuck after "Allow" (see `prewarm()`).
            Task { @MainActor in
                state.engine.permissions.refresh()
                // The audio engine does not touch the microphone until it may; warm it now so the
                // first dictation is as fast as every one after it.
                if access == .granted { state.engine.recorder.prewarm() }
            }
        }
    }

    // MARK: - Chrome

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(flow.stepLabel)
                .font(PastelCards.label)
                .foregroundStyle(PastelCards.textTertiary)
                .accessibilityLabel("Step \(flow.position) of \(flow.count), \(flow.step.title)")
            // Named stages, drawn as a strip: done in the pastel, the current one dimmed, the rest
            // pending grey. Decoration — the label above says the same thing in words.
            HStack(spacing: 4) {
                ForEach(OnboardingFlow.steps) { step in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(segmentColour(step))
                        .frame(height: 5)
                }
            }
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 32)
        .padding(.top, 24)
        .padding(.bottom, 16)
    }

    private func segmentColour(_ step: OnboardingStep) -> Color {
        if step.rawValue < flow.step.rawValue { return PastelCards.cyan }
        if step == flow.step { return PastelCards.textPrimary }
        return PastelCards.controlHover
    }

    private var footer: some View {
        HStack(spacing: 10) {
            PastelButton("Set Up Later") { OnboardingPresenter.close() }
                .pastelButton(.tertiary)
                .keyboardShortcut(.cancelAction)
                .help("Close setup. It opens again the next time Murmur starts.")
            Spacer(minLength: 8)
            if flow.canGoBack {
                PastelButton("Back") { flow.goBack(from: flow.step) }
                    .pastelButton(.secondary)
                    .keyboardShortcut("[", modifiers: .command)
            }
            footerActions
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 18)
    }

    @ViewBuilder
    private var footerActions: some View {
        switch flow.step {
        case .welcome:
            primary("Get Started") { flow.advance(from: .welcome) }

        case .microphone:
            let actions = flow.microphoneActions
            if let secondary = actions.secondary {
                PastelButton(secondary.title) { Task { await flow.perform(secondary) } }
                    .pastelButton(.secondary)
            }
            primary(actions.primary.title, hint: hint(for: actions.primary)) {
                Task { await flow.perform(actions.primary) }
            }
            .disabled(!flow.isMicrophonePrimaryEnabled)

        case .accessibility, .inputMonitoring:
            let permission: PermissionsManager.Permission = flow.step == .accessibility ? .accessibility : .inputMonitoring
            if state.engine.permissions.status(for: permission).isGranted {
                primary("Continue") { flow.advance(from: flow.step) }
            } else {
                primary("Grant Access", hint: "Asks macOS, then opens \(permission.title) in System Settings") {
                    Task { await state.engine.permissions.request(permission) }
                }
            }

        case .speechModel:
            switch state.engine.models.state {
            case .idle:
                PastelButton("Skip for Now") { flow.advance(from: .speechModel) }
                    .pastelButton(.secondary)
                primary("Download Model") { state.engine.models.load() }
            case .failed:
                PastelButton("Skip for Now") { flow.advance(from: .speechModel) }
                    .pastelButton(.secondary)
                primary("Try Again") { state.engine.models.load() }
            default:
                primary("Continue") { flow.advance(from: .speechModel) }
            }

        case .firstRecording:
            primary("Continue") { flow.advance(from: .firstRecording) }

        case .classRecording:
            primary("Finish") {
                flow.finish()
                OnboardingPresenter.close()
            }
        }
    }

    private func primary(_ title: String, hint: String? = nil, action: @escaping () -> Void) -> some View {
        PastelButton(title, action: action)
            .pastelButton(.primary)
            .keyboardShortcut(.defaultAction)
            .accessibilityHint(hint ?? "")
    }

    private func hint(for action: MicrophoneStepAction) -> String? {
        switch action {
        case .askSystem: return "macOS asks whether Murmur may use the microphone"
        case .openSystemSettings: return "Opens Privacy & Security, Microphone, in System Settings"
        default: return nil
        }
    }

    private func updateHotkeyCapture() {
        let testing = flow.step == .firstRecording
        state.engine.hotkeys.isCapturingForTest = testing
        guard testing else { return }
        state.engine.hotkeys.testObserver = { event in
            switch event {
            case .keyDown: sawKeyDown = true
            case .keyUp: sawKeyUp = true
            default: break
            }
        }
    }

    // MARK: - Steps

    @ViewBuilder
    private var content: some View {
        switch flow.step {
        case .welcome: welcomeStep
        case .microphone: microphoneStep
        case .accessibility: permissionStep(.accessibility)
        case .inputMonitoring: permissionStep(.inputMonitoring)
        case .speechModel: speechModelStep
        case .firstRecording: firstRecordingStep
        case .classRecording: classRecordingStep
        }
    }

    // MARK: Welcome

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            stepTitle("Set up Murmur")
            lead("Hold a key and talk, and your words are typed wherever you're working. Murmur can also record an online class and write up notes on it.")
            bodyText("Speech is transcribed on this Mac. Setup asks for three macOS permissions one at a time, and says what each is for before macOS asks. Then it downloads the speech model.")

            PastelPanel {
                ForEach(PermissionsManager.Permission.allCases) { permission in
                    checklistRow(
                        title: permission.title,
                        detail: welcomeDetail(permission),
                        chip: permission == .microphone
                            ? microphoneChip(flow.microphone)
                            : permissionChip(state.engine.permissions.status(for: permission))
                    )
                }
                checklistRow(
                    title: "Speech model",
                    detail: "About 600 MB, downloaded once.",
                    chip: state.engine.models.state.isReady
                        ? ("Ready", "checkmark")
                        : ("Not downloaded yet", "circle.dashed")
                )
            }
        }
    }

    private func welcomeDetail(_ permission: PermissionsManager.Permission) -> String {
        switch permission {
        case .microphone: return "To hear you while you dictate."
        case .accessibility: return "To type the text into the app you're using."
        case .inputMonitoring: return "To notice your dictation key in any app."
        }
    }

    private func checklistRow(title: String, detail: String, chip: (String, String)) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(PastelCards.font(14, .semibold))
                Text(detail)
                    .font(PastelCards.detail)
                    .foregroundStyle(PastelCards.textQuiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            PastelChip(text: chip.0, systemImage: chip.1)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Microphone

    @ViewBuilder
    private var microphoneStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch flow.microphone {
            case .notDetermined:
                stepTitle("Murmur needs the microphone")
                lead("Murmur listens while you hold your dictation key, and during a class you chose to record, so your own questions are in the transcript.")
                bodyText("Speech is transcribed on this Mac.")
                PastelInstructionCard(
                    systemImage: "mic",
                    text: "Next, macOS asks whether Murmur may use the microphone. Choose Allow."
                )

            case .granted:
                stepTitle("The microphone is on")
                PastelChip(text: "Allowed", systemImage: "checkmark")
                lead("Murmur can hear you while you dictate.")

            case .denied:
                stepTitle("The microphone is off for Murmur")
                lead("Dictation doesn't work without it, and a class recording won't include your voice. Murmur won't ask again; macOS only lets you turn it on in System Settings.")
                PastelInstructionCard(
                    systemImage: "mic.slash",
                    text: "System Settings › Privacy & Security › Microphone. Turn on Murmur, then come back here."
                )
                bodyText("Murmur notices as soon as you turn it on. You don't need to restart Murmur.")
                if !state.engine.permissions.duplicateCopies.isEmpty {
                    PastelPanel(needsYou: true) {
                        PastelChip(text: "More than one copy", systemImage: "exclamationmark.circle")
                        detailText("System Settings lists every copy of Murmur under the same name, so it's easy to turn on the wrong one. This copy is \(Bundle.main.bundleURL.path).")
                    }
                }

            case .restricted:
                stepTitle("The microphone is restricted on this Mac")
                lead("Screen Time or whoever manages this Mac controls microphone access, so the switch in System Settings is greyed out. Only the person who set the restriction can change it.")
                PastelPanel(needsYou: true) {
                    PastelChip(text: "Restricted", systemImage: "lock")
                    bodyText("Until it changes, dictation doesn't work and a class recording won't include your voice. You can finish the rest of setup now.")
                }
            }
        }
    }

    // MARK: Accessibility and Input Monitoring

    /// Rebuilds the event tap in place (which often works without a relaunch) and keeps whether
    /// it came up, so a granted step can offer Quit & Reopen when it did not.
    private func restartHotkeys() {
        listenerRunning = state.engine.startHotkeys() == .running && state.engine.hotkeys.isTapAlive
    }

    private func permissionStep(_ permission: PermissionsManager.Permission) -> some View {
        let permissions = state.engine.permissions
        let status = permissions.status(for: permission)
        let paneName = permission.pane.systemSettingsName()
        let showsRelaunch = OnboardingRelaunchPolicy.showsRelaunch(
            permissionGranted: status.isGranted,
            hotkeyPermissionsGranted: permissions.accessibility.isGranted && permissions.inputMonitoring.isGranted,
            listenerRunning: listenerRunning,
            needsRelaunch: permissions.needsRelaunch
        )
        return VStack(alignment: .leading, spacing: 18) {
            stepTitle(permission.title)
            PastelChip(text: permissionChip(status).0, systemImage: permissionChip(status).1)
            lead(permission.why)

            if status.isGranted && showsRelaunch {
                PastelPanel(needsYou: true) {
                    bodyText("macOS has allowed Murmur, but your hotkey isn't listening yet. macOS applies this permission when Murmur starts, so quit and reopen Murmur.")
                    PastelButton(PermissionAction.quitAndReopen.title) { permissions.relaunch() }
                        .pastelButton(.secondary)
                }
            }

            if !status.isGranted {
                PastelInstructionCard(
                    systemImage: permission == .accessibility ? "keyboard" : "command",
                    text: "System Settings › Privacy & Security › \(paneName). Turn on Murmur, then come back here. Murmur checks automatically."
                )

                if showsRelaunch {
                    PastelButton(PermissionAction.quitAndReopen.title) { permissions.relaunch() }
                        .pastelButton(.secondary)
                }

                if !state.engine.permissions.duplicateCopies.isEmpty {
                    PastelPanel(needsYou: true) {
                        PastelChip(text: "More than one copy", systemImage: "exclamationmark.circle")
                        detailText("System Settings lists every copy of Murmur under the same name, so it's easy to turn on the wrong one. This copy is \(Bundle.main.bundleURL.path).")
                    }
                }

                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        detailText("macOS often doesn't add Murmur to this list by itself. You add it by hand once.")
                        detailText("1. In System Settings, click + under the list.")
                        detailText("2. Press ⇧⌘G in the file picker and paste the path below, or drag Murmur in from Finder.")
                        detailText("3. Turn on the switch next to Murmur, then choose Quit & Reopen Murmur.")
                        HStack(spacing: 8) {
                            Text(state.engine.permissions.appPath)
                                .font(PastelCards.mono)
                                .foregroundStyle(PastelCards.textSecondary)
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            PastelButton("Copy Path") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(state.engine.permissions.appPath, forType: .string)
                            }
                            .pastelButton(.secondary)
                        }
                        HStack(spacing: 10) {
                            PastelButton("Show Murmur in Finder") { state.engine.permissions.revealAppInFinder() }
                                .pastelButton(.secondary)
                            PastelButton(PermissionAction.quitAndReopen.title) { state.engine.permissions.relaunch() }
                                .pastelButton(.secondary)
                            PastelButton("Reset Permissions and Relaunch…") {
                                confirmsPermissionReset = true
                            }
                            .pastelButton(.tertiary)
                            .help("Clears Murmur's entries in Privacy & Security so you can turn them on again. Only affects Murmur.")
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("If Murmur isn't in the list").font(PastelCards.font(14, .semibold))
                }
                .tint(PastelCards.textSecondary)
                .confirmationDialog(
                    "Reset Murmur’s permissions and relaunch?",
                    isPresented: $confirmsPermissionReset
                ) {
                    Button("Reset and Relaunch", role: .destructive) {
                        state.engine.permissions.resetAllAndRelaunch()
                    }
                } message: {
                    Text(verbatim: "Clears Murmur’s entries in Privacy & Security so you can turn them on again. Only affects Murmur.")
                }
            }
        }
    }

    // MARK: Speech model

    private var speechModelStep: some View {
        let models = state.engine.models
        return VStack(alignment: .leading, spacing: 18) {
            stepTitle("Speech model")
            switch models.state {
            case .ready:
                PastelChip(text: "Ready", systemImage: "checkmark")
                lead("Using \(models.engine.displayName), \(models.diskUsageDescription) on disk.")

            case .downloading(let progress):
                PastelChip(text: "Downloading", systemImage: "arrow.down")
                PastelPanel {
                    HStack {
                        Text(progress.description).font(PastelCards.body)
                        Spacer()
                        // A download may show percent; transcription and notes never do.
                        Text("\(Int((progress.fraction * 100).rounded()))%")
                            .font(PastelCards.body.monospacedDigit())
                            .foregroundStyle(PastelCards.textSecondary)
                    }
                    ProgressView(value: progress.fraction)
                        .tint(PastelCards.textPrimary)
                        .accessibilityLabel("Speech model download")
                }
                bodyText("About 600 MB, downloaded once. You can carry on with setup while it downloads.")

            case .loading, .warmingUp:
                PastelChip(text: models.state.summary, systemImage: "hourglass")
                bodyText("Nearly there. You can carry on with setup.")

            case .failed(let message):
                PastelPanel(needsYou: true) {
                    PastelChip(text: "Download failed", systemImage: "exclamationmark.circle")
                    Text(message).font(PastelCards.body)
                    detailText("Dictation and transcription wait until the model is here. Try again, or skip and download it later from Settings.")
                }

            case .idle:
                lead("Murmur needs a speech model before it can transcribe.")
                bodyText("About 600 MB, downloaded once.")
            }
        }
    }

    // MARK: First recording

    private var firstRecordingStep: some View {
        let key = state.settings.hotkey.displayName
        return VStack(alignment: .leading, spacing: 18) {
            stepTitle("Your first recording")

            PastelPanel {
                sectionHeading("Dictate", systemImage: "mic")
                bodyText("Hold \(key), speak, then let go. Murmur types what you said where your cursor is.")
                if state.settings.toggleEnabled {
                    bodyText("Press \(key) twice to keep going hands-free, and once more to stop.")
                }
                bodyText("Or click Murmur in the menu bar, open the gear menu, and choose Start Dictation.")
            }

            PastelPanel {
                HStack(spacing: 16) {
                    checkRow("Key press received", done: sawKeyDown)
                    checkRow("Key release received", done: sawKeyUp)
                }
                if sawKeyDown && sawKeyUp {
                    Text("Your hotkey works.").font(PastelCards.font(14, .semibold))
                } else {
                    detailText("Nothing yet. Hold and release \(key).")
                }
                Text("Try it here:").font(PastelCards.detail).foregroundStyle(PastelCards.textQuiet)
                TextEditor(text: $testFieldText)
                    .font(PastelCards.body)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(height: 72)
                    .background(RoundedRectangle(cornerRadius: 10).fill(PastelCards.control))
                    .accessibilityLabel("Practice field")
            }

            if !sawKeyDown {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        detailText("Another app may have claimed the key. Raycast, Alfred and Karabiner-Elements can all bind bare modifier keys. Check their settings, or choose a different key in Murmur's Dictation settings.")
                        PastelButton("Open Dictation Settings") {
                            SettingsNavigation.shared.tab = .dictation
                            WindowPresenter.settings.show()
                        }
                            .pastelButton(.secondary)
                    }
                    .padding(.top, 8)
                } label: {
                    Text("If nothing happens").font(PastelCards.font(14, .semibold))
                }
                .tint(PastelCards.textSecondary)
            }
        }
    }

    private func checkRow(_ label: String, done: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(done ? PastelCards.textPrimary : PastelCards.textQuiet)
                .accessibilityHidden(true)
            Text(label).font(PastelCards.detail)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Yes" : "Not yet")
    }

    // MARK: Recording classes

    private var classRecordingStep: some View {
        let permissions = state.engine.permissions
        let condition = permissions.condition(of: .screenRecording)
        let paneName = PrivacyPane.screenRecording.systemSettingsName()
        return VStack(alignment: .leading, spacing: 18) {
            stepTitle("Recording classes")
            PastelChip(text: condition.statusText, systemImage: screenRecordingChipSymbol(condition))
            lead("To record a class, Murmur needs Screen Recording, because the lecturer's voice comes out of your speakers, not into your microphone.")
            bodyText("It's optional. Dictation works without it, and you can turn it on later from Permissions & Setup in the menu bar or in Settings.")

            switch condition {
            case .allowed, .restricted, .notAsked:
                EmptyView()

            case .notAllowed:
                HStack(spacing: 10) {
                    PastelButton("Allow Screen Recording") { _ = permissions.requestScreenRecording() }
                        .pastelButton(.secondary)
                    PastelButton(PermissionAction.takeMeThere.title) { permissions.openScreenRecordingSettings() }
                        .pastelButton(.secondary)
                        .accessibilityHint("Opens Privacy & Security, \(paneName), in System Settings")
                }
                PastelInstructionCard(
                    systemImage: "rectangle.dashed.badge.record",
                    text: "System Settings › Privacy & Security › \(paneName). Turn on Murmur, then come back here. macOS applies this permission when Murmur starts, so Murmur will offer to quit and reopen."
                )

            case .needsRestart:
                PastelInstructionCard(
                    systemImage: "arrow.clockwise",
                    text: "Screen Recording is on, but macOS applies it when Murmur starts. Quit and reopen Murmur before you record a class."
                )
                PastelButton(PermissionAction.quitAndReopen.title) { permissions.relaunch() }
                    .pastelButton(.secondary)
            }
        }
    }

    // MARK: - Text

    private func stepTitle(_ text: String) -> some View {
        Text(text)
            .font(PastelCards.title)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func lead(_ text: String) -> some View {
        Text(text)
            .font(PastelCards.lead)
            .foregroundStyle(PastelCards.textBody)
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func bodyText(_ text: String) -> some View {
        Text(text)
            .font(PastelCards.body)
            .foregroundStyle(PastelCards.textSecondary)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func detailText(_ text: String) -> some View {
        Text(text)
            .font(PastelCards.detail)
            .foregroundStyle(PastelCards.textSecondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func sectionHeading(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(PastelCards.font(15, .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Status words

    private func microphoneChip(_ access: MicrophoneAccess) -> (String, String) {
        switch access {
        case .granted: return ("Allowed", "checkmark")
        case .notDetermined: return ("Not asked yet", "circle.dashed")
        case .denied: return ("Off", "mic.slash")
        case .restricted: return ("Restricted", "lock")
        }
    }

    private func screenRecordingChipSymbol(_ condition: PermissionCondition) -> String {
        switch condition {
        case .allowed: return "checkmark"
        case .needsRestart: return "arrow.clockwise"
        case .restricted: return "lock"
        case .notAsked, .notAllowed: return "circle.dashed"
        }
    }

    private func permissionChip(_ status: PermissionsManager.Status) -> (String, String) {
        switch status {
        case .granted: return ("Allowed", "checkmark")
        case .notDetermined: return ("Not asked yet", "circle.dashed")
        case .denied: return ("Not allowed yet", "circle.dashed")
        }
    }
}


/// When an Accessibility or Input Monitoring step offers Quit & Reopen Murmur.
///
/// macOS applies these two permissions to a process when it starts, so a switch turned on
/// mid-session may leave the event tap unable to start until Murmur relaunches. The step used to
/// offer the relaunch only while the permission was still off, which hid it in exactly the case
/// it exists for: granted, and the listener still not running.
enum OnboardingRelaunchPolicy {
    static func showsRelaunch(
        permissionGranted: Bool, hotkeyPermissionsGranted: Bool, listenerRunning: Bool, needsRelaunch: Bool
    ) -> Bool {
        if permissionGranted {
            // The tap needs both permissions; with one still off, the next step is that one.
            return hotkeyPermissionsGranted && !listenerRunning
        }
        return needsRelaunch
    }
}
