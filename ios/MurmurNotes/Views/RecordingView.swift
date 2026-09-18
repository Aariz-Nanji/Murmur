import SwiftUI
import MurmurKit
import UIKit

/// The screen a lecture is recorded on.
///
/// Built to the approved design (Paper file `Murmur-UI`, artboard "Recording"), and drawn entirely
/// through `\.murmurTheme` — there is not a colour literal in this file, which is what makes the
/// user-supplied themes promised later a small feature rather than a rewrite. See `MurmurPalette`.
///
/// Every decision here is made against one fact: **this view is on screen, lit, for ninety
/// minutes.** That is why the waveform is a single `Canvas` rather than seventy-two animated views,
/// why the timer only writes itself when the second it displays changes, why nothing on it uses
/// `repeatForever` unless it is the one-pixel recording dot, and why the controls are laid out by
/// consequence rather than by symmetry.
struct RecordingView: View {

    @Bindable var recorder: AudioRecorderService

    let onStop: () -> Void
    /// Put the recording screen away and go back to the library, **without stopping anything**.
    ///
    /// The chevron in the top-left. What makes it safe is the other half, in `LibraryView`: while
    /// `recorder.isCapturing` the record button is replaced by a way back in, so a minimised
    /// lecture is never a lecture with no route to its own Stop button. Without that half this
    /// button would be a trap, which is why it takes a closure rather than reaching for
    /// `@Environment(\.dismiss)`: the parent has to participate.
    let onMinimise: () -> Void

    /// Throw this recording away: stop capturing, delete the audio, never enqueue it.
    ///
    /// Already confirmed by the time this is called — the dialog is raised by this screen, because
    /// the sentence it has to say is about the elapsed time, and the elapsed time is here. The
    /// parent does the work and puts the screen away, the same division as `onStop`.
    let onDiscard: () -> Void

    /// Which folder this recording is going into, decided before the microphone opened and carried
    /// in the `CapturePlan`. Nil when it was started from the library at large.
    let folderName: String?
    let folderTint: FolderTint

    /// Whether to ask what this lecture is called — **over the top of a recording that is
    /// already running.**
    ///
    /// The ordering is the whole design of this feature and it is worth being explicit about.
    /// The microphone is opened by `LibraryView.startRecording` before anything on this screen is
    /// drawn, so by the time the field below has focus the opening sentence is already on disk.
    /// The alternative — ask first, record on Done — is the one that loses audio, and it loses it
    /// in the worst possible circumstances: a lecture starts once, the user is looking at a
    /// keyboard, and the thing they will never know they missed is the sentence that said what
    /// the lecture is about.
    ///
    /// Which also decides what this is *not*: there is no Cancel and no Start. The recording is
    /// not waiting for an answer, so the only thing the field can do is change a name, and
    /// dismissing it keeps the suggestion. That is why it is an inline card rather than a sheet
    /// or an alert — both of those read as a question the app is blocked on.
    @Binding var isNaming: Bool
    @Binding var proposedName: String
    /// Called when the user commits a name. Nothing is called if they never do.
    let onName: (String) -> Void

    @Environment(\.murmurTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Whether the discard confirmation is up. Local, because nothing outside this screen needs to
    /// know that a question was asked — only that it was answered, which is `onDiscard`.
    @State private var isConfirmingDiscard = false

    /// The wall-clock moment the timer started counting, for the line under it.
    ///
    /// Read from the session rather than from a `Date()` taken here, because this view is created
    /// after the microphone opens and — if the screen is minimised and reopened — more than once.
    /// A local `Date()` would relabel a ninety-minute lecture as having started whenever the user
    /// last looked at it, which is the bug `CapturePlan` exists to have fixed once already.
    private var startedAt: Date? { recorder.session?.startedAt }

    var body: some View {
        ZStack {
            FrostedBackdrop()

            VStack(spacing: 0) {
                topRow
                    .padding(.horizontal, theme.metrics.gutter)
                    .padding(.top, 8)

                // **Scrollable, and the Stop button is why.**
                //
                // At `accessibility5` the timer caps at 104pt, the pause notice is four lines of
                // 34pt body text and the three control labels grow with everything else. Laid out
                // as one rigid column that is taller than an iPhone, and SwiftUI resolves the
                // overflow by squeezing from the bottom — which puts Stop off the screen on the one
                // screen where Stop is the thing that must always be reachable.
                //
                // `minHeight: proxy.size.height` is what keeps the design intact at ordinary sizes:
                // the content is told to be at least a screenful, so the `Spacer`s inside it
                // distribute exactly as they would have in a plain `VStack` and nothing scrolls.
                // Only once the content genuinely exceeds a screenful does it become a scroll, and
                // `.scrollBounceBehavior(.basedOnSize)` stops it rubber-banding before then.
                //
                // `topRow` and `controls` stay outside it, pinned. A minimise button and a Stop
                // button that scrolled away would be the same bug in two places.
                GeometryReader { proxy in
                    ScrollView {
                        middle.frame(minHeight: proxy.size.height)
                    }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                }

                controls
                    .padding(.horizontal, theme.metrics.gutter)
                    .padding(.top, 22)
                    .padding(.bottom, 28)
            }
        }
        // Over everything, as on the library — one frosted surface rather than texture behind
        // clean shapes. Honours Reduce Transparency itself; see `FrostedBackdrop`.
        .frostedGrain()
        // The screen must not sleep mid-lecture — the recording survives it, but the user
        // watching the timer should not have to keep tapping.
        //
        // The idle-timer hold is released here and nowhere else, which is what makes a discard
        // cost nothing extra to get right: discarding dismisses this cover exactly as Stop does,
        // so the hold comes off through the same line. A `discard()` that released it itself would
        // be a second owner of one global flag, and the minimise chevron — which leaves the
        // recording running while this view disappears — already proves which of the two is
        // correct: the hold belongs to the *screen*, not to the recording.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .modifier(DiscardRecordingDialog(
            isPresented: $isConfirmingDiscard,
            elapsed: recorder.elapsed,
            confirm: onDiscard
        ))
    }

    /// Everything between the top row and the controls: the timer, the name prompt if it is up,
    /// the waveform, and whatever needs saying about the current state.
    ///
    /// Its own property rather than inline in `body` for the reason the library next door is split
    /// the same way — a SwiftUI `body` with this many branches in one chain exceeds the Swift type
    /// checker's budget and fails to compile with "unable to type-check this expression in
    /// reasonable time".
    private var middle: some View {
        VStack(spacing: 0) {
            // **The balance of this column, which is the whole of the second change.**
            //
            // It used to be three equal `Spacer`s — above the timer, between timer and waveform,
            // below the waveform — so the slack was shared three ways and the block floated in the
            // middle of the screen with the waveform sitting low, just above the controls. On a
            // real phone that reads as bottom-heavy, and it leaves nowhere for the live transcript
            // that lands here next.
            //
            // Now the two gaps above the waveform are *capped* and the one below is not, so all the
            // slack collects underneath. The timer and the waveform settle into the upper middle
            // and roughly the lower half of the column is deliberately empty — not stretched
            // furniture, just the space the transcript will occupy.
            //
            // Capped with `frame(maxHeight:)` rather than written as fixed padding because the
            // `minLength` has to survive: at the largest Dynamic Type sizes these collapse back to
            // 12 pt and 20 pt so the column can shrink into the scroll rather than squeezing the
            // pinned Stop button off the screen. See the note in `body`.
            Spacer(minLength: 12).frame(maxHeight: 56)

            timerBlock

            if isNaming {
                NamePrompt(name: $proposedName) { committed in
                    isNaming = false
                    onName(committed)
                } dismiss: {
                    isNaming = false
                }
                .padding(.top, 26)
            }

            Spacer(minLength: 20).frame(maxHeight: 34)

            RecordingWaveform(recorder: recorder)
                .frame(height: 96)
                .padding(.horizontal, theme.metrics.gutter)

            // Directly under the waveform rather than floated off it, because it is a caption on
            // the frozen bars above — the bars stopping and the sentence explaining why are one
            // statement, and a spacer between them would make it two. Its own top padding lives
            // inside the branches rather than out here: applied to the `EmptyView` this resolves to
            // when there is nothing to say, a padding modifier is a gap with nothing in it.
            pausedNotice

            // **The gap the transcript was left for, now filled.** Uncapped, so it takes whatever
            // is left over — and when there is nothing to show it collapses to the `Spacer` this
            // used to be, so a lecture with no preview looks exactly as it did before.
            LiveTranscriptPanel(live: recorder.live, gutter: theme.metrics.gutter)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - The top row

    private var topRow: some View {
        ZStack {
            // The pill is centred on the *screen*, not between its neighbours, which is why this is
            // a `ZStack` and not an `HStack` with two `Spacer`s. The chevron and the folder chip
            // are different widths — a chip reading "Fluid Mechanics" is five times the chevron —
            // and laid out in a row the pill would drift left as the folder name grew.
            RecordingStatePill(state: recorder.session?.state ?? .recording)

            HStack(spacing: 8) {
                minimiseButton
                Spacer(minLength: 8)
                folderChip
                overflowMenu
            }
        }
    }

    /// Where discard lives, and the placement is the whole safety argument.
    ///
    /// ### What it must not be
    ///
    /// **Not a fourth control in the Mark / Stop / Pause row.** Those three sit under the thumb and
    /// two of them are used constantly through a lecture; a destructive button beside them is one
    /// thumb-slip from Mark and one from Stop, on a screen the user is glancing at rather than
    /// looking at. Accidentally discarding a lecture in progress is the worst thing this app can
    /// do — worse than the crash-loss it was recently taught to survive, because there is no file
    /// left on disk to recover and the user did it to themselves.
    ///
    /// **Not beside the chevron.** The chevron means "keep recording, go and do something else",
    /// which is the exact opposite intent, and two small round controls in a corner is how a person
    /// in a hurry taps the wrong one.
    ///
    /// ### What it is
    ///
    /// The top-*trailing* corner — diagonally opposite Stop, the hardest place on the screen to
    /// reach one-handed — behind the same `⋯` overflow the library uses in the same corner. So the
    /// gesture is already learned, and reaching the irreversible thing takes three deliberate
    /// taps: open the menu, choose a destructive row that says it will ask, then confirm in a
    /// dialog whose default is to keep recording. None of the three is on a path to anything else;
    /// there is nothing else in the menu to slip off.
    ///
    /// A one-item menu is not an oversight. `WaitingCard` in the library is the same shape for the
    /// same reason — the menu *is* the guard rail, and collapsing it to a plain button would delete
    /// the step that makes an accidental first tap harmless.
    ///
    /// Drawn in `inkMuted` on `controlWash`, not in `attention`. `attention` measures 4.21:1 on
    /// `ground`: fine for a border or a glyph, under AA for a label, and a red control in the
    /// corner of a screen that is lit for ninety minutes reads as an error state rather than as an
    /// action. The redness belongs on the destructive row inside, where the system draws it and
    /// where it is read once.
    private var overflowMenu: some View {
        Menu {
            Button(role: .destructive) { isConfirmingDiscard = true } label: {
                Label(DiscardRecordingText.menuItem, systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .roundControl()
        }
        .accessibilityLabel("More")
        // Said out loud, because VoiceOver users cannot see that the menu holds one destructive
        // row — and "More" over a running lecture is exactly the kind of label somebody explores
        // by activating it.
        .accessibilityHint("Holds the option to discard this recording")
    }

    private var minimiseButton: some View {
        Button(action: onMinimise) {
            Image(systemName: "chevron.down")
                .font(.system(size: 17, weight: .semibold))
                .roundControl()
        }
        .buttonStyle(.plain)
        // Says what it does *and* what it does not do. "Minimise" alone, read out over a running
        // lecture, is ambiguous in the one way that matters.
        .accessibilityLabel("Back to library")
        .accessibilityHint("The recording keeps going. Return from the library to stop it.")
    }

    /// Where this recording is going, if it is going anywhere.
    ///
    /// Drawn with the same grammar as the library's chip row: a tint dot beside an actual folder,
    /// no dot beside anything that is not one. `folderNone` measures 1.57:1 against `ground` and is
    /// invisible at 8pt, so it is never drawn as a dot — which is the same reason All and Unfiled
    /// never had one.
    @ViewBuilder
    private var folderChip: some View {
        let palette = theme.palette

        HStack(spacing: 7) {
            if let folderName, !folderName.isEmpty, folderTint != .none {
                Circle()
                    .fill(palette.dot(for: folderTint))
                    .frame(width: 8, height: 8)
                Text(folderName)
                    .murmurText(.chipInactive)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text("No folder")
                    .murmurText(.chipInactive)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(palette.ink)
        .padding(.vertical, 9)
        .padding(.horizontal, 14)
        .background {
            Capsule().fill(palette.controlWash)
            Capsule().strokeBorder(palette.hairline, lineWidth: 1)
        }
        // Room for the chevron on one side and the pill in the middle. Past this it truncates
        // rather than pushing the pill off centre.
        //
        // **110 and not the 150 it was, because the trailing slot now holds two things.** The pill
        // is centred on the screen rather than between its neighbours, so the room on the right is
        // half the screen minus half the pill minus the gutter — about 113 pt on a 393 pt phone.
        // The overflow takes 46 of it plus an 8 pt gap, and the chip gets what is left. Truncating
        // "Fluid Mechanics" a few characters earlier is the right thing to give up here: the
        // folder is context, and the chip has never been the only place it is said.
        .frame(maxWidth: 110, alignment: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(folderName.map { "Recording into \($0)" } ?? "Not in a folder")
    }

    // MARK: - The timer

    private var timerBlock: some View {
        let palette = theme.palette
        let paused = recorder.isPaused

        return VStack(spacing: 10) {
            Text(Self.timeString(recorder.elapsed))
                .murmurText(.timer)
                // Muted while paused, which is the honest signal: the number is no longer moving,
                // so it should no longer look like the brightest thing on the screen. `inkMuted`
                // measures 5.77:1 on `ground` — clear of AA for body text, let alone at 76pt.
                .foregroundStyle(paused ? palette.inkMuted : palette.ink)
                .lineLimit(1)
                // The cap in `MurmurTextStyle.timer` takes this to 104pt at the top of Dynamic
                // Type, at which "00:00:00" in tabular figures is wider than any iPhone. Scaling is
                // what keeps it on one line — and one line is not a preference here: wrapped, the
                // second line of a clock is meaningless.
                .minimumScaleFactor(0.4)
                .padding(.horizontal, theme.metrics.gutter)
                // A clock read character by character ("zero zero colon four two…") is unusable.
                .accessibilityLabel(Self.spokenDuration(recorder.elapsed))
                .accessibilityAddTraits(.updatesFrequently)

            Text(footerLine)
                .murmurText(.timerFooter)
                .foregroundStyle(palette.inkMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, theme.metrics.gutter)

            if let warning = diskWarningLine {
                HStack(spacing: 7) {
                    Image(systemName: "externaldrive.badge.exclamationmark")
                        .font(.system(size: 13, weight: .semibold))
                        // The icon carries the alarm colour and the sentence does not, and that is
                        // a measurement rather than a preference: `attention` on `ground` is
                        // 4.21:1, which clears the 3:1 required of a non-text glyph and falls short
                        // of the 4.5:1 required of 13pt text. So the glyph is `attention` and the
                        // words are `ink` at 13.21:1.
                        .foregroundStyle(palette.attention)
                    Text(warning)
                        .murmurText(.caption)
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 14)
                .background(Capsule().fill(palette.controlWash))
                .padding(.horizontal, theme.metrics.gutter)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// "Started 14:32 · about 3 h 20 min of space".
    ///
    /// One line and not two labels, because the two facts are the same kind of fact — context for
    /// the number above them — and two stacked muted lines under a 76pt timer reads as a paragraph.
    private var footerLine: String {
        let started = startedAt.map {
            "Started " + $0.formatted(date: .omitted, time: .shortened)
        }
        let space = recorder.recordableSeconds > 0
            ? Self.spaceString(recorder.recordableSeconds) + " of space"
            : nil
        return [started, space].compactMap { $0 }.joined(separator: "  ·  ")
    }

    /// The disk warning, when there is one worth interrupting for.
    ///
    /// Both cases kept from the screen this replaces. The wording is the only thing that changed:
    /// the old one said "About 4 minutes of space left" in orange and "Storage almost full" in red,
    /// which are two colours for one meaning — see `MurmurPalette.attention`.
    private var diskWarningLine: String? {
        switch recorder.diskWarning {
        case .none:
            return nil
        case .low(let seconds):
            return "About \(max(1, seconds / 60)) minutes of space left"
        case .critical(let seconds):
            return seconds < 60
                ? "Storage is full — stop and free up space"
                : "Storage almost full — \(seconds / 60) minutes left"
        }
    }

    // MARK: - Paused

    /// Said before it happens, not apologised for afterwards.
    ///
    /// The one thing a user pausing a lecture needs to know is that the pause does not survive them
    /// leaving the app — see `AudioRecorderService.observeInterruptions()` for why it must not. A
    /// pause that silently resumed itself on the lock screen would be indistinguishable from a bug.
    @ViewBuilder
    private var pausedNotice: some View {
        if recorder.isPaused {
            Text("Paused. Recording restarts by itself if you leave the app or lock the phone — a paused recorder can be shut down by iOS, and that would cost the whole lecture.")
                .murmurText(.body)
                .foregroundStyle(theme.palette.inkMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.metrics.gutter + 8)
                .padding(.top, 22)
        } else if recorder.session?.state == .interrupted {
            // Kept from the behaviour this screen already had, which never said anything out loud:
            // an interrupted recording resumes itself, and the user was left watching a stopped
            // timer with no explanation. Now it says so.
            Text("Something else is using the microphone. Recording starts again by itself.")
                .murmurText(.body)
                .foregroundStyle(theme.palette.inkMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.metrics.gutter + 8)
                .padding(.top, 22)
        }
    }

    // MARK: - The controls

    /// Mark and Pause either side, Stop large and centred.
    ///
    /// **Sized by consequence.** Stop ends a lecture and is the only irreversible thing on the
    /// screen, so it is the biggest and the only one in the accent; Mark and Pause are both
    /// recoverable — an unwanted bookmark is ignorable, an unwanted pause is one tap from undone —
    /// so they are secondary circles. Equal-sized buttons would make Stop as easy to hit by
    /// accident as the two things that do not matter.
    private var controls: some View {
        HStack(alignment: .top, spacing: 0) {
            SecondaryControl(
                systemImage: "bookmark.fill",
                label: "Mark",
                isDisabled: recorder.session?.state != .recording
            ) {
                recorder.addBookmark()
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            // A bookmark is only meaningful while audio is being captured — see
            // `RecordingSession.addBookmark`, which refuses one otherwise. Disabled rather than
            // silently doing nothing.
            .accessibilityHint("Marks this moment in the recording")
            .frame(maxWidth: .infinity)

            StopControl(action: onStop)
                .frame(maxWidth: .infinity)

            SecondaryControl(
                systemImage: recorder.isPaused ? "play.fill" : "pause.fill",
                label: recorder.isPaused ? "Resume" : "Pause",
                isDisabled: !canPause
            ) {
                if recorder.isPaused {
                    recorder.resumeFromPause()
                } else {
                    recorder.pause()
                }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            .accessibilityHint(recorder.isPaused
                ? "Carries on the same recording"
                : "Stops capturing without ending the recording. It restarts by itself if you leave the app.")
            .frame(maxWidth: .infinity)
        }
    }

    /// Pause is offered while recording, Resume while paused, and neither while the system holds
    /// the microphone — there is nothing for either to act on during an interruption, and the app
    /// is already trying to get it back.
    private var canPause: Bool {
        switch recorder.session?.state {
        case .recording, .paused: return true
        default: return false
        }
    }

    // MARK: - Wording

    private static func timeString(_ interval: TimeInterval) -> String {
        let total = Int(max(0, interval))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    /// The same duration, said rather than shown.
    private static func spokenDuration(_ interval: TimeInterval) -> String {
        let total = Int(max(0, interval))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60

        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) hour\(hours == 1 ? "" : "s")") }
        if minutes > 0 { parts.append("\(minutes) minute\(minutes == 1 ? "" : "s")") }
        // Said even when zero, so a recording that has just started reads as "0 seconds recorded"
        // rather than as an empty label VoiceOver skips over.
        if seconds > 0 || parts.isEmpty {
            parts.append("\(seconds) second\(seconds == 1 ? "" : "s")")
        }
        return parts.joined(separator: " ") + " recorded"
    }

    /// "about 3 h 20 min", or "about 45 min" when there is less than an hour.
    ///
    /// Hedged with "about" on purpose. It is a division of free bytes by a constant bitrate, and
    /// presenting that as "3 h 22 min" would be a precision the number does not have.
    private static func spaceString(_ seconds: Int) -> String {
        let minutes = seconds / 60
        guard minutes >= 60 else { return "about \(max(1, minutes)) min" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "about \(hours) h" : "about \(hours) h \(remainder) min"
    }
}

// MARK: - "RECORDING"

/// The pill at the top of the screen that says what is happening.
///
/// The dot is the app's one use of `palette.recording`, which is the token's whole purpose:
/// `accent` means "press this" and `recording` means "this is running", and a screen that used the
/// accent for both would be saying the timer is a button. Measured at 4.21:1 against `ground`,
/// which clears the 3:1 that a non-text indicator needs; the word beside it is `ink` at 13.21:1,
/// because 13pt type in `recording` would be under the 4.5:1 it needs.
private struct RecordingStatePill: View {

    let state: RecordingSession.State

    @Environment(\.murmurTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDim = false

    var body: some View {
        let palette = theme.palette

        HStack(spacing: 8) {
            Circle()
                .fill(state == .recording ? palette.recording : palette.inkMuted)
                .frame(width: 9, height: 9)
                // The one looping animation on the screen, and it stops dead under Reduce Motion —
                // not slowed, stopped. A setting that exists for people who are made ill by
                // repeating movement is not satisfied by repeating movement at half speed. The dot
                // is still there, still `recording`-coloured, and the word beside it still says
                // RECORDING, so nothing is lost but the pulse.
                //
                // Gated on the state as well as on the flag. `isDim` stays true once the pulse has
                // started, so a dot that only consulted the flag would freeze at 35% the moment the
                // animation was removed on pause — a permanently half-faded dot under the word
                // PAUSED, which reads as a rendering fault rather than as a state.
                .opacity(state == .recording && isDim ? 0.35 : 1)
                .animation(
                    reduceMotion || state != .recording
                        ? nil
                        : .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                    value: isDim
                )
                .onAppear { if !reduceMotion { isDim = true } }

            Text(label)
                .murmurText(.caption)
                .foregroundStyle(palette.ink)
                .lineLimit(1)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 14)
        .background {
            Capsule().fill(palette.controlWash)
            Capsule().strokeBorder(palette.hairline, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label.capitalized)
    }

    private var label: String {
        switch state {
        case .paused: return "PAUSED"
        case .interrupted: return "WAITING"
        case .finished: return "STOPPED"
        // Should never be read: discarding dismisses this screen in the same turn it changes the
        // state. Spelled out rather than folded into the line below because the compiler will ask
        // again the next time a state is added, and "RECORDING" over a recording that has just been
        // deleted is the one wrong answer that cannot be allowed to happen by default.
        case .discarded: return "DISCARDED"
        case .idle, .recording: return "RECORDING"
        }
    }
}

// MARK: - "HEARING"

/// The transcript so far, in the lower half of the screen that was left empty for it.
///
/// ### What it is, said on the screen rather than in a comment
///
/// This is a **preview**. The transcript that gets kept is made after Stop, from the finished
/// file, and it is the one that is sent and stored. So this panel is allowed to be behind, to have
/// a gap in it, or to stop entirely — and when it does, it says so in a sentence that also says
/// the recording is fine. A blank panel with no explanation is the failure mode to avoid: on a
/// screen whose whole job is answering "is this working?", silence reads as breakage.
///
/// ### Why newest at the bottom
///
/// Older lines sit above, faded, and the newest is at the foot of the column nearest the
/// controls. Text therefore arrives where the eye already is and pushes the rest up, which is how
/// every live-captioning surface behaves; newest-at-top would mean the line a person is reading
/// jumps down the screen every thirty seconds.
///
/// The fade is `ink` at decreasing opacity rather than `inkMuted` — a token would have given two
/// steps, and what this needs is a ramp. It is a recency cue and nothing is *identified* by it:
/// the newest line, the one that has to be readable, is `ink` at full strength (13.21:1), and the
/// faded ones are context a person is finished with.
///
/// ### Cost
///
/// Three `Text` views that change once every thirty seconds, inside a screen that is lit for
/// ninety minutes. No animation, no timer, and no `ScrollView`: a scroll view here would be a
/// gesture target over the lower half of the recording screen, competing with nothing the user
/// wants and capable of leaving the transcript scrolled away from the live end.
private struct LiveTranscriptPanel: View {

    let live: LiveTranscriptionService
    let gutter: CGFloat

    @Environment(\.murmurTheme) private var theme

    /// How many lines back are kept on screen. Three at 30 s a chunk is the last ninety seconds,
    /// which is about as far back as anyone glances — and the cap is what stops a ninety-minute
    /// lecture handing SwiftUI a column of 180 `Text` views to lay out.
    private static let visibleLines = 3

    @ViewBuilder
    var body: some View {
        // Nothing to say: collapse to exactly the spacer that was here before the preview
        // existed, so a build with no model, or a lecture before the first chunk lands, lays out
        // identically to the screen that shipped without this.
        if case .off = live.state {
            Spacer(minLength: 24)
        } else {
            content
                .padding(.horizontal, gutter)
                .padding(.top, 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    private var content: some View {
        let palette = theme.palette
        let lines = live.transcript.recent(Self.visibleLines)

        return VStack(alignment: .leading, spacing: 10) {
            header

            if lines.isEmpty {
                if let note {
                    Text(note)
                        .murmurText(.body)
                        .foregroundStyle(palette.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                // Oldest first, so the array order is the visual order and the newest ends up at
                // the bottom without a `reversed()` anywhere. `enumerated` gives the distance from
                // the newest, which is what the opacity ramp is keyed on.
                ForEach(lines) { line in
                    Text(line.text)
                        .murmurText(.body)
                        .foregroundStyle(palette.ink)
                        .opacity(opacity(forLineAt: line, in: lines))
                        .lineLimit(line.id == lines.last?.id ? 3 : 2)
                        .truncationMode(.head)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // One element, read as one sentence. VoiceOver stepping through three separate
        // partial-transcript paragraphs on a recording screen is noise; what a person wants to
        // know is what was heard, and that it is a preview.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var header: some View {
        let palette = theme.palette

        return HStack(spacing: 8) {
            Circle()
                // The same grammar as the status pill at the top: `recording` means "this is
                // running", `inkMuted` means it is not. Deliberately not `accent` — nothing here
                // is pressable.
                .fill(isRunning ? palette.recording : palette.inkMuted)
                .frame(width: 7, height: 7)

            Text(label)
                .murmurText(.caption)
                .foregroundStyle(palette.inkMuted)
                .lineLimit(1)
        }
    }

    private var isRunning: Bool {
        if case .listening = live.state { return true }
        return false
    }

    private var label: String {
        switch live.state {
        case .listening: return "HEARING"
        case .starting: return "GETTING READY"
        case .resting: return "PAUSED FOR NOW"
        case .unavailable: return "NOT LISTENING"
        case .off: return ""
        }
    }

    /// The sentence shown before any text has arrived, and whenever there will not be any.
    ///
    /// Every branch says what happens to the *recording*, because that is the only question a
    /// person has when a panel on the recording screen stops producing text.
    private var note: String? {
        switch live.state {
        case .starting:
            return "Getting the transcriber ready. The recording is already running."
        case .listening:
            return "Words will appear here about half a minute behind you."
        case .resting(.heat):
            return "Your phone is warm, so this preview has stood down. The recording carries on, and the full transcript is made after you stop."
        case .resting(.memory):
            return "Paused the preview to keep memory free for the recording. The full transcript is made after you stop."
        case .unavailable:
            return "No live preview this time. The recording is fine, and the transcript is made after you stop."
        case .off:
            return nil
        }
    }

    /// Full strength for the newest line, then down the ramp.
    private func opacity(forLineAt line: LiveTranscript.Line, in lines: [LiveTranscript.Line]) -> Double {
        guard let index = lines.firstIndex(where: { $0.id == line.id }) else { return 1 }
        let fromNewest = lines.count - 1 - index
        switch fromNewest {
        case 0: return 1
        case 1: return 0.45
        default: return 0.25
        }
    }

    private var accessibilityLabel: String {
        let heard = live.transcript.recent(Self.visibleLines).map(\.text).joined(separator: " ")
        if heard.isEmpty { return note ?? label }
        return "Heard so far, a preview. \(heard)"
    }
}

// MARK: - The waveform

/// The live input level, as a comb of bars travelling right to left.
///
/// **What was wrong with it, because the fix only makes sense against that.** The bars were drawn
/// straight from the trace with no interpolation of any kind, and the trace gained a bar ten times
/// a second. So the entire waveform jumped one bar-width — about 8 pt — every 100 ms and sat
/// perfectly still in between. On a 60 Hz screen that is five identical frames and then a lurch,
/// which is precisely what "choppy" describes. The old comment here argued that 10 Hz was "smooth
/// enough to read as movement"; on a real device it is not, and it was wrong in a way no simulator
/// makes obvious.
///
/// Three things changed, and they are independent:
///
/// 1. **The travel is continuous.** A `TimelineView` drives the `Canvas` at up to 60 fps, and the
///    whole comb is translated left by a fraction of one slot — the fraction of the way through the
///    current 50 ms window that we are. When the next bar lands, the ring rotates by one index and
///    the phase resets to zero, which lands every bar exactly where it already was. The motion is
///    therefore unbroken across the append rather than paused by it.
/// 2. **The bars settle instead of snapping**, which is `InputLevel`'s asymmetric filter upstream.
/// 3. **The heights mean something**, which is `InputLevel`'s loudness curve upstream.
///
/// **What it costs, which is the constraint this screen is shaped by.** Building the comb is the
/// only part that allocates, and it happens in `body` — so at the *data* rate, 20 times a second,
/// not the frame rate. The per-frame work is a translate, a clip and two `fill`s of already-built
/// paths: no allocation, no view identity, nothing diffed. Against the code it replaces, which
/// built 44 `Path`s and issued 44 `fill`s on each of its 10 redraws a second, that is 120 draw
/// calls a second instead of 440 — cheaper per second at six times the frame rate.
///
/// No `.drawingGroup()`, for the reason it never had one: a `Canvas` already rasterises through a
/// single `GraphicsContext`, and wrapping one adds an offscreen pass per frame.
private struct RecordingWaveform: View {

    /// The service rather than the trace, deliberately.
    ///
    /// `@Observable` records which properties a `body` actually read, and invalidates only the
    /// views that read them. Taking `trace` as a parameter meant `RecordingView.body` did the
    /// reading, so every appended bar rebuilt the whole recording screen — the folder chip, the
    /// disk warning, the three controls — twenty times a second to redraw one `Canvas`. Read here,
    /// the invalidation stops at this view.
    let recorder: AudioRecorderService

    @Environment(\.murmurTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// When the newest bar landed, so the travel can be placed within the current window.
    ///
    /// A wall-clock stamp taken when the trace changes, rather than a free-running clock read at
    /// draw time. The two differ by exactly the thing that matters: `Timer` fires *no earlier* than
    /// its interval and is routinely late under load, so a free-running phase would drift out of
    /// step with the appends and periodically catch up in a jump — reintroducing the stutter this
    /// view exists to remove. Stamped, the phase is re-anchored by every bar and cannot drift.
    @State private var arrived = Date.distantPast

    var body: some View {
        let trace = recorder.waveform
        // False while paused or interrupted — the bars freeze and go monochrome, which is the
        // whole signal that nothing is being captured.
        let isCapturing = recorder.session?.state == .recording

        // Under Reduce Motion the travelling history is replaced by a single level bar. The setting
        // is about movement, and seventy-two bars marching leftwards for ninety minutes is the
        // clearest possible case of it — but the *information* must not go, because a live meter is
        // the only honest proof the microphone is working, and a spinner is not. So the reading
        // stays and the travel goes. Note this branch builds no `TimelineView` at all: under Reduce
        // Motion there is no per-frame work on this screen whatsoever.
        if reduceMotion {
            ReducedLevelMeter(level: trace.newest, isCapturing: isCapturing)
        } else {
            GeometryReader { proxy in
                // Built here, in `body`, so it is rebuilt when the trace changes and *not* when the
                // clock ticks. This is the line that keeps the frame loop allocation-free.
                let comb = Comb(trace: trace, size: proxy.size)

                TimelineView(
                    // Capped at 60 fps rather than left to run at ProMotion's 120. The comb travels
                    // about 100 pt per second, so 60 fps is a 1.7 pt step — already below what an
                    // eye resolves on a 2.8 pt bar — and halving the frame count over ninety
                    // minutes is exactly the kind of saving this screen is shaped around.
                    //
                    // `paused` while not capturing: a frozen waveform needs no frames at all, so a
                    // lecture left paused costs nothing here rather than 60 fps of redrawing the
                    // same picture.
                    .animation(minimumInterval: 1.0 / 60.0, paused: !isCapturing)
                ) { timeline in
                    Canvas(opaque: false, rendersAsynchronously: false) { context, _ in
                        draw(comb, in: &context, phase: phase(at: timeline.date), hot: isCapturing)
                    }
                }
                // The leading bar travels off the left edge and the newest arrives from beyond the
                // right, so both need trimming. `.clipped()` is a clip on the layer — it is set
                // once, not per frame, and unlike `.drawingGroup()` it does not rasterise offscreen.
                .clipped()
            }
            .accessibilityHidden(true)
            // Twenty comparisons a second of seventy-two floats, which is nothing, and it buys the
            // re-anchoring described on `arrived`. It also stops by itself: once the room is quiet
            // the filter snaps to exactly zero, the trace stops changing, and the phase pins at the
            // end of its window rather than sliding a static picture back and forth.
            .onChange(of: trace) { arrived = .now }
        }
    }

    /// How far through the current sample window we are, in 0…1.
    ///
    /// Clamped at both ends. Past 1 means the next bar is late — the waveform waits at the end of
    /// its travel rather than running on into a bar that has not arrived, which would tear a gap in
    /// the right-hand edge.
    private func phase(at now: Date) -> CGFloat {
        let elapsed = now.timeIntervalSince(arrived) / WaveformTrace.sampleInterval
        return CGFloat(min(1, max(0, elapsed)))
    }

    private func draw(_ comb: Comb, in context: inout GraphicsContext, phase: CGFloat, hot: Bool) {
        let palette = theme.palette
        // The whole comb, one path, one fill. `inkMuted` measures 5.77:1 against `ground`, well
        // clear of the 3:1 a non-text element needs.
        let travel = -phase * comb.slot
        context.translateBy(x: travel, y: 0)
        context.fill(comb.bars, with: .color(palette.inkMuted))

        guard hot else { return }
        // The centre third in `recording` (4.21:1 on `ground`), which is the approved design's
        // live band. Drawn as a clip in *screen* space rather than by colouring a range of bar
        // indices, and that is not a refactor — it is the fix for a bug the translation would
        // otherwise have introduced. Coloured by index, the band would travel left with the comb
        // and snap back one slot on every append: a 5 pt flicker at each edge of the band, twenty
        // times a second, which is the same stutter in a smaller place.
        //
        // A bar straddling an edge is now half-coloured, which is if anything better: it gains its
        // colour as it enters the live band instead of taking it all at once.
        context.translateBy(x: -travel, y: 0)
        context.clip(to: comb.liveBand)
        context.translateBy(x: travel, y: 0)
        context.fill(comb.bars, with: .color(palette.recording))
    }
}

/// The bars as geometry, built once per appended sample and translated thereafter.
///
/// A value type holding two finished `Path`s. Everything here is a pure function of the trace and
/// the frame, which is what makes it safe to build in `body` and read from a `Canvas` closure.
private struct Comb {

    let bars: Path
    /// The centre third, in screen coordinates. Precomputed for the same reason as the bars: the
    /// frame loop must not allocate.
    let liveBand: Path
    let slot: CGFloat

    init(trace: WaveformTrace, size: CGSize) {
        let count = trace.barCount

        // Divided by `count - 1`, not `count`, so that the newest bar starts exactly off the right
        // edge and slides fully into view over one sample window. Divided by `count` it would
        // appear already one slot inside the frame, which is a bar popping into existence — the
        // single most visible kind of stutter, and at the end of the comb the eye is drawn to.
        let slot = count > 1 && size.width > 0 ? size.width / CGFloat(count - 1) : 0
        let width = max(2, slot * 0.55)
        let midY = size.height / 2
        // Never zero: a bar of no height is a gap in the waveform, and a row with holes in it reads
        // as a rendering fault rather than as silence. Silence is a dot on the centre line.
        let minHeight = width
        let corner = CGSize(width: width / 2, height: width / 2)

        var bars = Path()
        if slot > 0 {
            for index in 0..<count {
                // The subscript rather than `bars`, which would build an array of seventy-two
                // floats twenty times a second to avoid one modulo. See `WaveformTrace`.
                let height = max(minHeight, CGFloat(trace[index]) * size.height)
                let x = CGFloat(index) * slot + (slot - width) / 2
                bars.addRoundedRect(
                    in: CGRect(x: x, y: midY - height / 2, width: width, height: height),
                    cornerSize: corner
                )
            }
        }

        self.bars = bars
        self.slot = slot
        self.liveBand = Path(
            CGRect(x: size.width * 0.34, y: 0, width: size.width * 0.32, height: size.height)
        )
    }
}

/// What the waveform becomes under Reduce Motion: one bar, no travel.
///
/// Still live — it is the current reading, not a decorative shape — because "is the microphone
/// working?" is the question the waveform exists to answer and turning the answer off would be a
/// worse accessibility outcome than the motion was. A level bar changing length is a data display
/// rather than an animation, and there is no implicit animation attached to it.
private struct ReducedLevelMeter: View {

    let level: Float
    let isCapturing: Bool

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette

        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(palette.controlWash)
                Capsule()
                    .fill(isCapturing ? palette.recording : palette.inkMuted)
                    .frame(width: max(10, proxy.size.width * CGFloat(min(1, max(0, level)))))
            }
        }
        .frame(height: 14)
        .frame(maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}

// MARK: - The three controls

/// Mark and Pause: a circle with a glyph, and a word underneath.
///
/// Labelled rather than glyph-only, unlike the library's record button. That button sits under the
/// user's thumb on a screen full of context; these three sit alone on a dark screen with nothing
/// else to read, and an unlabelled pause icon next to an unlabelled bookmark icon is two guesses at
/// the moment a lecture is running.
private struct SecondaryControl: View {

    let systemImage: String
    let label: String
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette

        Button(action: action) {
            VStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .frame(width: 58, height: 58)
                    .background {
                        Circle().fill(palette.controlWash)
                        Circle().strokeBorder(palette.hairline, lineWidth: 1)
                    }
                    .contentShape(Circle())

                Text(label)
                    .murmurText(.controlLabel)
                    .foregroundStyle(palette.inkMuted)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
        .accessibilityLabel(label)
    }
}

/// Stop: the one thing on this screen that ends the lecture.
///
/// Large, centred, and the only element in `accent` — which is the palette's "press this" colour
/// and is used exactly once per screen. The glyph is `onAccent` at 4.32:1 on `accent`, comfortably
/// past the 3:1 a graphical control needs.
private struct StopControl: View {

    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette

        Button(action: action) {
            VStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(palette.onAccent)
                    .frame(width: 30, height: 30)
                    .frame(width: 84, height: 84)
                    .background(Circle().fill(palette.accent))
                    // The same shadow the record button carries, doing the same job: without it an
                    // accent circle on a dark ground reads as a flat shape rather than a control
                    // sitting above the screen.
                    .shadow(color: palette.shadow, radius: 14, x: 0, y: 10)
                    .contentShape(Circle())

                Text("Stop")
                    .murmurText(.controlLabel)
                    .foregroundStyle(palette.ink)
            }
        }
        .buttonStyle(StopButtonStyle())
        .accessibilityLabel("Stop recording")
    }
}

/// Pressed as a colour rather than as a transparency — the same reason `RecordButtonStyle` exists.
private struct StopButtonStyle: ButtonStyle {

    @Environment(\.murmurTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(alignment: .top) {
                if configuration.isPressed {
                    Circle()
                        .fill(theme.palette.accentPressed)
                        .frame(width: 84, height: 84)
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(theme.palette.onAccent)
                                .frame(width: 30, height: 30)
                        }
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The name field, over a recording that is already running.
///
/// Its own type so `RecordingView.body` stays inside the Swift type checker's budget — the
/// library next door has already been split for exactly that reason — and so the wording lives in
/// one place.
private struct NamePrompt: View {

    @Binding var name: String
    let commit: (String) -> Void
    let dismiss: () -> Void

    @Environment(\.murmurTheme) private var theme

    private var isBlank: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let palette = theme.palette

        VStack(alignment: .leading, spacing: 12) {
            // Says the thing the user most needs to know at this exact moment. Without it, a
            // field appearing where none used to reads as "we are waiting for you", which is the
            // impression the whole design is arranged to avoid.
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    // The dot's colour, because it means the same thing it means up in the pill:
                    // this is running. It used to be `.green`, a colour no theme could reach and
                    // one the palette does not have.
                    .foregroundStyle(palette.recording)
                Text("Already recording")
                    .murmurText(.caption)
                    .foregroundStyle(palette.ink)
            }

            SelectedTextField(text: $name, placeholder: "Name this lecture") {
                guard !isBlank else { return }
                commit(name)
            }
            .frame(height: 24)
            .padding(12)
            .background(palette.groundSunken, in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )

            HStack {
                // "Keep" rather than "Cancel": nothing is cancelled, the suggestion simply
                // stands. A Cancel here would imply it stops the recording.
                Button("Keep suggestion", action: dismiss)
                    .murmurText(.chipInactive)
                    .foregroundStyle(palette.inkMuted)

                Spacer(minLength: 12)

                Button("Done") { commit(name) }
                    .murmurText(.chip)
                    .foregroundStyle(palette.onAccent)
                    .padding(.vertical, 9)
                    .padding(.horizontal, 20)
                    .background(Capsule().fill(palette.accent))
                    // A courtesy, not the check. `CapturePlan.named(_:)` refuses a blank name
                    // through `CaptureUpdate.rename(to:)`, which is the same refusal a rename
                    // from the library goes through — and the one that matters, because a
                    // pre-filled field that starts selected is wiped by a single keystroke.
                    .disabled(isBlank)
                    .opacity(isBlank ? 0.5 : 1)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: theme.metrics.sheetRadius, style: .continuous)
                .fill(palette.groundRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.metrics.sheetRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
        .padding(.horizontal, theme.metrics.gutter)
    }
}

/// The confirmation in front of throwing away a lecture that is still being recorded.
///
/// **Its own modifier, and the reason is the same one that made `DeleteCaptureDialog` one — but
/// pointed at a different hazard.** There it was the type checker's budget. Here it is that the
/// alternative to this dialog is not "a dialog somewhere else", it is a Save button; and a Save
/// button is the design that loses lectures. Stop already means keep, and every failure mode this
/// app has to survive — a flat battery, a jetsam kill, a phone taken out of a hand, a user who
/// simply forgets — resolves to "nobody pressed anything". The only safe default for that is to
/// keep the recording, which means the only way to lose one is a deliberate, confirmed act, and
/// this is it.
///
/// Every word comes from `DiscardRecordingText`, in MurmurKit, where it is tested. The number in
/// the title is the reason: a confirmation that quotes the wrong elapsed time is a confirmation
/// that causes the accident it exists to prevent, and nothing in this target can be tested.
///
/// `confirmationDialog` and not `.alert`, matching the two destructive dialogs in the library. The
/// destructive choice gets the system's own red and its own row; the cancel is the wide, easy,
/// default-position one — which is the correct shape for the one action here that must never
/// happen by accident.
private struct DiscardRecordingDialog: ViewModifier {

    @Binding var isPresented: Bool
    /// Read at presentation time, from the same property the on-screen timer reads, so the dialog
    /// and the digits behind it cannot disagree about how much is about to be lost.
    let elapsed: TimeInterval
    let confirm: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            DiscardRecordingText.title(elapsedSeconds: Int(max(0, elapsed))),
            isPresented: $isPresented,
            titleVisibility: .visible
        ) {
            Button(DiscardRecordingText.confirm, role: .destructive) {
                confirm()
            }
            // `.cancel`, so it is the one a tap outside the sheet and the Escape key both choose.
            // Named for what it does rather than for the dialog it closes — see the token.
            Button(DiscardRecordingText.cancel, role: .cancel) { isPresented = false }
        } message: {
            Text(DiscardRecordingText.message)
        }
    }
}

/// A text field whose contents are selected the moment it appears.
///
/// SwiftUI's `TextField` cannot do this: it places the caret at the end of the text, so a
/// pre-filled suggestion has to be deleted character by character before a different name can be
/// typed. Selected, the same field is one keystroke from "type straight over it" and one tap from
/// "that will do", which is the entire point of pre-filling it.
///
/// Wrapping `UITextField` rather than reaching for the usual trick — observing
/// `UITextField.textDidBeginEditingNotification` and calling `selectAll` on whatever object it
/// carries — because that notification is global: it fires for every text field in the process,
/// including the rename alert and the new-folder field, and would quietly change how those behave
/// for as long as this view happened to be alive.
/// Takes focus and selects itself once, when it reaches a window.
///
/// The timing is the fiddly part and it is worth writing down why it is done this way. The prompt
/// is raised in the same turn as the recording starts, so this field is created while the
/// full-screen cover is still animating in; `becomeFirstResponder` called then — from
/// `makeUIView`, or from `onAppear` — is ignored often enough to matter, and the symptom is a
/// card that looks interactive with no keyboard under it. `didMoveToWindow` is the first moment
/// the field is really in the hierarchy, and the hop after it clears the presentation animation.
///
/// Once, guarded by the flag, because `didMoveToWindow` fires again whenever the view moves — and
/// a field that grabs focus back after the user has dismissed the keyboard is worse than one that
/// never took it.
private final class SelectingTextField: UITextField {
    private var hasTakenFocus = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !hasTakenFocus else { return }
        hasTakenFocus = true

        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            self.becomeFirstResponder()
            // After focus, not before: taking first responder places the caret at the end, so
            // selecting first would be undone by the very call that gives the field focus.
            self.selectAll(nil)
        }
    }
}

private struct SelectedTextField: UIViewRepresentable {

    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void

    /// Read so the field can be drawn in the theme's ink rather than in the system's label colour,
    /// which on this dark ground would be near-black on near-black. A `UITextField` has no access
    /// to `\.murmurTheme`, so the two colours it needs are handed in.
    @Environment(\.murmurTheme) private var theme

    func makeUIView(context: Context) -> SelectingTextField {
        let field = SelectingTextField()
        field.text = text
        field.delegate = context.coordinator
        field.returnKeyType = .done
        field.clearButtonMode = .whileEditing
        field.autocapitalizationType = .sentences
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.borderStyle = .none
        field.addTarget(
            context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged
        )
        apply(placeholder: placeholder, to: field)
        return field
    }

    func updateUIView(_ field: SelectingTextField, context: Context) {
        // Guarded, because writing `text` back unconditionally on every redraw — and this card
        // sits inside a screen that redraws on every tick of the timer — would move the caret to
        // the end after every single keystroke.
        if field.text != text { field.text = text }
        apply(placeholder: placeholder, to: field)
    }

    private func apply(placeholder: String, to field: SelectingTextField) {
        let palette = theme.palette
        field.textColor = UIColor(palette.ink)
        field.tintColor = UIColor(palette.accent)
        field.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: UIColor(palette.inkMuted)]
        )
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        private let text: Binding<String>
        private let onSubmit: () -> Void

        init(text: Binding<String>, onSubmit: @escaping () -> Void) {
            self.text = text
            self.onSubmit = onSubmit
        }

        @objc func changed(_ field: UITextField) {
            text.wrappedValue = field.text ?? ""
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            onSubmit()
            return false
        }
    }
}
