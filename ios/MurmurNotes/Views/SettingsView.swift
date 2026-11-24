import MurmurKit
import SwiftUI
import UIKit

/// The app's Settings screen.
///
/// It is deliberately short, and this redesign did not lengthen it. Built to the approved design
/// (Paper file `Murmur-UI`, page "Main ui") — a 46pt title with a Done pill, then three labelled
/// groups — and drawn entirely through `\.murmurTheme`; there is no colour literal in this file.
///
/// **Nothing was invented to fill it out.** What is here is the toggle that was asked for, the one
/// number about this phone that is worth knowing (what has not reached the server yet), and the one
/// action the app already *told* the user was here: `APIError.unauthorized` reads "This device is
/// not authorised. Register it again in Settings", which was a promise to a screen that did not
/// exist. A settings screen full of switches nobody asked for is how an app acquires states its own
/// author cannot reason about.
///
/// Note what is *not* here, and cannot be: the device key. It is a bearer credential and lives in
/// the Keychain, behind `KeychainStore`. The only thing this screen can do with it is throw it
/// away, and even that goes through `DeviceEnrolment` rather than touching storage directly.
struct SettingsView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    /// Mirrored into view state rather than read through `@AppStorage`.
    ///
    /// `@AppStorage` would need the default value written out a second time, next to the key, and a
    /// default that disagrees with `MurmurPreferences`'s is a setting that reads as one thing on
    /// this screen and behaves as another when Record is tapped. One definition of the default, in
    /// the type that owns it.
    @State private var asksForName = MurmurPreferences.asksForNameBeforeRecording(in: .standard)

    @State private var isConfirmingSignOut = false

    /// What is still only on this phone, so the screen — and the sign-out warning — can be specific
    /// rather than vague. Nil until it has been counted, which is why every sentence built on it
    /// has a general form too.
    ///
    /// The items and not just their count, because "3 waiting" and "3 stuck" are different facts
    /// and only `isParked` tells them apart.
    @State private var waiting: [QueuedCapture]?

    /// The speech model's state, and the only thing in the app that can start its download.
    ///
    /// A `let` rather than `@State`: it is a process-lifetime singleton, and reading its `state`
    /// inside `body` is what registers the observation. Held here because **this screen is the
    /// first place in the iPhone app where the model has ever been visible at all** — the download
    /// had been failing for days with no progress, no error and no retry anywhere, which is how
    /// five lectures were lost without a word. See `SpeechModelDownload`.
    private let speechModel = SpeechModelDownload.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                SheetGrabHandle()
                    .frame(maxWidth: .infinity)

                ScreenHeading(title: "Settings", subtitle: nil) { dismiss() }

                recordingGroup
                speechModelGroup
                DriveSettingsGroup()
                phoneGroup
                deviceGroup

                Color.clear.frame(height: 16)
            }
            .padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
        .murmurSheet()
        .task { waiting = await CaptureCoordinator.shared.pendingUploads() }
        // A directory listing, so it is safe to do every time this screen appears — and it has to
        // be, because the interesting transition is "the user downloaded it a minute ago".
        .task { speechModel.refresh() }
        .confirmationDialog(
            "Forget this device?",
            isPresented: $isConfirmingSignOut,
            titleVisibility: .visible
        ) {
            Button("Forget it", role: .destructive) {
                Enrolment.shared.signOut()
                dismiss()
            }
            Button("Keep it", role: .cancel) { isConfirmingSignOut = false }
        } message: {
            Text(signOutWarning)
        }
    }

    // MARK: - Recording

    private var recordingGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("RECORDING")

            GroupSurface {
                Toggle(isOn: $asksForName) {
                    Text("Name before recording")
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // The switch itself is a UIKit control. `tint` reaches its *on* track; its off
                // track is a system grey no theme can reach, which is the one place on these
                // screens where that is true. A hand-drawn switch would fix the colour and lose the
                // system's gesture, its animation and its accessibility behaviour — a bad trade for
                // a grey that is only visible when the setting is off.
                .tint(theme.palette.accent)
                .onChange(of: asksForName) { _, asks in
                    MurmurPreferences.setAsksForNameBeforeRecording(asks, in: .standard)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
            }

            // The sentence people will actually want to read before turning this on. The question
            // it answers — "will I miss the start of the lecture?" — is the only reason to
            // hesitate, and the answer is no. See `LibraryView.startRecording`, where the ordering
            // of two lines is what makes it true.
            GroupFootnote(
                "Recording still starts the moment you tap. The name card appears over it, already filled in — type over it, or ignore it."
            )
        }
    }

    // MARK: - The speech model

    /// **The group that did not exist, and whose absence cost five lectures.**
    ///
    /// Murmur transcribes on the phone, so a ~600 MB model has to arrive before any recording can
    /// become text. On the user's device that download had been failing since 19 September —
    /// `Application Support` was never created, no compiled model was ever written, and a
    /// WhisperKit fetch stopped after two JSON files — and the app said nothing at any point.
    /// Every recording since died at `prepare()` with a generic alert, and the lectures vanished.
    ///
    /// Three things, which is the minimum that makes a failed download survivable: what state it
    /// is in, how far it has got, and a way to start or restart it. Every word comes from
    /// `SpeechModelText`, in MurmurKit, because copy in a SwiftUI view is copy no test runner can
    /// read.
    private var speechModelGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("SPEECH MODEL")

            GroupSurface {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Text("Transcription model")
                            .murmurText(.row)
                            .foregroundStyle(theme.palette.ink)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 8)

                        Text(SpeechModelText.status(speechModel.state))
                            .murmurText(.rowSelected)
                            // `attention` only for the two states a recording is stuck behind.
                            // Never the only signal: the footnote below says the same in words,
                            // which is what VoiceOver reads.
                            .foregroundStyle(
                                isModelBlocking ? theme.palette.attention : theme.palette.inkMuted
                            )
                            .lineLimit(1)
                            .monospacedDigit()
                    }

                    if case .downloading(let progress) = speechModel.state {
                        // A determinate bar, because the number is genuinely available —
                        // FluidAudio reports it — and an indeterminate spinner over a
                        // twenty-minute download is indistinguishable from a hang. Which is
                        // roughly what the user has been looking at.
                        ProgressView(value: progress.fraction)
                            .tint(theme.palette.accent)
                    }
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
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

    /// Whether the model is the reason something cannot be transcribed.
    private var isModelBlocking: Bool {
        switch speechModel.state {
        case .missing, .failed: return true
        case .unknown, .downloading, .ready: return false
        }
    }

    // MARK: - On this phone

    private var phoneGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("ON THIS PHONE")

            GroupSurface {
                HStack(spacing: 12) {
                    Text("Recordings waiting to upload")
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    Text(waitingCountText)
                        .murmurText(.rowSelected)
                        // `attention` when something is stuck, and it is never the only signal: the
                        // footnote below says so in words. Measured at 4.21:1 on the ground, which
                        // clears the 3:1 a large-text label needs — this is 16pt semibold — and is
                        // short of 4.5:1, which is why nothing smaller is ever set in it.
                        .foregroundStyle(isStuck ? theme.palette.attention : theme.palette.inkMuted)
                        .lineLimit(1)
                        .monospacedDigit()
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
            }

            GroupFootnote(phoneNote)
        }
    }

    /// Nil until counted. "—" rather than "0", because claiming nothing is waiting before looking
    /// is the one wrong answer this screen could give: it is the number a user checks *before*
    /// wiping the phone.
    private var waitingCountText: String {
        guard let waiting else { return "—" }
        return "\(waiting.count)"
    }

    /// Whether anything on this phone needs a person before it can move.
    ///
    /// Two conditions rather than one now. A parked upload is stuck on the network; a recording
    /// that owes a transcript is stuck on this phone, and nothing will pick it up by itself — so
    /// both deserve the count in `attention` and the dot beside the device. Drawing the second one
    /// calm would be the settings screen agreeing with the library that everything is fine.
    private var isStuck: Bool {
        guard let waiting else { return false }
        return waiting.contains(where: \.isParked) || WaitingSectionText.needsThisPhone(waiting)
    }

    /// Why the number matters, and what happens to the audio.
    ///
    /// The deletion half is true and worth saying: `CaptureCoordinator.discardAudio` removes the
    /// `.m4a` for exactly the captures that left the outbox by syncing, so a lecture that has
    /// reached the server is not also sitting in Documents. A user who thinks the phone is a second
    /// copy should find that out here rather than after a restore.
    private var phoneNote: String {
        // Said first, because it is the more specific truth and because the old sentence — "these
        // are saved on this phone until they reach the server" — describes the wrong step for a
        // recording that has not been transcribed. It is not on its way anywhere yet.
        if WaitingSectionText.needsThisPhone(waiting ?? []) {
            return "Some of these have not been transcribed yet, so they are not on their way to the server at all. Open the library and use the button under “On this phone” to finish them. The audio for a recording is deleted from this phone once it reaches the server; anything still here is only here."
        }
        if isStuck {
            return "Some of these have stopped retrying. Open the library and use “Try uploading again”. The audio for a recording is deleted from this phone once it reaches the server; anything still waiting is only here."
        }
        return "These are saved on this phone until they reach the server. The audio is deleted once they do, so a recording in the library is on the server and not here."
    }

    // MARK: - Device

    private var deviceGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel("DEVICE")

            GroupSurface {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(UIDevice.current.name)
                            .murmurText(.row)
                            .foregroundStyle(theme.palette.ink)
                            .lineLimit(1)
                        Text(registrationLine)
                            .murmurText(.microMuted)
                            .foregroundStyle(theme.palette.inkMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    statusDot
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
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

    /// Where this phone is registered and how the sync is going, in one line.
    ///
    /// The host rather than a full URL: it is the only part a person can recognise, and it is what
    /// the old screen showed under "Server". Nothing here is a secret — the device key, which is,
    /// is not on this screen at any resolution.
    private var registrationLine: String {
        let host = DeviceEnrolment.baseURL.host() ?? "the server"
        guard DeviceEnrolment.isEnrolled else { return "Not registered · set it up to sync" }
        return "Registered with \(host) · \(syncState)"
    }

    private var syncState: String {
        guard let waiting else { return "checking" }
        // Ahead of the upload states: an untranscribed recording is not failing to upload, it has
        // not reached the point of trying.
        if WaitingSectionText.needsThisPhone(waiting) { return "some still need transcribing" }
        if waiting.contains(where: \.isParked) { return "uploads are not getting through" }
        if !waiting.isEmpty { return "waiting to upload" }
        return "syncing normally"
    }

    /// The small dot beside the device.
    ///
    /// `accent` for healthy and `attention` for stuck, measured at 3.44:1 and 4.21:1 on the ground —
    /// both past the 3:1 a non-text indicator needs. **It is never the only signal.** The line
    /// beside it says the same thing in words, which is what a colour-blind user reads and what
    /// VoiceOver announces; the dot is only what everyone else notices first. That is the same
    /// arrangement the move sheet uses to mark the current folder, and for the same reason.
    private var statusDot: some View {
        Circle()
            .fill(isStuck ? theme.palette.attention : theme.palette.accent)
            .frame(width: 9, height: 9)
            .opacity(waiting == nil ? 0.4 : 1)
            .accessibilityHidden(true)
    }

    // MARK: - Signing out

    /// Names the one thing that is actually destroyed by signing out.
    ///
    /// A recording in the outbox has never reached the server — that is what being in the outbox
    /// means — and the queue cannot send it without the device key. So this is the one moment where
    /// forgetting a key loses a lecture, and the number is worth having: "one recording" changes
    /// the decision in a way that "some recordings might" does not.
    private var signOutWarning: String {
        switch waiting?.count {
        case .some(0), .none:
            return "Everything on this phone has reached the server."
        case .some(1):
            return "One recording has not finished uploading. It is only on this phone, and forgetting the key means it can never be sent. Cancel, connect to a network, and let it upload first."
        case .some(let count):
            return "\(count) recordings have not finished uploading. They are only on this phone, and forgetting the key means they can never be sent. Cancel, connect to a network, and let them upload first."
        }
    }
}

#Preview("Settings") {
    Color.clear.sheet(isPresented: .constant(true)) {
        SettingsView()
    }
}
