import AppKit
import MurmurKit
import SwiftUI

/// The Settings window (FR-7). Everything persisted through `Settings`, except the Drive tab, whose
/// state is the server's and lives in `DriveSettingsModel`.
struct SettingsView: View {
    @Bindable var state: AppState

    var body: some View {
        TabView {
            GeneralSettingsTab(state: state)
                .tabItem { Label("General", systemImage: "gearshape") }
            DictationSettingsTab(state: state)
                .tabItem { Label("Dictation", systemImage: "mic") }
            PermissionsSettingsTab(state: state).tabItem { Label("Permissions", systemImage: "hand.raised") }
            ModelSettingsTab(state: state)
                .tabItem { Label("Model", systemImage: "brain") }
            AccountSettingsTab(state: state)
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
            DriveSettingsTab(model: .shared)
                .tabItem { Label(DriveExportText.settingsTab, systemImage: "externaldrive") }
            AdvancedSettingsTab(state: state)
                .tabItem { Label("Advanced", systemImage: "slider.horizontal.3") }
        }
        .frame(width: 520)
        .onDisappear { state.engine.applySettings() }
    }
}

// MARK: - General

private struct GeneralSettingsTab: View {
    @Bindable var state: AppState
    @State private var launchAtLogin = false
    /// Mirrored so the picker redraws on a click: `AppSettings` reads straight from UserDefaults,
    /// which Observation cannot see change.
    @State private var appIcon = AppSettings.shared.appIcon

    var body: some View {
        Form {
            Section {
                Toggle("Launch Murmur at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        state.settings.launchAtLogin = newValue
                    }
                Toggle("Play a sound when recording starts and stops", isOn: Binding(
                    get: { state.settings.playSounds },
                    set: { state.settings.playSounds = $0 }
                ))

                Toggle("Show Murmur in the Dock", isOn: Binding(
                    get: { state.settings.showInDock },
                    set: {
                        state.settings.showInDock = $0
                        state.applyActivationPolicy()
                    }
                ))
                Text("Off by default so Murmur stays out of the way. Turn this on to reach it from the Dock and ⌘-Tab instead of the menu bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(AppIconText.sectionTitle) {
                AppIconPicker(selection: Binding(
                    get: { appIcon },
                    set: {
                        appIcon = $0
                        AppIconDock.choose($0, settings: state.settings)
                    }
                ))
                Text(AppIconText.macFootnote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Meetings") {
                // The undo for a "Never" clicked by mistake. One click on a panel that appears
                // mid-sentence turns capture off for that app for good, and before this there was
                // no way back: the next lecture in it is simply never offered.
                let never = state.meetingWatcher.suppressedAppNames
                if never.isEmpty {
                    Text("Murmur offers to record when a call starts. It never starts on its own.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("Never offered for", value: never.joined(separator: ", "))
                    Button("Offer for these again") {
                        state.meetingWatcher.clearSuppressions()
                    }
                }
            }

            UpdateSettingsSection()
            Section("Recording indicator") {
                Picker("Position", selection: Binding(
                    get: { state.settings.hudPosition },
                    set: {
                        state.settings.hudPosition = $0
                        state.engine.applySettings()
                    }
                )) {
                    ForEach(HUDPosition.allCases) { position in
                        Text(position.displayName).tag(position)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            launchAtLogin = state.settings.launchAtLogin
            appIcon = state.settings.appIcon
        }
    }
}

/// Icon 4's colourways as a row of Dock-style tiles, Default first. The chosen one carries the
/// system accent ring and a check, like the swatches in System Settings › Appearance.
private struct AppIconPicker: View {
    @Binding var selection: AppIconVariant

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: 4)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(AppIconVariant.allCases) { variant in
                let isSelected = variant == selection
                Button { selection = variant } label: {
                    VStack(spacing: 6) {
                        Image(nsImage: AppIconDock.image(for: variant))
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 56, height: 56)
                            .padding(3)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2.5)
                            )
                            .overlay(alignment: .topTrailing) {
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, Color.accentColor)
                                        .font(.system(size: 16))
                                        .offset(x: 3, y: -3)
                                }
                            }
                        Text(variant.pickerTitle)
                            .font(.caption)
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AppIconText.accessibilityLabel(variant, selected: isSelected))
                .accessibilityAddTraits(.isButton)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Dictation

private struct DictationSettingsTab: View {
    @Bindable var state: AppState
    @State private var isRecordingShortcut = false

    var body: some View {
        Form {
            Section("Hotkey") {
                Picker("Hold to dictate", selection: Binding(
                    get: { state.settings.hotkey },
                    set: { applyPreset($0) }
                )) {
                    ForEach(HotkeyConfig.presets, id: \.self) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                    if case .custom = state.settings.hotkey {
                        Text(state.settings.hotkey.displayName).tag(state.settings.hotkey)
                    }
                }
                Text(state.settings.hotkey.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ShortcutRecorder(isRecording: $isRecordingShortcut) { keyCode, modifiers in
                    state.settings.hotkey = .custom(keyCode: keyCode, modifiers: modifiers)
                    state.engine.startHotkeys()
                }

                LabeledContent("Event tap") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.engine.hotkeys.isTapAlive ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(state.engine.hotkeys.isTapAlive ? "Listening" : "Not listening")
                            .font(.caption)
                    }
                }
            }

            Section("Modes") {
                Toggle("Hold the key to talk", isOn: Binding(
                    get: { state.settings.holdEnabled },
                    set: { state.settings.holdEnabled = $0 }
                ))
                Toggle("Double-tap for hands-free mode", isOn: Binding(
                    get: { state.settings.toggleEnabled },
                    set: {
                        state.settings.toggleEnabled = $0
                        state.engine.startHotkeys()
                    }
                ))
            }

            Section("Limits") {
                LabeledContent("Ignore recordings shorter than") {
                    HStack {
                        Slider(
                            value: Binding(
                                get: { state.settings.minRecordingDuration },
                                set: { state.settings.minRecordingDuration = $0 }
                            ),
                            in: 0.1...1.5,
                            step: 0.05
                        )
                        Text("\(Int(state.settings.minRecordingDuration * 1000)) ms")
                            .monospacedDigit()
                            .frame(width: 60, alignment: .trailing)
                    }
                }
                Picker("Stop recording after", selection: Binding(
                    get: { state.settings.maxRecordingDuration },
                    set: {
                        state.settings.maxRecordingDuration = $0
                        state.engine.applySettings()
                    }
                )) {
                    Text("1 minute").tag(TimeInterval(60))
                    Text("5 minutes").tag(TimeInterval(300))
                    Text("15 minutes").tag(TimeInterval(900))
                }
            }
        }
        .formStyle(.grouped)
    }

    private func applyPreset(_ config: HotkeyConfig) {
        state.settings.hotkey = config
        state.engine.startHotkeys()
    }
}

/// Records a custom key combination.
///
/// Written by hand rather than pulling in a dependency: a local `NSEvent` monitor is a dozen
/// lines, and it keeps the app free of a package that would need its own resource bundle to be
/// copied into the .app.
private struct ShortcutRecorder: View {
    @Binding var isRecording: Bool
    let onRecord: (UInt16, UInt64) -> Void

    @State private var monitor: Any?

    var body: some View {
        HStack {
            Text("Or record your own")
            Spacer()
            Button(isRecording ? "Press keys…" : "Record") {
                isRecording.toggle()
                isRecording ? startMonitoring() : stopMonitoring()
            }
            .buttonStyle(.bordered)
        }
        .onDisappear(perform: stopMonitoring)
    }

    private func startMonitoring() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var raw: UInt64 = 0
            if modifiers.contains(.command) { raw |= CGEventFlags.maskCommand.rawValue }
            if modifiers.contains(.option) { raw |= CGEventFlags.maskAlternate.rawValue }
            if modifiers.contains(.control) { raw |= CGEventFlags.maskControl.rawValue }
            if modifiers.contains(.shift) { raw |= CGEventFlags.maskShift.rawValue }

            onRecord(event.keyCode, raw)
            isRecording = false
            stopMonitoring()
            return nil // swallow it so the recorded combo doesn't also fire in this window
        }
    }

    private func stopMonitoring() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}

// MARK: - Model

private struct ModelSettingsTab: View {
    @Bindable var state: AppState

    var body: some View {
        Form {
            Section("Speech engine") {
                Picker("Engine", selection: Binding(
                    get: { state.settings.engine },
                    set: {
                        state.settings.engine = $0
                        state.engine.models.use($0)
                    }
                )) {
                    ForEach(TranscriptionEngine.allCases) { engine in
                        Text(engine.displayName)
                            .tag(engine)
                    }
                }
                Text(state.settings.engine.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if !state.settings.engine.isAvailable {
                    Label("This engine isn't compiled into this build.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("Storage") {
                LabeledContent("Status", value: state.engine.models.state.summary)
                LabeledContent("On disk", value: state.engine.models.diskUsageDescription)
                LabeledContent("Location") {
                    Button(AppPaths.models.lastPathComponent) {
                        NSWorkspace.shared.activateFileViewerSelecting([AppPaths.models])
                    }
                    .buttonStyle(.link)
                }

                if case .downloading(let progress) = state.engine.models.state {
                    ProgressView(value: progress.fraction) {
                        Text(progress.description).font(.caption)
                    }
                }

                HStack {
                    Button("Re-download model") {
                        state.engine.models.redownload()
                    }
                    .disabled(state.engine.models.state.isBusy)

                    if case .failed = state.engine.models.state {
                        Button("Try again") { state.engine.models.load() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Account

/// Connecting this Mac to the same account the phone uses.
///
/// Without this tab a class recorded here goes nowhere: the outbox needs a device key, and there
/// was no way to get one on a Mac. It is the same registration the phone does — one `POST` gated
/// by a bootstrap secret the user types once and which is never stored — against the same
/// production alias, which is what makes a lecture recorded on the Mac appear on the phone.
private struct AccountSettingsTab: View {
    @Bindable var state: AppState

    @State private var deviceName = Host.current().localizedName ?? "Mac"
    @State private var bootstrapSecret = ""
    @State private var isConnecting = false
    @State private var failure: String?
    /// Read once when the tab appears and after a change, rather than on every redraw: the answer
    /// is a Keychain lookup, and SwiftUI redraws far more often than this can change.
    @State private var isEnrolled = MacEnrolment.isEnrolled

    var body: some View {
        Form {
            Section("This Mac") {
                if isEnrolled {
                    LabeledContent("Status", value: "Connected")
                    Text("Classes recorded here are written up and appear in your library, on "
                         + "this Mac's account, alongside the ones recorded on your phone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    // Through `AppState`, never `MacEnrolment.signOut()` directly: deleting the
                    // key without dropping the sync built from it leaves a live client pointed at
                    // the account the user has just left. See `AppState.disconnectFromServer`.
                    Button("Disconnect this Mac") {
                        state.disconnectFromServer()
                        isEnrolled = false
                    }
                } else {
                    TextField("Name", text: $deviceName)
                    SecureField("Setup key", text: $bootstrapSecret)
                    Text("The setup key is the one you used to connect your phone. It is used "
                         + "once, to register this Mac, and is never stored.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(isConnecting ? "Connecting…" : "Connect this Mac") { connect() }
                        .disabled(isConnecting || bootstrapSecret.isEmpty || deviceName.isEmpty)
                }

                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            // The same list the menu bar draws, in a window that has room for it. A user who has
            // just connected wants to see that the classes recorded before they did are now on
            // their way, and this is where that becomes visible.
            if !state.waitingMeetings.isEmpty {
                Section(WaitingSectionText.heading(state.waitingMeetings, on: .mac).capitalized) {
                    ForEach(state.waitingMeetings, id: \.payload.clientId) { item in
                        LabeledContent(
                            item.payload.title,
                            value: WaitingSectionText.status(for: item, on: .mac).label
                        )
                    }
                    Text(WaitingSectionText.footnote(state.waitingMeetings, on: .mac))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .task { await state.refreshWaiting() }
    }

    private func connect() {
        isConnecting = true
        failure = nil
        let secret = bootstrapSecret
        let name = deviceName
        Task {
            defer { isConnecting = false }
            do {
                try await MacEnrolment.enrol(name: name, bootstrapSecret: secret)
                // Cleared on success only. A wrong key should leave the field as it was so the
                // user can correct a typo rather than retype the whole thing.
                bootstrapSecret = ""
                isEnrolled = true
                // Classes recorded before this Mac was connected are on disk with no outbox entry.
                // Now that there is somewhere durable to put them, go and find them.
                state.connectedToServer()
            } catch {
                failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

// MARK: - Advanced

private struct AdvancedSettingsTab: View {
    @Bindable var state: AppState
    @State private var diagnostics = ""
    @State private var showingDiagnostics = false

    var body: some View {
        Form {
            Section("Text insertion") {
                Picker("Strategy", selection: Binding(
                    get: { state.settings.insertionStrategy },
                    set: {
                        state.settings.insertionStrategy = $0
                        state.engine.applySettings()
                    }
                )) {
                    ForEach(InjectionStrategy.allCases) { strategy in
                        Text(strategy.displayName).tag(strategy)
                    }
                }
                Text(state.settings.insertionStrategy.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LabeledContent("Clipboard restore delay") {
                    HStack {
                        Slider(
                            value: Binding(
                                get: { state.settings.pasteboardRestoreDelay },
                                set: {
                                    state.settings.pasteboardRestoreDelay = $0
                                    state.engine.applySettings()
                                }
                            ),
                            in: 0.05...0.6,
                            step: 0.05
                        )
                        Text("\(Int(state.settings.pasteboardRestoreDelay * 1000)) ms")
                            .monospacedDigit()
                            .frame(width: 60, alignment: .trailing)
                    }
                }
                Text("Raise this if pasting comes out empty in a slow app such as Slack or VS Code.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Only insert if the original app is still focused", isOn: Binding(
                    get: { state.settings.requireSameTarget },
                    set: {
                        state.settings.requireSameTarget = $0
                        state.engine.applySettings()
                    }
                ))
            }

            Section("Diagnostics") {
                Toggle("Verbose logging", isOn: Binding(
                    get: { state.settings.verboseLogging },
                    set: { state.settings.verboseLogging = $0 }
                ))

                HStack {
                    Button("Run Diagnostics") {
                        diagnostics = Diagnostics.report(for: state.engine, settings: state.settings)
                        showingDiagnostics = true
                    }
                    Button("Open Log Folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([LogFile.shared.currentFileURL()])
                    }
                }

                if showingDiagnostics {
                    VStack(alignment: .leading, spacing: 8) {
                        ScrollView {
                            Text(diagnostics)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 180)

                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(diagnostics, forType: .string)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
