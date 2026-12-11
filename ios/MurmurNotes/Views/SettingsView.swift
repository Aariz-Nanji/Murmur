import MurmurKit
import SwiftUI
import UIKit

/// The pages Settings opens.
enum SettingsPage: String, Hashable, Identifiable {
    case lockScreen, privacy, marks, speechModel, folders, drive, appIcon, server, deviceKey
    var id: String { rawValue }
}

/// The app's Settings, D · Pastel Cards (boards S1–S3, F1).
///
/// Pushed onto the library's stack ("‹ Lectures"), as four grouped sections on `raised`: Privacy,
/// Recording, Library and This iPhone. Each row that holds more than a switch opens its own page,
/// which pushes on with "‹ Settings". Drawn entirely through `\.murmurTheme`.
///
/// **Nothing was invented to fill it out.** Every row describes something the app does today. Lock
/// Screen and Marks are shown as static values rather than disclosure rows until those settings
/// exist.
///
/// Note what is *not* here, and cannot be: the device key itself. It is a bearer credential and
/// lives in the Keychain, behind `KeychainStore`. The only thing this screen can do with it is
/// throw it away, and even that goes through `DeviceEnrolment`.
struct SettingsView: View {

    /// The library's folder list, for the Folders row and page. Handed down rather than fetched
    /// here, so Settings › Folders and the library's chips cannot disagree.
    var folders: [Folder] = []
    /// `LibraryView.settle(after:)`: what a folder change owes the library.
    var settle: (LibraryAction) async -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    /// Mirrored into view state rather than read through `@AppStorage`, so the default lives once,
    /// in `MurmurPreferences`.
    @State private var asksForName = MurmurPreferences.asksForNameBeforeRecording(in: .standard)

    /// What is still only on this phone. Nil until counted.
    @State private var waiting: [QueuedCapture]?

    @State private var page: SettingsPage?

    /// The icon iOS currently shows, refreshed on appear and when returning from the App icon page.
    @State private var currentAppIcon = AppIconVariant(alternateIconName: UIApplication.shared.alternateIconName)

    /// The speech model's state, and the only thing in the app that can start its download.
    private let speechModel = SpeechModelDownload.shared

    /// Google Drive connection and active export state, for the summary row and pushed page.
    private let drive = DriveExportCenter.shared

    #if DEBUG
    /// Debug gallery only: open straight onto one page.
    var initialPage: SettingsPage?
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                PageHeading(back: "Lectures", title: "Settings") { dismiss() }

                privacyGroup
                recordingGroup
                libraryGroup
                phoneGroup

                Text(versionLine)
                    .murmurText(.footnote)
                    .foregroundStyle(theme.palette.inkFaint)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background(theme.palette.ground.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { waiting = await CaptureCoordinator.shared.pendingUploads() }
        // A directory listing, so it is safe to do every time this screen appears.
        .task { speechModel.refresh() }
        .task { await drive.refresh() }
        .onAppear {
            currentAppIcon = AppIconVariant(alternateIconName: UIApplication.shared.alternateIconName)
            #if DEBUG
            if page == nil {
                if let initialPage {
                    page = initialPage
                } else if ProcessInfo.processInfo.arguments.contains("-MurmurAppIcon") {
                    page = .appIcon
                }
            }
            #endif
        }
        .onChange(of: page) { _, newPage in
            if newPage == nil {
                currentAppIcon = AppIconVariant(alternateIconName: UIApplication.shared.alternateIconName)
            }
        }
        .navigationDestination(item: $page) { page in
            SettingsPageView(
                page: page,
                folders: folders,
                waiting: waiting,
                settle: settle
            )
        }
    }

    // MARK: - Groups

    private var privacyGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("Privacy")
            GroupSurface {
                SettingsValueRow(title: "Lock Screen", value: "Private")
                RowDivider()
                SettingsRow(title: "How Murmur handles your recordings") { page = .privacy }
            }
            GroupFootnote(
                "While you record, the Lock Screen and expanded Dynamic Island show “Recording” and the time (compact Dynamic Island shows the recording dot and time; minimal shows only the dot). None of them show the lecture's name or folder."
            )
        }
    }

    private var recordingGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("Recording")
            GroupSurface {
                Toggle(isOn: $asksForName) {
                    Text("Name before recording")
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(MurmurToggleStyle())
                .onChange(of: asksForName) { _, asks in
                    MurmurPreferences.setAsksForNameBeforeRecording(asks, in: .standard)
                }
                RowDivider()
                SettingsValueRow(title: "Marks", value: "Just a tap")
                RowDivider()
                SettingsRow(title: "Speech model", value: speechModelValue) { page = .speechModel }
            }
            GroupFootnote(
                "When Name before recording is on, recording still starts right away and the name card appears over it."
            )
            GroupFootnote(
                "Tap Mark while recording to save a moment. Marks come back in your notes with what was being said, and their passages are ruled in the transcript."
            )
            GroupFootnote(
                "Action Button (iOS 18 or later): in the Settings app › Action Button, choose Controls, then Murmur's Record or Mark. Press and hold to start recording, even when the phone is locked; while it records, press and hold again to add a mark. To stop, open Murmur and tap Stop."
            )
        }
    }

    /// "On this iPhone" for ready, as board S1 writes it; otherwise `SpeechModelText`'s word.
    private var speechModelValue: String {
        if case .ready = speechModel.state { return "On this iPhone" }
        return SpeechModelText.status(speechModel.state)
    }

    private var libraryGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("Library")
            GroupSurface {
                SettingsRow(title: "Folders", value: "\(folders.count)") { page = .folders }
                RowDivider()
                SettingsRow(title: "Google Drive", value: driveValue) { page = .drive }
            }
        }
    }

    private var driveValue: String {
        guard DeviceEnrolment.isEnrolled else { return "Not connected" }
        switch drive.availability {
        case .unknown:
            return "Checking…"
        case .notConfigured:
            return "Not set up"
        case .unreachable:
            return DriveExportText.needsReconnectChip
        case .ready:
            guard let connection = drive.connection else { return "Not connected" }
            if connection.status == .needsReconnect {
                return DriveExportText.needsReconnectChip
            }
            if drive.activeBulkRun != nil {
                return "Exporting"
            }
            return "Connected"
        }
    }

    private var phoneGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("This iPhone")
            GroupSurface {
                SettingsRow(title: AppIconText.sectionTitle, value: currentAppIcon.pickerTitle) {
                    page = .appIcon
                }
                RowDivider()
                SettingsRow(title: "Server", value: serverValue) { page = .server }
                RowDivider()
                SettingsRow(title: "Device key") { page = .deviceKey }
            }
        }
    }

    private var serverValue: String {
        guard DeviceEnrolment.isEnrolled else { return "Not connected" }
        guard let waiting else { return "Checking…" }
        if WaitingSectionText.needsThisPhone(waiting) { return "Needs transcribing" }
        if waiting.contains(where: \.isParked) { return "Not getting through" }
        if !waiting.isEmpty { return "\(waiting.count) waiting" }
        return "Connected"
    }

    /// "Murmur 0.1 (4)", read from the bundle so it is the number that shipped.
    private var versionLine: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Murmur \(version) (\(build))"
    }
}

// MARK: - The pages

private struct SettingsPageView: View {
    let page: SettingsPage
    let folders: [Folder]
    let waiting: [QueuedCapture]?
    let settle: (LibraryAction) async -> Void

    var body: some View {
        switch page {
        case .lockScreen: LockScreenSettingsPage()
        case .privacy: RecordingsPrivacyPage()
        case .marks: MarksSettingsPage()
        case .speechModel: SpeechModelPage()
        case .folders: FoldersView(folders: folders, presentation: .pushed, settle: settle)
        case .drive:
            SettingsPageScaffold(title: "Google Drive") {
                DriveSettingsGroup(showsGroupLabel: false)
            }
        case .appIcon:
            SettingsPageScaffold(title: AppIconText.sectionTitle) {
                AppIconSettingsGroup(showsGroupLabel: false)
            }
        case .server: ServerPage(waiting: waiting)
        case .deviceKey: DeviceKeyPage(waiting: waiting)
        }
    }
}

/// The scroll every settings page shares: "‹ Settings", a bold title, its content.
private struct SettingsPageScaffold<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeading(back: "Settings", title: title, isTopLevel: false) { dismiss() }
                content()
            }
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background(theme.palette.ground.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// A preview drawn on a darker panel, with its caption under it (boards S2, S3).
private struct PreviewPanel<Content: View>: View {
    let caption: String
    @ViewBuilder let content: () -> Content

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(16)
                .frame(maxWidth: .infinity)
                .background(
                    theme.palette.groundSunken,
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(theme.palette.hairline, lineWidth: 1)
                )
                .accessibilityElement(children: .combine)
            Text(caption)
                .murmurText(.footnote)
                .foregroundStyle(theme.palette.inkQuiet)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, theme.metrics.gutter)
    }
}

// MARK: S2 · Lock Screen

private struct LockScreenSettingsPage: View {
    @Environment(\.murmurTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let previewLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))

        SettingsPageScaffold(title: "Lock Screen") {
            PreviewPanel(caption: "Preview · what anyone near your phone can see") {
                previewLayout {
                    RecordingChip()
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                    Text("32:10")
                        .murmurText(.lockPreviewTimer)
                        .foregroundStyle(theme.palette.ink)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(
                    theme.palette.groundRaised,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Recording, 32 minutes 10 seconds")
            }

            GroupSurface {
                DriveInfoRow(text: "Private")
            }
            GroupFootnote(
                "While you record, the Lock Screen and expanded Dynamic Island show “Recording” and the time (compact Dynamic Island shows the recording dot and time; minimal shows only the dot). None of them show the lecture's name or folder."
            )
        }
    }
}

// MARK: S3 · Marks

private struct MarksSettingsPage: View {
    @Environment(\.murmurTheme) private var theme

    var body: some View {
        SettingsPageScaffold(title: "Marks") {
            PreviewPanel(caption: "Preview · how a mark comes back in your notes") {
                VStack(alignment: .leading, spacing: 12) {
                    NoteSectionHeader(title: "Worked example")
                    MarkQuoteCard(
                        time: "27:41", word: nil,
                        quote: "This exact question, a 2×2 with a repeated root, has been on the paper three years running."
                    )
                }
                .environment(\.noteTint, .slate)
            }

            GroupSurface {
                DriveInfoRow(text: "Just a tap")
            }
            GroupFootnote(
                "Tap Mark while recording to save the moment. It comes back in the lecture's notes with what was being said, and its passage is ruled in the transcript."
            )
        }
    }
}

// MARK: How Murmur handles your recordings

private struct RecordingsPrivacyPage: View {
    @Environment(\.murmurTheme) private var theme

    private var host: String { DeviceEnrolment.baseURL.host() ?? "your server" }

    var body: some View {
        SettingsPageScaffold(title: "Your recordings") {
            VStack(alignment: .leading, spacing: 12) {
                step("mic", "Recording",
                     "Murmur records audio to a file on this iPhone.")
                step("waveform", "Transcribing",
                     "The speech model on this iPhone turns the audio into a transcript.")
                step("arrow.up.circle", "Uploading",
                     "The transcript, your marks, and the lecture's name, date and length go to Murmur's server, \(host). The audio is deleted from this iPhone once the transcript has reached the server.")
                step("sparkles", "Notes",
                     "Your server sends the transcript to the AI model it is set up with, which writes the notes. The notes and the transcript are kept on your server.")
                step("externaldrive", "Google Drive",
                     "Only if you connect it in Settings. Then, when you export, the server writes the notes (and the transcript, if you include it) into the Drive folders you choose, as Google Docs.")
            }
            .padding(.horizontal, theme.metrics.gutter)
        }
    }

    private func step(_ systemImage: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(theme.palette.ink)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .murmurText(.rowSelected)
                    .foregroundStyle(theme.palette.ink)
                Text(text)
                    .murmurText(.captionMuted)
                    .foregroundStyle(theme.palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(
            theme.palette.groundRaised,
            in: RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: Speech model

/// **The group whose absence once cost five lectures.** Murmur transcribes on the phone, so a
/// ~600 MB model has to arrive before any recording can become text. What state it is in, how far
/// it has got, and a way to start or restart it — every word from `SpeechModelText`.
private struct SpeechModelPage: View {
    @Environment(\.murmurTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    private let speechModel = SpeechModelDownload.shared

    var body: some View {
        let rowLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))

        SettingsPageScaffold(title: "Speech model") {
            VStack(alignment: .leading, spacing: 10) {
                GroupSurface {
                    VStack(alignment: .leading, spacing: 12) {
                        rowLayout {
                            Text("Transcription model")
                                .murmurText(.row)
                                .foregroundStyle(theme.palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                            Text(SpeechModelText.status(speechModel.state))
                                .murmurText(.rowSelected)
                                .foregroundStyle(theme.palette.inkMuted)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                                .fixedSize(horizontal: false, vertical: true)
                                .monospacedDigit()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if case .downloading(let progress) = speechModel.state {
                            // A determinate bar for a download (not a pipeline stage): the number
                            // is real, and a spinner over a twenty-minute download looks hung.
                            ProgressView(value: progress.fraction)
                                .tint(theme.palette.accent)
                        }
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, 16)
                    .accessibilityElement(children: .combine)
                }

                if let title = SpeechModelText.actionTitle(speechModel.state) {
                    WideAccentButton(title: title, systemImage: "arrow.down.circle") {
                        speechModel.download()
                    }
                    .padding(.horizontal, theme.metrics.gutter)
                    .padding(.top, 4)
                }

                GroupFootnote(SpeechModelText.footnote(speechModel.state))
            }
        }
        .task { speechModel.refresh() }
    }
}

// MARK: Server

private struct ServerPage: View {
    let waiting: [QueuedCapture]?

    @Environment(\.murmurTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let rowLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))

        SettingsPageScaffold(title: "Server") {
            VStack(alignment: .leading, spacing: 10) {
                GroupSurface {
                    DriveInfoRow(text: registrationLine)
                    RowDivider()
                    rowLayout {
                        Text("Recordings waiting to upload")
                            .murmurText(.row)
                            .foregroundStyle(theme.palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                        Text(waitingCountText)
                            .murmurText(.rowSelected)
                            .foregroundStyle(theme.palette.inkMuted)
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 14)
                    .padding(.horizontal, 16)
                    .accessibilityElement(children: .combine)
                }
                GroupFootnote(phoneNote)
            }
        }
    }

    /// "—" rather than "0" before counting: claiming nothing is waiting before looking is the one
    /// wrong answer this screen could give.
    private var waitingCountText: String {
        guard let waiting else { return "—" }
        return "\(waiting.count)"
    }

    private var isStuck: Bool {
        guard let waiting else { return false }
        return waiting.contains(where: \.isParked) || WaitingSectionText.needsThisPhone(waiting)
    }

    private var registrationLine: String {
        let host = DeviceEnrolment.baseURL.host() ?? "the server"
        guard DeviceEnrolment.isEnrolled else { return "Not registered · set it up to sync" }
        return "Registered with \(host) · \(syncState)"
    }

    private var syncState: String {
        guard let waiting else { return "checking" }
        if WaitingSectionText.needsThisPhone(waiting) { return "some still need transcribing" }
        if waiting.contains(where: \.isParked) { return "uploads are not getting through" }
        if !waiting.isEmpty { return "waiting to upload" }
        return "syncing normally"
    }

    /// What happens to the audio — `CaptureCoordinator.discardAudio` removes it for exactly the
    /// captures that reached the server.
    private var phoneNote: String {
        if WaitingSectionText.needsThisPhone(waiting ?? []) {
            return "Some of these have not been transcribed yet, so they are not on their way to the server. Open the library and use the button under “On this phone” to finish them. Anything still here is only on this iPhone."
        }
        if isStuck {
            return "Some of these have stopped retrying. Open the library and use “Try uploading again”. Anything still waiting is only on this iPhone."
        }
        return "Recordings wait on this iPhone until their transcripts reach the server. The audio is then deleted from this iPhone."
    }
}

// MARK: Device key

private struct DeviceKeyPage: View {
    let waiting: [QueuedCapture]?

    @Environment(\.murmurTheme) private var theme
    @State private var isConfirmingSignOut = false

    var body: some View {
        SettingsPageScaffold(title: "Device key") {
            VStack(alignment: .leading, spacing: 10) {
                GroupSurface {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(UIDevice.current.name)
                            .murmurText(.row)
                            .foregroundStyle(theme.palette.ink)
                        Text("This iPhone's key is kept in the Keychain. Murmur uses it to talk to your server.")
                            .murmurText(.footnote)
                            .foregroundStyle(theme.palette.inkQuiet)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }

                OutlinedDestructiveButton(title: "Forget this device", systemImage: "key.slash") {
                    isConfirmingSignOut = true
                }
                .padding(.horizontal, theme.metrics.gutter)
                .padding(.top, 4)

                GroupFootnote(
                    "Your recordings stay on the server. Anything still waiting to upload is lost."
                )
            }
        }
        .confirmationDialog(
            "Forget this device?",
            isPresented: $isConfirmingSignOut,
            titleVisibility: .visible
        ) {
            Button("Forget it", role: .destructive) {
                Enrolment.shared.signOut()
                // The lectures the log names are the account's that was just left.
                CaptureMutations.shared.reset()
            }
            Button("Keep it", role: .cancel) { isConfirmingSignOut = false }
        } message: {
            Text(signOutWarning)
        }
    }

    /// Names the one thing that is actually destroyed by signing out: what has not reached the
    /// server yet.
    private var signOutWarning: String {
        switch waiting?.count {
        case .some(0), .none:
            return "Everything on this phone has reached the server."
        case .some(1):
            return "One recording has not finished uploading. It is only on this phone, and forgetting the key means it can't be sent. Cancel, connect to a network, and let it upload first."
        case .some(let count):
            return "\(count) recordings have not finished uploading. They are only on this phone, and forgetting the key means they can't be sent. Cancel, connect to a network, and let them upload first."
        }
    }
}

// MARK: - Settings row controls

/// Accessible switch matching DESIGN.md › Settings rows: white track with a charcoal knob when ON
/// (15.33:1), `control` track with a `quiet` knob when OFF (4.44:1). Replaces UIKit's UISwitch,
/// whose white knob blends into a white tint track in dark mode.
private struct MurmurToggleStyle: ToggleStyle {

    @Environment(\.murmurTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                configuration.label
                Spacer(minLength: 8)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule(style: .continuous)
                        .fill(configuration.isOn ? theme.palette.accent : theme.palette.control)
                        .frame(width: 50, height: 30)
                    Circle()
                        .fill(configuration.isOn ? theme.palette.ground : theme.palette.inkQuiet)
                        .frame(width: 26, height: 26)
                        .padding(2)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
                .accessibilityHidden(true)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPress())
        .accessibilityElement(children: .combine)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityRemoveTraits(.isButton)
    }
}

/// A read-only key/value row in a settings group (no disclosure chevron and no tap affordance).
/// Mirrors `SettingsRow`'s Dynamic Type stacking so it never truncates at accessibility sizes.
private struct SettingsValueRow: View {

    let title: String
    let value: String

    @Environment(\.murmurTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))

        layout {
            Text(title)
                .murmurText(.row)
                .foregroundStyle(theme.palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            Text(value)
                .murmurText(.row)
                .foregroundStyle(theme.palette.inkQuiet)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
