import AppKit
import MurmurKit
import SwiftUI

/// The Settings window's tabs, in the order the tab bar draws them.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, dictation, recording, permissions, syncAndDrive

    /// Compatibility aliases for callers that still name the pre-consolidation tabs.
    static let speechModel: SettingsTab = .dictation
    static let thisMac: SettingsTab = .syncAndDrive
    static let drive: SettingsTab = .syncAndDrive
    static let advanced: SettingsTab = .general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .dictation: return "Dictation"
        case .recording: return "Recording"
        case .permissions: return "Permissions"
        case .syncAndDrive: return "Sync & Drive"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .dictation: return "mic"
        case .recording: return "record.circle"
        case .permissions: return "hand.raised"
        case .syncAndDrive: return "laptopcomputer"
        }
    }

    /// Moves one step left (`-1`) or right (`+1`) across the tab bar, clamping at the ends.
    func stepped(by delta: Int) -> SettingsTab {
        let tabs = Self.allCases
        guard let index = tabs.firstIndex(of: self) else { return self }
        let next = min(max(index + delta, 0), tabs.count - 1)
        return tabs[next]
    }
}

/// Which tab Settings is on, so the popover's "Connect this Mac…" and "Get the speech model" can
/// open the window on the tab that holds the control.
@MainActor
@Observable
final class SettingsNavigation {
    static let shared = SettingsNavigation()
    var tab: SettingsTab = .general
}

/// The Settings window (FR-7), in Design D · Pastel Cards: a centred tab bar on `#1C1C1C`, then
/// groups on `#2F2F2F`. Everything is persisted through `AppSettings`, except the Drive tab, whose
/// state is the server's and lives in `DriveSettingsModel`.
struct SettingsView: View {
    @Bindable var state: AppState
    @Bindable var navigation: SettingsNavigation = .shared
    var drive: DriveSettingsModel = .shared
    /// Given only by the design snapshots, which must not read the Keychain. See
    /// `AccountSettingsTab.init`.
    var enrolledOverride: Bool?

    var body: some View {
        VStack(spacing: 0) {
            SettingsTabBar(selection: $navigation.tab)
            Rectangle().fill(PastelCards.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) { pane }
                    .padding(.horizontal, 40)
                    .padding(.vertical, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: PastelChrome.settingsWidth)
        .background(PastelCards.charcoal)
        .background(DarkWindowAppearance())
        .background(SettingsWindowTitleSync(title: navigation.tab.title))
        .onDisappear { state.engine.applySettings() }
    }

    @ViewBuilder
    private var pane: some View {
        switch navigation.tab {
        case .general: GeneralSettingsTab(state: state)
        case .dictation: DictationSettingsTab(state: state)
        case .recording: RecordingSettingsTab(state: state)
        case .permissions: PermissionsSettingsTab(state: state)
        case .syncAndDrive: SyncAndDriveSettingsTab(state: state, drive: drive, enrolled: enrolledOverride)
        }
    }
}

/// Syncs the hosting `NSWindow`'s title with the active Settings tab (Paper titles the window
/// after the active tab rather than a static "Murmur Settings").
struct SettingsWindowTitleSync: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> TitleView {
        TitleView(title: title)
    }

    func updateNSView(_ nsView: TitleView, context: Context) {
        nsView.title = title
        nsView.apply()
    }

    final class TitleView: NSView {
        var title: String

        init(title: String) {
            self.title = title
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            if let window, window.title != title {
                window.title = title
            }
        }
    }
}

/// Centred tabs on the sidebar colour. The selected tab is a `#3B3B3B` rounded square with
/// white glyph and label; the others are `#B5B5B5`. Left and right arrow keys move between tabs.
private struct SettingsTabBar: View {
    @Binding var selection: SettingsTab
    @FocusState private var focused: SettingsTab?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                SettingsTabButton(tab: tab, isSelected: tab == selection, isFocused: focused == tab) {
                    selection = tab
                    focused = tab
                }
                .focused($focused, equals: tab)
            }
        }
        // The window opens with focus on the tab it is showing, not always on the first one.
        .defaultFocus($focused, selection)
        .onAppear { focused = selection }
        .onKeyPress(.leftArrow) {
            moveFocus(by: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            moveFocus(by: 1)
            return .handled
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(PastelCards.sidebar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
    }

    private func moveFocus(by delta: Int) {
        let current = focused ?? selection
        let next = current.stepped(by: delta)
        selection = next
        focused = next
    }
}

private struct SettingsTabButton: View {
    let tab: SettingsTab
    let isSelected: Bool
    let isFocused: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 17, weight: .regular))
                    .frame(height: 20)
                Text(verbatim: tab.title)
                    .font((isSelected ? PastelType.settingsTabSelected : PastelType.settingsTab).font)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
            .foregroundStyle(isSelected ? PastelCards.textPrimary : PastelCards.textTertiary)
            .frame(width: 108, height: 49)
            .background(
                RoundedRectangle(cornerRadius: PastelChrome.radiusControl, style: .continuous)
                    .fill(isSelected ? PastelCards.control : (isHovering ? PastelCards.raised : .clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: PastelChrome.radiusControl))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            action()
            return .handled
        }
        .overlay(
            RoundedRectangle(cornerRadius: PastelChrome.radiusControl + 3, style: .continuous)
                .strokeBorder(PastelCards.textPrimary, lineWidth: 2)
                .padding(-3)
                .opacity(isFocused ? 1 : 0)
                .allowsHitTesting(false)
        )
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - General

private struct GeneralSettingsTab: View {
    @Bindable var state: AppState
    @State private var launchAtLogin = false
    /// Mirrored so the controls redraw on a click: `AppSettings` reads straight from UserDefaults,
    /// which Observation cannot see change.
    @State private var playSounds = false
    @State private var showInDock = false
    @State private var appIcon = AppSettings.shared.appIcon
    @State private var showingAppIcons = false

    var body: some View {
        SettingsGroup("Murmur on this Mac") {
            SettingsToggleRow("Launch Murmur at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, newValue in
                    if state.settings.launchAtLogin != newValue { state.settings.launchAtLogin = newValue }
                }
            SettingsToggleRow("Play a sound when recording starts and stops", isOn: $playSounds)
                .onChange(of: playSounds) { _, newValue in state.settings.playSounds = newValue }
            SettingsToggleRow(
                "Show Murmur in the Dock",
                detail: "Off by default so Murmur stays out of the way. Turn this on to reach it from the Dock and ⌘-Tab instead of the menu bar.",
                isOn: $showInDock
            )
            .onChange(of: showInDock) { _, newValue in
                guard state.settings.showInDock != newValue else { return }
                state.settings.showInDock = newValue
                state.applyActivationPolicy()
            }
        }
        .onAppear {
            launchAtLogin = state.settings.launchAtLogin
            playSounds = state.settings.playSounds
            showInDock = state.settings.showInDock
            appIcon = state.settings.appIcon
        }

        SettingsGroup(
            AppIconText.sectionTitle,
            footnote: (showInDock || showingAppIcons) ? AppIconText.macFootnote : nil
        ) {
            if !showInDock {
                SettingsRow(
                    "Dock icon",
                    detail: "Current: \(appIcon.pickerTitle). Shown when Murmur is in the Dock."
                ) {
                    PastelButton(showingAppIcons ? "Hide" : "Choose…") {
                        showingAppIcons.toggle()
                    }
                    .pastelButton(.secondary)
                }
            }
            if showInDock || showingAppIcons {
                AppIconPicker(selection: Binding(
                    get: { appIcon },
                    set: {
                        appIcon = $0
                        AppIconDock.choose($0, settings: state.settings)
                    }
                ))
            }
        }

        UpdateSettingsSection()

        DiagnosticsSettingsGroup(state: state)
    }
}

/// Icon 4's colourways as a 4 × 2 grid of Dock-style tiles, Default first. The chosen one carries
/// the D selection ring (2pt white outside a 3pt charcoal gap) and its name in white.
private struct AppIconPicker: View {
    @Binding var selection: AppIconVariant
    @FocusState private var focusedVariant: AppIconVariant?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 4)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(AppIconVariant.allCases) { variant in
                let isSelected = variant == selection
                let isFocused = focusedVariant == variant
                Button { selection = variant } label: {
                    VStack(spacing: 8) {
                        Image(nsImage: AppIconDock.image(for: variant))
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 52, height: 52)
                            .padding(5)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(isSelected ? PastelCards.textPrimary : .clear, lineWidth: 2)
                            )
                        Text(variant.pickerTitle)
                            .font(PastelType.settingsTab.font)
                            .foregroundStyle(isSelected ? PastelCards.textPrimary : PastelCards.textTertiary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(4)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        if isFocused {
                            RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous)
                                .strokeBorder(PastelCards.textPrimary, lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(NonDimmingButtonStyle())
                .focusable()
                .focused($focusedVariant, equals: variant)
                .focusEffectDisabled()
                .onKeyPress(.space) {
                    selection = variant
                    return .handled
                }
                .onKeyPress(.return) {
                    selection = variant
                    return .handled
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AppIconText.accessibilityLabel(variant, selected: isSelected))
                .accessibilityAddTraits(.isButton)
            }
        }
    }
}

// MARK: - Dictation

private struct DictationSettingsTab: View {
    @Bindable var state: AppState
    @State private var isRecordingShortcut = false
    @State private var shortcutHint: String?
    @State private var hotkey = AppSettings.shared.hotkey
    @State private var holdEnabled = true
    @State private var toggleEnabled = true
    @State private var modesNote: String?
    @State private var minDuration: TimeInterval = 0.3
    @State private var maxDuration: TimeInterval = 300

    private var hotkeyOptions: [(value: HotkeyConfig, title: String)] {
        var options = HotkeyConfig.presets.map { (value: $0, title: $0.displayName) }
        if case .custom = hotkey { options.append((value: hotkey, title: hotkey.displayName)) }
        return options
    }

    var body: some View {
        SettingsGroup("Hotkey") {
            SettingsRow("Hold to dictate", detail: hotkey.subtitle) {
                PastelPopup(label: "Hold to dictate", selection: Binding(
                    get: { hotkey },
                    set: { apply($0) }
                ), options: hotkeyOptions)
            }
            SettingsRow("Or record your own", detail: shortcutHint) {
                ShortcutRecorder(isRecording: $isRecordingShortcut, hint: $shortcutHint) { keyCode, modifiers in
                    apply(.custom(keyCode: keyCode, modifiers: modifiers))
                }
            }
        }
        .onAppear {
            hotkey = state.settings.hotkey
            holdEnabled = state.settings.holdEnabled
            toggleEnabled = state.settings.toggleEnabled
            modesNote = (!holdEnabled && !toggleEnabled) ? DictationModesPolicy.bothOffWarning : nil
            minDuration = state.settings.minRecordingDuration
            maxDuration = state.settings.maxRecordingDuration
        }

        SettingsGroup("Modes", footnote: modesNote) {
            SettingsToggleRow(
                "Hold the key to talk",
                isOn: Binding(
                    get: { holdEnabled },
                    set: { desired in
                        let result = DictationModesPolicy.settingHold(
                            desired, currentHold: holdEnabled, currentToggle: toggleEnabled
                        )
                        holdEnabled = result.hold
                        toggleEnabled = result.toggle
                        modesNote = result.note
                        state.settings.holdEnabled = result.hold
                    }
                )
            )
            SettingsToggleRow(
                "Double-tap for hands-free mode",
                isOn: Binding(
                    get: { toggleEnabled },
                    set: { desired in
                        let result = DictationModesPolicy.settingToggle(
                            desired, currentHold: holdEnabled, currentToggle: toggleEnabled
                        )
                        let changed = state.settings.toggleEnabled != result.toggle
                        holdEnabled = result.hold
                        toggleEnabled = result.toggle
                        modesNote = result.note
                        if changed {
                            state.settings.toggleEnabled = result.toggle
                            state.engine.startHotkeys()
                        }
                    }
                )
            )
        }

        SettingsGroup("Limits") {
            SettingsRow("Ignore recordings shorter than") {
                SettingsSlider(
                    label: "Ignore recordings shorter than", value: $minDuration,
                    range: 0.1...1.5, step: 0.05
                )
                .onChange(of: minDuration) { _, newValue in state.settings.minRecordingDuration = newValue }
            }
            SettingsRow("Stop recording after") {
                PastelPopup(label: "Stop recording after", selection: Binding(
                    get: { maxDuration },
                    set: {
                        maxDuration = $0
                        state.settings.maxRecordingDuration = $0
                        state.engine.applySettings()
                    }
                ), options: [(60, "1 minute"), (300, "5 minutes"), (900, "15 minutes")])
            }
        }

        ModelSettingsSection(state: state)

        TextInsertionSettingsGroup(state: state)
    }

    private func apply(_ config: HotkeyConfig) {
        hotkey = config
        state.settings.hotkey = config
        state.engine.startHotkeys()
    }
}

/// Validates a recorded custom dictation shortcut before accepting it.
enum DictationShortcutValidator {
    enum Outcome: Equatable, Sendable {
        case cancel
        case accept(keyCode: UInt16, modifiers: UInt64)
        case reject(reason: String)
    }

    static let rejectBareKeyMessage =
        "Include ⌘, ⌥, or ⌃, or use a function key. Press Esc to cancel."
    /// Escape cancels a recording before the hotkey tap looks at the configured shortcut
    /// (`HotkeyManager.handle`), so a shortcut on any Escape variant would never fire.
    static let escapeReservedMessage =
        "Esc is reserved for cancelling, with or without modifiers. Choose another key."

    /// Carbon virtual keycodes for F1–F20, which are safe to bind without a modifier.
    static let functionKeyCodes: Set<UInt16> = [
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D,
        0x67, 0x6F, 0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A,
    ]

    private static let nonShiftModifierMask: UInt64 =
        CGEventFlags.maskCommand.rawValue
        | CGEventFlags.maskAlternate.rawValue
        | CGEventFlags.maskControl.rawValue

    static func evaluate(keyCode: UInt16, modifiers: UInt64) -> Outcome {
        if keyCode == HotkeyConfig.escapeKeyCode {
            return modifiers == 0 ? .cancel : .reject(reason: escapeReservedMessage)
        }
        if functionKeyCodes.contains(keyCode) || (modifiers & nonShiftModifierMask) != 0 {
            return .accept(keyCode: keyCode, modifiers: modifiers)
        }
        return .reject(reason: rejectBareKeyMessage)
    }
}

/// Keeps at least one dictation mode active so the hotkey cannot be silently disabled.
enum DictationModesPolicy {
    struct Update: Equatable, Sendable {
        let hold: Bool
        let toggle: Bool
        let note: String?
    }

    static let keptOneActiveNote = "Keep at least one mode on so your dictation key still works."
    static let bothOffWarning = "Both modes are off — turn one on so your dictation key works."

    static func settingHold(_ desired: Bool, currentHold: Bool, currentToggle: Bool) -> Update {
        if !desired && !currentToggle {
            return Update(hold: true, toggle: false, note: keptOneActiveNote)
        }
        return Update(hold: desired, toggle: currentToggle, note: nil)
    }

    static func settingToggle(_ desired: Bool, currentHold: Bool, currentToggle: Bool) -> Update {
        if !desired && !currentHold {
            return Update(hold: false, toggle: true, note: keptOneActiveNote)
        }
        return Update(hold: currentHold, toggle: desired, note: nil)
    }
}

/// The re-download confirmation. `ModelManager.redownload()` deletes every compiled model
/// directory, not just the current engine's, and what comes back depends on the engine, so the
/// copy names neither one model nor one size.
enum SpeechModelText {
    static let redownloadTitle = "Re-download speech models?"

    static func redownloadMessage(onDisk: String) -> String {
        "Murmur deletes every speech model downloaded to this Mac (\(onDisk) on disk), then downloads the model for the engine you chose. Dictation and transcription wait until it finishes."
    }
}

/// A slider with its value in milliseconds beside it.
private struct SettingsSlider: View {
    let label: String
    @Binding var value: TimeInterval
    let range: ClosedRange<TimeInterval>
    let step: TimeInterval

    var body: some View {
        HStack(spacing: 10) {
            Slider(value: $value, in: range, step: step)
                .tint(PastelCards.textPrimary)
                .controlSize(.small)
                .frame(width: 180)
                .accessibilityLabel(label)
            Text(verbatim: "\(Int((value * 1000).rounded())) ms")
                .font(PastelType.settingsValue.font.monospacedDigit())
                .foregroundStyle(PastelCards.textTertiary)
                .frame(width: 56, alignment: .trailing)
        }
    }
}

/// Records a custom key combination.
///
/// Written by hand rather than pulling in a dependency: a local `NSEvent` monitor is a dozen
/// lines, and it keeps the app free of a package that would need its own resource bundle to be
/// copied into the .app.
private struct ShortcutRecorder: View {
    @Binding var isRecording: Bool
    @Binding var hint: String?
    let onRecord: (UInt16, UInt64) -> Void

    @State private var monitor: Any?

    var body: some View {
        PastelButton(isRecording ? "Press keys… (Esc to cancel)" : "Record") {
            isRecording.toggle()
            if isRecording {
                hint = nil
                startMonitoring()
            } else {
                hint = nil
                stopMonitoring()
            }
        }
        .pastelButton(.secondary)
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

            switch DictationShortcutValidator.evaluate(keyCode: event.keyCode, modifiers: raw) {
            case .cancel:
                hint = nil
                isRecording = false
                stopMonitoring()
            case .accept(let keyCode, let flags):
                hint = nil
                onRecord(keyCode, flags)
                isRecording = false
                stopMonitoring()
            case .reject(let reason):
                hint = reason
            }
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

// MARK: - Recording

/// Recording a class: when Murmur offers, where the dictation indicator sits, and where a
/// recording goes. The offer and the indicator used to sit in General.
private struct RecordingSettingsTab: View {
    @Bindable var state: AppState
    @State private var hudPosition = HUDPosition.bottomCenter
    /// Bumped after "Offer again", so the list is read again: the watcher is not observable.
    @State private var suppressionsVersion = 0

    var body: some View {
        SettingsGroup("When a call starts") {
            SettingsRow(
                "Murmur offers to record",
                detail: "It notices a call in Zoom, Teams, Webex or a browser and asks. It never starts recording on its own. For anything it does not notice, use Start recording in the menu bar."
            )
            // The undo for a "Never" clicked by mistake. One click on a panel that appears
            // mid-sentence turns the offer off for that app for good, and before this there was
            // no way back: the next lecture in it is simply never offered.
            let never = neverOfferedFor
            if !never.isEmpty {
                SettingsRow("Never offered for", detail: never.joined(separator: ", ")) {
                    PastelButton("Offer again") {
                        state.meetingWatcher.clearSuppressions()
                        suppressionsVersion += 1
                    }
                    .pastelButton(.secondary)
                }
            }
        }

        SettingsGroup("Dictation indicator") {
            SettingsRow("Position", detail: "Where the indicator sits while you dictate.") {
                PastelPopup(label: "Indicator position", selection: Binding(
                    get: { hudPosition },
                    set: {
                        hudPosition = $0
                        state.settings.hudPosition = $0
                        state.engine.applySettings()
                    }
                ), options: HUDPosition.allCases.map { ($0, $0.displayName) })
            }
        }
        .onAppear { hudPosition = state.settings.hudPosition }
    }

    private var neverOfferedFor: [String] {
        _ = suppressionsVersion
        return state.meetingWatcher.suppressedAppNames
    }
}

/// The privacy statement row: a lock glyph and the current-behaviour sentence from `PrivacyCopy`.
/// A statement, not a control, and never a promise.
struct WhereItGoesGroup: View {
    var body: some View {
        SettingsGroup("Where it goes") {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock")
                    .font(.system(size: 14))
                    .foregroundStyle(PastelCards.textPrimary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(verbatim: PrivacyCopy.whereItGoes(on: .mac))
                    .font(PastelType.settingsValue.font)
                    .foregroundStyle(PastelCards.textSecondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Speech model

private struct ModelSettingsSection: View {
    @Bindable var state: AppState
    @State private var engine = AppSettings.shared.engine
    @State private var confirmsRedownload = false

    private var availableEngines: [(value: TranscriptionEngine, title: String)] {
        TranscriptionEngine.allCases.filter(\.isAvailable).map { ($0, $0.displayName) }
    }

    var body: some View {
        SettingsGroup("Speech model") {
            SettingsRow("Engine", detail: engine.detail) {
                PastelPopup(label: "Engine", selection: Binding(
                    get: { engine },
                    set: {
                        engine = $0
                        state.settings.engine = $0
                        state.engine.models.use($0)
                    }
                ), options: availableEngines)
            }
            SettingsRow("Status") { value(state.engine.models.state.summary) }
            SettingsRow("On disk") { value(state.engine.models.diskUsageDescription) }
            SettingsRow("Location") {
                PastelButton("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([AppPaths.models])
                }
                .pastelButton(.secondary)
            }
            if case .downloading(let progress) = state.engine.models.state {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: progress.description)
                        .font(PastelType.settingsRowDetail.font)
                        .foregroundStyle(PastelCards.textSecondary)
                    DownloadBar(fraction: progress.fraction)
                }
            }
            HStack(spacing: 8) {
                PastelButton("Re-download model…") { confirmsRedownload = true }
                    .pastelButton(.secondary)
                    .disabled(state.engine.models.state.isBusy)
                if case .failed = state.engine.models.state {
                    PastelButton("Try again") { state.engine.models.load() }.pastelButton(.primary)
                }
            }
        }
        .onAppear { engine = state.settings.engine }
        .confirmationDialog(SpeechModelText.redownloadTitle, isPresented: $confirmsRedownload) {
            Button("Re-download", role: .destructive) {
                state.engine.models.redownload()
            }
        } message: {
            Text(verbatim: SpeechModelText.redownloadMessage(onDisk: state.engine.models.diskUsageDescription))
        }
    }

    private func value(_ text: String) -> some View {
        Text(verbatim: text)
            .font(PastelType.settingsValue.font)
            .foregroundStyle(PastelCards.textTertiary)
            .multilineTextAlignment(.trailing)
            .lineLimit(3)
    }
}

// MARK: - Sync & Drive

/// "Connect this Mac" and Drive on one tab. The Drive section stays mounted while the Mac is
/// connected or disconnected above it, so it is told the enrolment rather than reading it once:
/// it refreshes when the enrolment changes and never draws an account from before the change.
private struct SyncAndDriveSettingsTab: View {
    @Bindable var state: AppState
    @Bindable var drive: DriveSettingsModel
    /// Given only by the design snapshots; see `AccountSettingsTab.init`.
    let enrolledOverride: Bool?
    @State private var isEnrolled: Bool

    init(state: AppState, drive: DriveSettingsModel, enrolled: Bool?) {
        self.state = state
        self.drive = drive
        enrolledOverride = enrolled
        _isEnrolled = State(initialValue: enrolled ?? MacEnrolment.isEnrolled)
    }

    var body: some View {
        AccountSettingsTab(
            state: state, enrolled: enrolledOverride, showsWhereItGoes: false,
            onEnrolmentChange: {
                isEnrolled = $0
                // Told at once, not at the next refresh: the old account's exports stop now.
                drive.enrolmentChanged()
            }
        )
        DriveSettingsTab(
            model: drive, embeddedInSyncTab: true,
            isEnrolled: enrolledOverride == nil ? isEnrolled : nil
        )
        WhereItGoesGroup()
    }
}

/// Connecting this Mac to the same account the phone uses.
///
/// Without this tab a class recorded here goes nowhere: the outbox needs a device key, and there
/// was no way to get one on a Mac. It is the same registration the phone does — one `POST` gated
/// by a bootstrap secret the user types once and which is never stored — against the same
/// production alias, which is what makes a lecture recorded on the Mac appear on the phone.
struct AccountSettingsTab: View {
    @Bindable var state: AppState

    @State private var deviceName = Host.current().localizedName ?? "Mac"
    @State private var enrolledName: String?
    @State private var bootstrapSecret = ""
    @State private var isConnecting = false
    @State private var failure: String?
    @State private var confirmsDisconnect = false
    /// Read once when the tab appears and after a change, rather than on every redraw: the answer
    /// is a Keychain lookup, and SwiftUI redraws far more often than this can change.
    @State private var isEnrolled: Bool
    private let readsOutbox: Bool
    private let showsWhereItGoes: Bool
    /// Told after this tab connects or disconnects the Mac, so a section beside it can follow.
    private let onEnrolmentChange: (Bool) -> Void

    /// `enrolled` is given only by the design snapshots, which must not read the Keychain: with
    /// it set, neither the enrolment nor the outbox is looked up.
    init(
        state: AppState, enrolled: Bool? = nil, showsWhereItGoes: Bool = true,
        onEnrolmentChange: @escaping (Bool) -> Void = { _ in }
    ) {
        self.state = state
        _isEnrolled = State(initialValue: enrolled ?? MacEnrolment.isEnrolled)
        _enrolledName = State(initialValue: state.settings.enrolledDeviceName)
        readsOutbox = enrolled == nil
        self.showsWhereItGoes = showsWhereItGoes
        self.onEnrolmentChange = onEnrolmentChange
    }

    var body: some View {
        Group {
            if isEnrolled {
            SettingsGroup("This Mac") {
                SettingsRow("Status") {
                    SettingsStatus(text: "Connected", systemImage: "checkmark.circle.fill")
                }
                SettingsRow("Name") {
                    Text(verbatim: AccountSettingsPresentation.connectedDeviceName(
                        stored: enrolledName, systemName: Host.current().localizedName
                    ))
                        .font(PastelType.settingsValue.font)
                        .foregroundStyle(PastelCards.textTertiary)
                        .multilineTextAlignment(.trailing)
                }
                SettingsRow("Waiting on this Mac") {
                    Text(verbatim: AccountSettingsPresentation.waitingSummary(count: state.waitingMeetings.count))
                        .font(PastelType.settingsValue.font.monospacedDigit())
                        .foregroundStyle(PastelCards.textTertiary)
                        .multilineTextAlignment(.trailing)
                }
                Text(verbatim: "Classes recorded here are written up and appear in your library, on this Mac's account, alongside the ones recorded on your phone.")
                    .font(PastelType.settingsRowDetail.font)
                    .foregroundStyle(PastelCards.textTertiary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                SettingsGroup(
                    "Connect this Mac",
                    footnote: "The setup key is the one you used to connect your phone. It is used once, to register this Mac, and is never stored.",
                    needsYou: true
                ) {
                    SettingsRow(MeetingPromptText.notConnectedTitle, detail: PopoverText.notConnectedBody)
                    fieldRow("Name") {
                        TextField("Name", text: $deviceName)
                            .settingsField()
                            .accessibilityLabel("Name")
                    }
                    fieldRow("Setup key") {
                        SecureField("Setup key", text: $bootstrapSecret)
                            .settingsField()
                            .accessibilityLabel("Setup key")
                            .onSubmit { if canConnect { connect() } }
                    }
                }
                HStack {
                    Spacer(minLength: 0)
                    PastelButton(isConnecting ? "Connecting…" : "Connect this Mac") { connect() }
                        .pastelButton(.primary)
                        .disabled(!canConnect)
                }
            }
            if let failure {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(PastelCards.textPrimary)
                        .accessibilityHidden(true)
                    Text(verbatim: failure)
                        .font(PastelType.popoverBody.font)
                        .foregroundStyle(PastelCards.textPrimary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: PastelCards.radiusCard, style: .continuous).fill(PastelCards.control)
                )
            }
        }

        // The same list the popover draws, in a window that has room for it. A user who has
        // just connected wants to see that the classes recorded before they did are now on
        // their way, and this is where that becomes visible.
        if !state.waitingMeetings.isEmpty {
            SettingsGroup(
                WaitingSectionText.heading(state.waitingMeetings, on: .mac).capitalized,
                footnote: WaitingSectionText.footnote(state.waitingMeetings, on: .mac)
            ) {
                ForEach(state.waitingMeetings, id: \.payload.clientId) { item in
                    SettingsRow(item.payload.title) {
                        Text(verbatim: WaitingSectionText.status(for: item, on: .mac).label)
                            .font(PastelType.settingsValue.font)
                            .foregroundStyle(PastelCards.textTertiary)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
        }

        if showsWhereItGoes {
            WhereItGoesGroup()
        }

        if isEnrolled {
            // Through `AppState`, never `MacEnrolment.signOut()` directly: deleting the key
            // without dropping the sync built from it leaves a live client pointed at the
            // account the user has just left. See `AppState.disconnectFromServer`.
            PastelButton("Disconnect this Mac…") {
                confirmsDisconnect = true
            }
            .pastelButton(.secondary)
            .help("Recordings made afterwards wait on this Mac until it is connected again.")
            .confirmationDialog("Disconnect this Mac?", isPresented: $confirmsDisconnect) {
                Button("Disconnect", role: .destructive) {
                    state.disconnectFromServer()
                    state.settings.enrolledDeviceName = nil
                    enrolledName = nil
                    isEnrolled = false
                    onEnrolmentChange(false)
                }
            } message: {
                Text(verbatim: "Recordings made afterwards wait on this Mac until it is connected again. Reconnecting needs your setup key.")
            }
        }
        }
        .onAppear { enrolledName = state.settings.enrolledDeviceName }
        .task { if readsOutbox { await state.refreshWaiting() } }
    }

    /// A 120pt label and a field that takes the rest of the row.
    private func fieldRow<Field: View>(_ label: String, @ViewBuilder field: () -> Field) -> some View {
        HStack(spacing: 16) {
            Text(verbatim: label)
                .font(PastelType.settingsRowTitle.font)
                .foregroundStyle(PastelCards.textPrimary)
                .frame(width: 120, alignment: .leading)
            field()
        }
    }

    private var canConnect: Bool {
        !isConnecting && !bootstrapSecret.isEmpty && AccountSettingsPresentation.trimmedDeviceName(deviceName) != nil
    }

    private func connect() {
        guard let name = AccountSettingsPresentation.trimmedDeviceName(deviceName) else { return }
        isConnecting = true
        failure = nil
        let secret = bootstrapSecret
        Task {
            defer { isConnecting = false }
            do {
                try await MacEnrolment.enrol(name: name, bootstrapSecret: secret)
                state.settings.enrolledDeviceName = name
                enrolledName = state.settings.enrolledDeviceName
                // Cleared on success only. A wrong key should leave the field as it was so the
                // user can correct a typo rather than retype the whole thing.
                bootstrapSecret = ""
                isEnrolled = true
                onEnrolmentChange(true)
                // Classes recorded before this Mac was connected are on disk with no outbox entry.
                // Now that there is somewhere durable to put them, go and find them.
                state.connectedToServer()
            } catch {
                failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

/// Presentation helpers for connected `This Mac` rows, kept pure so unit tests can pin them.
enum AccountSettingsPresentation {
    static func waitingSummary(count: Int) -> String {
        switch count {
        case ...0: return "None"
        case 1: return "1 class"
        default: return "\(count) classes"
        }
    }

    /// Trims a submitted enrolment name, returning `nil` for empty or whitespace-only input so
    /// Connect stays disabled and the server never records a blank name.
    static func trimmedDeviceName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// What the connected `Name` row displays: the name stored on enrolment, falling back to the
    /// Mac's current system name for older enrolments with no stored name.
    static func connectedDeviceName(stored: String?, systemName: String?) -> String {
        if let stored = stored?.trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty {
            return stored
        }
        if let systemName = systemName?.trimmingCharacters(in: .whitespacesAndNewlines), !systemName.isEmpty {
            return systemName
        }
        return "Mac"
    }
}

private extension View {
    /// A text field as the board draws it: charcoal, a 1pt `#4A4A4A` border (2pt white when
    /// focused), radius 8, 32pt.
    func settingsField() -> some View {
        textFieldStyle(.plain)
            .font(PastelType.settingsValue.font)
            .foregroundStyle(PastelCards.textBody)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32)
            .modifier(PastelFieldSurface())
    }
}

// MARK: - Text insertion & Diagnostics

private struct TextInsertionSettingsGroup: View {
    @Bindable var state: AppState
    @State private var strategy = AppSettings.shared.insertionStrategy
    @State private var restoreDelay: TimeInterval = 0.15
    @State private var requireSameTarget = false

    var body: some View {
        SettingsGroup("Text insertion") {
            SettingsRow("Strategy", detail: strategy.detail) {
                PastelPopup(label: "Strategy", selection: Binding(
                    get: { strategy },
                    set: {
                        strategy = $0
                        state.settings.insertionStrategy = $0
                        state.engine.applySettings()
                    }
                ), options: InjectionStrategy.allCases.map { ($0, $0.displayName) })
            }
            SettingsRow(
                "Clipboard restore delay",
                detail: "Raise this if pasting comes out empty in a slow app such as Slack or VS Code."
            ) {
                SettingsSlider(label: "Clipboard restore delay", value: $restoreDelay, range: 0.05...0.6, step: 0.05)
                    .onChange(of: restoreDelay) { _, newValue in
                        guard state.settings.pasteboardRestoreDelay != newValue else { return }
                        state.settings.pasteboardRestoreDelay = newValue
                        state.engine.applySettings()
                    }
            }
            SettingsToggleRow("Only insert if the original app is still focused", isOn: $requireSameTarget)
                .onChange(of: requireSameTarget) { _, newValue in
                    guard state.settings.requireSameTarget != newValue else { return }
                    state.settings.requireSameTarget = newValue
                    state.engine.applySettings()
                }
        }
        .onAppear {
            strategy = state.settings.insertionStrategy
            restoreDelay = state.settings.pasteboardRestoreDelay
            requireSameTarget = state.settings.requireSameTarget
        }
    }
}

private struct DiagnosticsSettingsGroup: View {
    @Bindable var state: AppState
    @State private var diagnostics = ""
    @State private var showingDiagnostics = false
    @State private var verboseLogging = false

    var body: some View {
        SettingsGroup("Diagnostics") {
            SettingsRow("Hotkey listener") {
                let alive = state.engine.hotkeys.isTapAlive
                SettingsStatus(
                    text: alive ? "Listening" : "Not listening",
                    systemImage: alive ? "checkmark.circle" : "circle.dashed",
                    isQuiet: !alive
                )
            }
            SettingsToggleRow("Verbose logging", isOn: $verboseLogging)
                .onChange(of: verboseLogging) { _, newValue in
                    if state.settings.verboseLogging != newValue { state.settings.verboseLogging = newValue }
                }
            HStack(spacing: 8) {
                PastelButton("Run Diagnostics") {
                    diagnostics = Diagnostics.report(for: state.engine, settings: state.settings)
                    showingDiagnostics = true
                }
                PastelButton("Open Log Folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([LogFile.shared.currentFileURL()])
                }
            }
            .pastelButton(.secondary)

            if showingDiagnostics {
                VStack(alignment: .leading, spacing: 8) {
                    ScrollView {
                        Text(diagnostics)
                            .font(PastelCards.mono)
                            .foregroundStyle(PastelCards.textSecondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(height: 180)
                    .background(
                        RoundedRectangle(cornerRadius: PastelCards.radiusButton, style: .continuous)
                            .fill(PastelCards.sidebar)
                    )

                    PastelButton("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(diagnostics, forType: .string)
                    }
                    .pastelButton(.secondary)
                }
            }
        }
        .onAppear { verboseLogging = state.settings.verboseLogging }
    }
}
