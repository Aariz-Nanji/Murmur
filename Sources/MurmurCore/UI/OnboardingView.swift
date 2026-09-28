import AppKit
import MurmurKit
import SwiftUI

/// First-run setup (§3.4, M1).
///
/// The goal is that a user never has to go hunting in System Settings on their own: every step
/// shows its real current status, a button that opens the exact pane, and a re-check. Where a
/// relaunch is genuinely required — which is normal for Accessibility and Input Monitoring —
/// it says so and offers to do it.
struct OnboardingView: View {
    @Bindable var state: AppState

    @State private var step: Step = .welcome
    @State private var testFieldText = ""
    @State private var sawKeyDown = false
    @State private var sawKeyUp = false

    enum Step: Int, CaseIterable {
        // `meetings` comes last, after dictation already works, and grants nothing on its own.
        // Setup must never gate on Screen Recording: someone who only ever dictates does not
        // need it, and making them grant it to finish would be asking for a capability the app
        // will not use. But leaving it out of setup entirely — which is how this shipped — means
        // nothing anywhere tells a new user that recording a class is a thing Murmur does.
        case welcome, microphone, accessibility, inputMonitoring, model, tryIt, meetings

        var title: String {
            switch self {
            case .welcome: return "Welcome to Murmur"
            case .microphone: return "Microphone"
            case .accessibility: return "Accessibility"
            case .inputMonitoring: return "Input Monitoring"
            case .model: return "Speech model"
            case .tryIt: return "Try it"
            case .meetings: return "Recording classes"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                content
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
        }
        .onAppear {
            state.engine.permissions.startPolling()
        }
        .onDisappear {
            state.engine.permissions.stopPolling()
            state.engine.hotkeys.isCapturingForTest = false
        }
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(.headline)
                Text("Step \(step.rawValue + 1) of \(Step.allCases.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            ProgressView(value: Double(step.rawValue), total: Double(Step.allCases.count - 1))
                .frame(width: 120)
        }
        .padding(20)
    }

    private var footer: some View {
        HStack {
            if step != .welcome {
                Button("Back") { move(-1) }
            }
            Spacer()
            if step == .meetings {
                Button("Done") {
                    state.settings.hasCompletedOnboarding = true
                    OnboardingPresenter.close()
                }
                .keyboardShortcut(.defaultAction)
            } else {
                Button("Continue") { move(1) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private func move(_ delta: Int) {
        let next = min(max(step.rawValue + delta, 0), Step.allCases.count - 1)
        step = Step(rawValue: next) ?? .welcome
        state.engine.hotkeys.isCapturingForTest = (step == .tryIt)
    }

    // MARK: - Steps

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome: welcomeStep
        case .microphone: permissionStep(.microphone)
        case .accessibility: permissionStep(.accessibility)
        case .inputMonitoring: permissionStep(.inputMonitoring)
        case .model: modelStep
        case .tryIt: tryItStep
        case .meetings: meetingsStep
        }
    }

    private var meetingsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Murmur can also record an online class and write up notes on it.")
                .font(.title3)

            Text("When a call starts in Teams, Zoom or a browser, Murmur offers to record it. It never starts on its own — nothing is captured until you click Record.")

            Text("This needs Screen Recording, because the lecturer's voice comes out of your speakers rather than into your microphone. It is optional: dictation works without it, and you can turn it on later in Settings.")

            if state.engine.permissions.screenRecordingGranted {
                Label("Screen Recording is on. You're set.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                HStack(spacing: 8) {
                    Button("Allow Screen Recording") {
                        _ = state.engine.permissions.requestScreenRecording()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Open System Settings") {
                        state.engine.permissions.openScreenRecordingSettings()
                    }
                    .buttonStyle(.bordered)
                }

                Text("macOS decides what an app may do when it starts, so after ticking the box you'll need to relaunch Murmur before it can hear a call.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Button("Relaunch Murmur") {
                    state.engine.permissions.relaunch()
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Hold a key. Talk. Your words appear wherever you're typing.")
                .font(.title3)

            Text("""
                Murmur transcribes speech entirely on this Mac. No account, no API key, and \
                after the one-time model download it makes no network requests at all.

                Setting up takes about two minutes: three macOS permissions, then a model \
                download. macOS asks for each permission separately — Murmur will take you \
                straight to the right settings pane each time.
                """)
            .foregroundStyle(.secondary)

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(PermissionsManager.Permission.allCases) { permission in
                        HStack(spacing: 10) {
                            statusIcon(state.engine.permissions.status(for: permission))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(permission.title).font(.callout)
                                Text(permission.why)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(6)
            }
        }
    }

    private func permissionStep(_ permission: PermissionsManager.Permission) -> some View {
        let status = state.engine.permissions.status(for: permission)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                statusIcon(status)
                Text(statusText(status)).font(.title3)
            }

            Text(permission.why)
                .foregroundStyle(.secondary)

            if permission.mayRequireRelaunch {
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        "Tick the box in System Settings, then click **Relaunch Murmur** below. macOS decides what an app is allowed to do when it starts, so a running app usually can't see a permission you just granted.",
                        systemImage: "info.circle"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    if !state.engine.permissions.duplicateCopies.isEmpty {
                        Label(
                            "There is more than one copy of Murmur on this Mac, and System Settings shows them under the same name — so it's easy to tick the wrong one. Keep only \(Bundle.main.bundleURL.path) and delete the others, then try again.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                    }
                }
            }

            HStack {
                Button(status == .notDetermined ? "Grant Access" : "Open System Settings") {
                    Task {
                        let result = await state.engine.permissions.request(permission)
                        // The audio engine deliberately doesn't touch the microphone until
                        // it's allowed to; now that it is, warm it up so the user's first
                        // dictation is as fast as every one after it.
                        if permission == .microphone, result == .granted {
                            state.engine.recorder.prewarm()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(status == .granted)

                Button("Recheck") {
                    state.engine.permissions.refresh()
                    if permission == .inputMonitoring || permission == .accessibility {
                        // Rebuilding the tap in place sometimes works without a relaunch;
                        // try that before telling the user to restart.
                        state.engine.startHotkeys()
                    }
                }

                if permission.mayRequireRelaunch {
                    Button("Relaunch Murmur") {
                        state.engine.permissions.relaunch()
                    }
                    .buttonStyle(.bordered)
                }
            }

            if permission.mayRequireRelaunch, status != .granted {
                GroupBox("Still not working?") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("macOS remembers permissions per app *signature*. Rebuilding Murmur from source changes that signature, which can leave a ticked box in System Settings that no longer applies to the app you're running.")
                        Text("This clears Murmur's entries so you can grant them fresh. It only affects Murmur.")
                        Button("Reset Murmur's Permissions and Relaunch") {
                            state.engine.permissions.resetAllAndRelaunch()
                        }
                        .buttonStyle(.bordered)
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }

            if permission.mayRequireRelaunch {
                GroupBox("If Murmur isn't in the list") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("macOS often won't add Murmur to this list on its own. That's expected for an app signed the way Murmur is, and not a sign anything is wrong — you add it by hand once.")

                        Text("1. In System Settings, click the **+** button under the list.")
                        Text("2. Press **⇧⌘G** in the file picker and paste the path below, or use the button to reveal Murmur in Finder and drag it in.")
                        Text("3. Make sure the switch next to Murmur is **on**, then come back and click **Relaunch Murmur**.")

                        HStack(spacing: 8) {
                            Text(state.engine.permissions.appPath)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(state.engine.permissions.appPath, forType: .string)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button("Show Murmur in Finder") {
                            state.engine.permissions.revealAppInFinder()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }
        }
    }

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch state.engine.models.state {
            case .ready:
                HStack(spacing: 10) {
                    statusIcon(.granted)
                    Text("Speech model ready").font(.title3)
                }
                Text("Using \(state.engine.models.engine.displayName), \(state.engine.models.diskUsageDescription) on disk.")
                    .foregroundStyle(.secondary)

            case .downloading(let progress):
                Text("Downloading the speech model").font(.title3)
                ProgressView(value: progress.fraction) {
                    Text(progress.description).font(.caption)
                }
                Text("About 600 MB, once. After this Murmur never touches the network again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .loading, .warmingUp:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(state.engine.models.state.summary)
                }

            case .failed(let message):
                HStack(spacing: 10) {
                    statusIcon(.denied)
                    Text("Model download failed").font(.title3)
                }
                Text(message).font(.callout).foregroundStyle(.secondary)
                Button("Try again") { state.engine.models.load() }
                    .buttonStyle(.borderedProminent)

            case .idle:
                Text("Murmur needs a speech model before it can transcribe.").font(.title3)
                Text("The download is about 600 MB and happens once.")
                    .foregroundStyle(.secondary)
                Button("Download now") { state.engine.models.load() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var tryItStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Hold \(state.settings.hotkey.displayName) and say something.")
                .font(.title3)

            // FR-1: prove the tap actually receives both edges before blaming the user.
            GroupBox("Hotkey test") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 16) {
                        checkRow("Key press received", done: sawKeyDown)
                        checkRow("Key release received", done: sawKeyUp)
                    }
                    if sawKeyDown && sawKeyUp {
                        Label("Your hotkey works.", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                            .font(.callout)
                    } else {
                        Text("Nothing yet — hold and release \(state.settings.hotkey.displayName).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if sawKeyDown == false {
                GroupBox("If nothing happens") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Something else may have claimed the key. The usual culprits are **Raycast**, **Alfred** and **Karabiner-Elements** — all three can bind bare modifiers or double-taps.")
                        Text("Check their settings, or pick a different key in Murmur's Dictation settings. Right ⌥ is a good second choice.")
                        Button("Open Dictation Settings") {
                            WindowPresenter.settings.show()
                        }
                        .buttonStyle(.link)
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Then try dictating here:").font(.callout)
                TextEditor(text: $testFieldText)
                    .font(.body)
                    .frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            }
        }
        .onAppear {
            state.engine.hotkeys.isCapturingForTest = true
            state.engine.hotkeys.testObserver = { event in
                switch event {
                case .keyDown: sawKeyDown = true
                case .keyUp: sawKeyUp = true
                default: break
                }
            }
        }
    }

    // MARK: - Bits

    private func checkRow(_ label: String, done: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(done ? .green : .secondary)
            Text(label).font(.callout)
        }
    }

    private func statusIcon(_ status: PermissionsManager.Status) -> some View {
        Image(systemName: status == .granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .foregroundStyle(status == .granted ? Color.green : (status == .denied ? .red : .orange))
            .font(.system(size: 16))
    }

    private func statusText(_ status: PermissionsManager.Status) -> String {
        switch status {
        case .granted: return "Granted"
        case .denied: return "Not granted"
        case .notDetermined: return "Not asked yet"
        }
    }
}
