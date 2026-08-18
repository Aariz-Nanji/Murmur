import AppKit
import MurmurKit
import SwiftUI

/// The Settings window (FR-7). Four tabs, everything persisted through `Settings`.
struct SettingsView: View {
    @Bindable var state: AppState

    var body: some View {
        TabView {
            GeneralSettingsTab(state: state)
                .tabItem { Label("General", systemImage: "gearshape") }
            DictationSettingsTab(state: state)
                .tabItem { Label("Dictation", systemImage: "mic") }
            ModelSettingsTab(state: state)
                .tabItem { Label("Model", systemImage: "brain") }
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
        .onAppear { launchAtLogin = state.settings.launchAtLogin }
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
