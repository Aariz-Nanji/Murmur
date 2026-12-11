import SwiftUI
import MurmurKit
import UIKit

/// The screen a lecture is recorded on (D · Pastel Cards, p-3-0 "03 Recording in progress" and
/// "F5 Recording, interrupted by a call").
///
/// The recording is a large card in its folder's pastel (lilac when it is in no folder): title,
/// folder, a 92pt clock, the live level and "Keeps recording when you lock the phone." Marks sit
/// below as pastel tags. The bottom row is Pause, a large white **Mark**, and Stop.
///
/// When the microphone is not capturing — paused, or taken by a call — the card stops being filled
/// and becomes a dashed outline in the same pastel, the level freezes, and the chip at the top
/// stops being red. Filled means "this is happening"; outlined means "not right now", which is the
/// card language the library speaks too.
///
/// Every decision here is still made against one fact: **this view is on screen, lit, for ninety
/// minutes.** That is why the level is a single `Canvas`, why the clock only writes itself when its
/// second changes, and why nothing loops except the live level.
struct RecordingView: View {

    @Bindable var recorder: AudioRecorderService

    let onStop: () -> Void
    /// Put the recording screen away and go back to the library, **without stopping anything**.
    ///
    /// What makes it safe is the other half, in `LibraryView`: while `recorder.isCapturing` the
    /// Record pill is replaced by a way back in, so a minimised lecture is never a lecture with no
    /// route to its own Stop button. That is why this takes a closure rather than reaching for
    /// `@Environment(\.dismiss)`: the parent has to participate.
    let onMinimise: () -> Void

    /// Throw this recording away. Already confirmed by the time this is called — see
    /// `DiscardRecordingDialog`.
    let onDiscard: () -> Void

    /// What this lecture is called, from the `CapturePlan` decided before the microphone opened.
    let title: String
    /// Which folder this recording is going into. Nil when it was started from the library at
    /// large.
    let folderName: String?
    let folderTint: FolderTint
    var folders: [Folder] = []
    var currentFolderId: String? = nil
    var onPickFolder: ((CaptureUpdate.Filing) -> Void)? = nil
    /// Set by the parent when a confirmed discard could not be made safe (its marker could not be
    /// written), so nothing was discarded and the recording carries on.
    var discardFailed: Binding<Bool> = .constant(false)

    /// Whether to ask what this lecture is called — **over the top of a recording that is
    /// already running.** The microphone opened before this screen was drawn; the field can only
    /// change a name, never delay the audio. See `LibraryView.startRecording`.
    @Binding var isNaming: Bool
    @Binding var proposedName: String
    /// Called when the user commits a name. Nothing is called if they never do.
    let onName: (String) -> Void

    @Environment(\.murmurTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var isConfirmingDiscard = false
    @State private var isChoosingFolder = false

    /// The wall-clock moment the recording started, read from the session rather than from a
    /// `Date()` here: this view is created after the microphone opens, and more than once if the
    /// screen is minimised and reopened.
    private var startedAt: Date? { recorder.session?.startedAt }

    private var state: RecordingSession.State { recorder.session?.state ?? .recording }
    private var isLive: Bool { state == .recording }

    var body: some View {
        ZStack {
            FrostedBackdrop()

            VStack(spacing: 0) {
                topRow
                    .padding(.horizontal, PastelMetrics.screenMargin)
                    .padding(.top, 6)

                // **Scrollable, and the Stop button is why.** At the largest Dynamic Type sizes the
                // card and the marks are taller than an iPhone, and a rigid column resolves the
                // overflow by squeezing from the bottom — which would put Stop off the screen on
                // the one screen where Stop must always be reachable. The top row and the controls
                // stay outside the scroll, pinned.
                ScrollView {
                    middle
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)

                controls
                    .padding(.horizontal, PastelMetrics.screenMargin)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
            }
        }
        // The screen must not sleep mid-lecture. Released here and nowhere else: the hold belongs
        // to the *screen*, and discard, Stop and minimise all take the screen away the same way.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .modifier(DiscardRecordingDialog(
            isPresented: $isConfirmingDiscard,
            elapsed: recorder.elapsed,
            confirm: onDiscard
        ))
        .alert("Couldn’t discard", isPresented: discardFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Murmur is still recording. Try again in a moment.")
        }
        .sheet(isPresented: $isChoosingFolder) {
            MoveToFolderSheet(
                captureTitle: "The recording keeps going while you choose.",
                currentFolderId: currentFolderId,
                folders: folders,
                headingTitle: "Record into",
                unfiledHint: "Records without a folder",
                onPick: { filing in
                    onPickFolder?(filing)
                },
                onNewFolder: nil
            )
            .environment(\.murmurTheme, theme)
        }
    }

    private var middle: some View {
        VStack(alignment: .leading, spacing: 0) {
            recordingCard
                .padding(.horizontal, PastelMetrics.screenMargin)
                .padding(.top, 16)

            if isNaming {
                NamePrompt(name: $proposedName) { committed in
                    isNaming = false
                    onName(committed)
                } dismiss: {
                    isNaming = false
                }
                .padding(.top, 16)
            }

            if let warning = diskWarningLine {
                OfflineBar(message: warning, systemImage: "externaldrive.badge.exclamationmark")
                    .padding(.horizontal, PastelMetrics.screenMargin)
                    .padding(.top, 14)
            }

            marks
                .padding(.horizontal, PastelMetrics.titleMargin)
                .padding(.top, 24)
                .padding(.bottom, 12)

            // At accessibility sizes the footer moves into the scroll, so the pinned row under
            // the thumb is only the three controls and the card keeps the room.
            if typeSize.isAccessibilitySize {
                footer
                    .padding(.horizontal, PastelMetrics.titleMargin)
                    .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - The top row

    /// Back to the library on the left; the recording chip and the `⋯` that holds Discard on the
    /// right.
    ///
    /// Discard stays top-*trailing*, diagonally opposite Stop and behind a menu, a destructive row
    /// that says it will ask, and a dialog whose default keeps recording: three deliberate taps,
    /// none on a path to anything else. Never in the bottom row, a thumb-slip from Mark or Stop.
    private var topRow: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: onMinimise) {
                    Image(systemName: "chevron.down").pastelControl()
                }
                .buttonStyle(PressedFill())
                // Says what it does *and* what it does not do.
                .accessibilityLabel("Back to library")
                .accessibilityHint("The recording keeps going. Return from the library to stop it.")

                Spacer(minLength: 8)

                if !typeSize.isAccessibilitySize {
                    RecordingChip(text: chipText, isLive: isLive)
                        .accessibilityLabel(chipText)
                }

                Menu {
                    Button(role: .destructive) { isConfirmingDiscard = true } label: {
                        Label(DiscardRecordingText.menuItem, systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis").pastelControl()
                }
                .accessibilityLabel("More")
                .accessibilityHint("Holds the option to discard this recording")
            }

            if typeSize.isAccessibilitySize {
                RecordingChip(text: chipText, isLive: isLive)
                    .accessibilityLabel(chipText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var chipText: String {
        switch state {
        case .paused: return "Paused"
        case .interrupted: return "Paused by a call"
        case .finished: return "Stopped"
        // Never read: discarding dismisses this screen in the same turn it changes the state.
        case .discarded: return "Discarded"
        case .idle, .recording: return "Recording"
        }
    }

    // MARK: - The card

    /// Filled pastel while capturing; a dashed outline in the same pastel while not.
    private var recordingCard: some View {
        let palette = theme.palette
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let ink = isLive ? palette.inkOnCard : palette.ink
        let quiet = isLive ? palette.mutedInk(on: folderTint) : palette.fill(for: folderTint)

        return VStack(alignment: .leading, spacing: 0) {
            Text(title.isEmpty ? "Lecture" : title)
                .murmurText(.cardTitleWide)
                .foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)

            if onPickFolder != nil {
                Button {
                    isChoosingFolder = true
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // Wraps rather than truncating: at the largest text sizes a folder name
                        // cut to "Organic Che…" is not a name the student can check.
                        Text(folderName ?? "No folder")
                            .murmurText(.cardMeta)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(quiet)
                    .frame(minHeight: 44, alignment: .center)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(folderName.map { "Recording into \($0)" } ?? "Not in a folder")
                .accessibilityHint("Choose a folder for this recording")
            } else {
                Text(folderName ?? "No folder")
                    .murmurText(.cardMeta)
                    .foregroundStyle(quiet)
                    .lineLimit(1)
                    .frame(minHeight: 32, alignment: .center)
                    .accessibilityLabel(folderName.map { "Recording into \($0)" } ?? "Not in a folder")
            }

            Text(Self.timeString(recorder.elapsed))
                .murmurText(.timer)
                .foregroundStyle(ink)
                .lineLimit(1)
                // "1:23:14" in 92pt tabular figures is close to the card's width on a small phone,
                // and a clock must never wrap.
                .minimumScaleFactor(0.5)
                .padding(.top, 14)
                // A clock read character by character is unusable.
                .accessibilityLabel(Self.spokenDuration(recorder.elapsed))
                .accessibilityAddTraits(.updatesFrequently)

            RecordingWaveform(
                recorder: recorder,
                liveColor: palette.inkOnCard,
                frozenColor: palette.fill(for: folderTint),
                restColor: palette.stagePending
            )
            .frame(height: 52)
            .padding(.top, 18)

            Text(cardNote)
                .murmurText(.captionMuted)
                .foregroundStyle(isLive ? quiet : palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
        }
        .padding(.top, 22)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isLive {
                shape.fill(palette.fill(for: folderTint))
            } else {
                shape.fill(palette.ground)
            }
        }
        .overlay {
            if !isLive {
                shape.strokeBorder(
                    palette.fill(for: folderTint),
                    style: StrokeStyle(lineWidth: PastelMetrics.outlineWidth, dash: PastelMetrics.dash)
                )
            }
        }
    }

    /// What the state means, said on the card itself.
    private var cardNote: String {
        switch state {
        case .paused:
            // Said before it happens, not apologised for afterwards: a paused recorder can be shut
            // down by iOS, so the pause does not survive leaving the app.
            return "Paused. Resumes automatically if you leave Murmur or lock the phone."
        case .interrupted:
            return "Something else is using the microphone. Recording starts again by itself when it is free."
        default:
            return "Keeps recording when you lock the phone."
        }
    }

    /// The disk warning, when there is one worth interrupting for.
    private var diskWarningLine: String? {
        switch recorder.diskWarning {
        case .none:
            return nil
        case .low(let seconds):
            return "About \(max(1, seconds / 60)) minutes of space left on this iPhone."
        case .critical(let seconds):
            return seconds < 60
                ? "Storage is full — stop and free up space."
                : "Storage almost full — \(seconds / 60) minutes left."
        }
    }

    // MARK: - Marks

    /// "2 marks" and when it started, then the marks as pastel tags.
    ///
    /// Replaces the haptic as the only feedback a tap on Mark used to give: on a phone flat on a
    /// lecture desk a haptic is not feedback, and a user who cannot see the first mark land taps
    /// three times.
    private var marks: some View {
        let palette = theme.palette
        let bookmarks = recorder.session?.bookmarks ?? []
        let shown = MarkListText.visible(bookmarks)

        let headerLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))

        return VStack(alignment: .leading, spacing: 12) {
            headerLayout {
                Text(bookmarks.isEmpty ? "No marks yet" : "\(bookmarks.count) \(bookmarks.count == 1 ? "mark" : "marks")")
                    .murmurText(.cardTitleGrid)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                }
                if let startedAt {
                    Text("Started " + startedAt.formatted(date: .omitted, time: .shortened))
                        .murmurText(.timerFooter)
                        .foregroundStyle(palette.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if shown.isEmpty {
                Text(MarkListText.empty)
                    .murmurText(.captionMuted)
                    .foregroundStyle(palette.inkQuiet)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                FlowLayout(spacing: 8) {
                    ForEach(shown, id: \.atMs) { mark in
                        MarkTag(
                            time: MarkListText.timestamp(atMs: mark.atMs),
                            word: mark.label.flatMap { $0.isEmpty ? nil : $0 },
                            tint: folderTint
                        )
                    }
                }
            }
        }
        // One element, read as one sentence — includes mark labels and start time so VoiceOver
        // hears everything visible in this section.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(marksAccessibilityLabel(bookmarks: bookmarks, startedAt: startedAt))
    }

    private func marksAccessibilityLabel(bookmarks: [CaptureBookmark], startedAt: Date?) -> String {
        var parts: [String] = []
        if bookmarks.isEmpty {
            parts.append(MarkListText.accessibilityLabel(bookmarks))
        } else {
            let countWord = bookmarks.count == 1 ? "1 mark" : "\(bookmarks.count) marks"
            let described = bookmarks.map { mark -> String in
                let time = MarkListText.timestamp(atMs: mark.atMs)
                if let label = mark.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                    return "\(time), \(label)"
                }
                return time
            }
            parts.append("\(countWord): \(described.joined(separator: ", "))")
        }
        if let startedAt {
            parts.append("Started \(startedAt.formatted(date: .omitted, time: .shortened))")
        }
        return parts.joined(separator: ". ")
    }

    // MARK: - The controls

    /// Pause, **Mark**, Stop.
    ///
    /// Mark is the large one because it is the thing pressed most during a lecture and it is
    /// harmless: an unwanted mark is ignorable. Stop is a 52pt control at the far side, labelled,
    /// so it is deliberate rather than large.
    private var controls: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top, spacing: 0) {
                LabelledControl(
                    systemImage: recorder.isPaused ? "play.fill" : "pause.fill",
                    label: recorder.isPaused ? "Resume" : "Pause",
                    isEnabled: canPause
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

                MarkButton(isEnabled: isLive) {
                    recorder.addBookmark()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
                .frame(maxWidth: .infinity)

                LabelledControl(stopSquare: true, label: "Stop", isEnabled: true, action: onStop)
                    .accessibilityLabel("Stop recording")
                    .frame(maxWidth: .infinity)
            }

            if !typeSize.isAccessibilitySize { footer }
        }
    }

    private var footer: some View {
        Text(footerLine)
            .murmurText(.footnote)
            .foregroundStyle(theme.palette.inkFaint)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Pause is offered while recording, Resume while paused, and neither while the system holds
    /// the microphone — there is nothing for either to act on during an interruption.
    private var canPause: Bool {
        switch state {
        case .recording, .paused: return true
        default: return false
        }
    }

    /// Under the controls: where the audio is, and how much room is left for it.
    private var footerLine: String {
        if state == .interrupted {
            return "Everything up to \(Self.clockString(recorder.elapsed)) is saved on this phone. Mark returns when recording does."
        }
        let space = recorder.recordableSeconds > 0
            ? " About \(Self.spaceString(recorder.recordableSeconds)) of space left."
            : ""
        return "Saved to this phone as it records." + space
    }

    // MARK: - Wording

    /// "23:14" under an hour, "1:23:14" past it — the board's clock, not a stopwatch's.
    private static func timeString(_ interval: TimeInterval) -> String {
        clockString(interval)
    }

    private static func clockString(_ interval: TimeInterval) -> String {
        let total = Int(max(0, interval))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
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
        if seconds > 0 || parts.isEmpty {
            parts.append("\(seconds) second\(seconds == 1 ? "" : "s")")
        }
        return parts.joined(separator: " ") + " recorded"
    }

    /// "3 h 20 min", or "45 min" under an hour. Approximate on purpose: it is free bytes divided
    /// by a constant bitrate.
    private static func spaceString(_ seconds: Int) -> String {
        let minutes = seconds / 60
        guard minutes >= 60 else { return "\(max(1, minutes)) min" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours) h" : "\(hours) h \(remainder) min"
    }
}

// MARK: - The controls

/// Pause and Stop: a 52pt control with a word underneath.
///
/// Labelled rather than glyph-only: these sit alone on a dark screen, and an unlabelled pause icon
/// beside an unlabelled square is two guesses while a lecture is running.
private struct LabelledControl: View {

    var systemImage: String?
    /// Stop draws a 16pt white square rather than a symbol, as on the board.
    var stopSquare = false
    let label: String
    let isEnabled: Bool
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Group {
                    if stopSquare {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(isEnabled ? theme.palette.ink : theme.palette.inkQuiet)
                            .frame(width: 16, height: 16)
                    } else {
                        Image(systemName: systemImage ?? "circle")
                    }
                }
                .pastelControl(isEnabled: isEnabled)

                Text(label)
                    .murmurText(.controlLabel)
                    .foregroundStyle(isEnabled ? theme.palette.ink : theme.palette.inkQuiet)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.top, 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill())
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }
}

/// Mark: an 88pt white rounded square with an ink bookmark, and the word under it.
///
/// While the microphone is not capturing it turns `control` grey with a grey glyph: a mark can only
/// be made while audio is being captured (`RecordingSession.addBookmark` refuses one otherwise),
/// and a white button that did nothing would be a lie.
private struct MarkButton: View {

    let isEnabled: Bool
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette

        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(isEnabled ? palette.inkOnCard : palette.inkQuiet)
                    .frame(width: PastelMetrics.markButtonSize, height: PastelMetrics.markButtonSize)
                    .background(
                        isEnabled ? palette.accent : palette.control,
                        in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                    )

                Text("Mark")
                    .murmurText(.fabLabel)
                    .foregroundStyle(isEnabled ? palette.ink : palette.inkQuiet)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill(dims: true))
        .disabled(!isEnabled)
        .accessibilityLabel("Mark")
        .accessibilityHint(isEnabled
            ? "Marks this moment in the recording"
            : "Available when recording starts again")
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
    /// The bars while capturing: ink on the pastel card.
    let liveColor: Color
    /// The bars once the microphone is not capturing: the pastel, on the outlined card.
    let frozenColor: Color
    /// The reduced meter's empty track.
    let restColor: Color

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
        // False while paused or interrupted — the bars freeze and go monochrome, which is the
        // whole signal that nothing is being captured.
        let isCapturing = recorder.session?.state == .recording

        // Under Reduce Motion the travelling history is replaced by a single level bar updated once
        // a second (DESIGN.md › Motion). Reading `recorder.waveform` only in the else branch keeps
        // this view from invalidating at 20 Hz under Reduce Motion.
        if reduceMotion {
            ReducedLevelMeter(
                recorder: recorder,
                isCapturing: isCapturing,
                color: isCapturing ? liveColor : frozenColor,
                track: restColor
            )
        } else {
            let trace = recorder.waveform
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
        // The whole comb, one path, one fill. Ink on the pastel card while capturing (≥ 6.98:1 on
        // every pastel); the pastel itself on the charcoal outline card once frozen (≥ 6.28:1).
        // No red band: in D the red means only the dot beside "Recording".
        let travel = -phase * comb.slot
        context.translateBy(x: travel, y: 0)
        context.fill(comb.bars, with: .color(hot ? liveColor : frozenColor))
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

/// What the waveform becomes under Reduce Motion: one static bar updated once a second
/// (DESIGN.md › Motion).
///
/// Reads `recorder.waveform.newest` inside a 1 Hz task rather than in `body` so `@Observable`
/// does not invalidate the meter at 20 Hz.
private struct ReducedLevelMeter: View {

    let recorder: AudioRecorderService
    let isCapturing: Bool
    let color: Color
    let track: Color

    @State private var level: Float = 0

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule()
                    .fill(color)
                    .frame(width: max(10, proxy.size.width * CGFloat(min(1, max(0, level)))))
            }
        }
        .frame(height: 14)
        .frame(maxHeight: .infinity)
        .accessibilityHidden(true)
        .task(id: isCapturing) {
            level = recorder.waveform.newest
            guard isCapturing else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                level = recorder.waveform.newest
            }
        }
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
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isBlank: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let palette = theme.palette
        let buttonLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))

        VStack(alignment: .leading, spacing: 12) {
            // Says the thing the user most needs to know at this exact moment. Without it, a
            // field appearing where none used to reads as "we are waiting for you", which is the
            // impression the whole design is arranged to avoid.
            HStack(spacing: 7) {
                // The recording dot, because it means what it means in the chip: this is running.
                RecordingDot()
                Text("Already recording")
                    .murmurText(.caption)
                    .foregroundStyle(palette.ink)
            }

            SelectedTextField(text: $name, placeholder: "Name this lecture") {
                guard !isBlank else { return }
                commit(name)
            }
            .frame(minHeight: 24)
            .padding(14)
            .background(palette.control, in: RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous))

            buttonLayout {
                // "Keep" rather than "Cancel": nothing is cancelled, the suggestion simply
                // stands. A Cancel here would imply it stops the recording.
                Button("Keep suggestion", action: dismiss)
                    .murmurText(.button)
                    .foregroundStyle(palette.inkSecondary)
                    .frame(minHeight: 44)

                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 12)
                }

                Button("Done") { commit(name) }
                    .murmurText(.button)
                    .foregroundStyle(palette.onAccent)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 44)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: PastelMetrics.smallButtonRadius, style: .continuous))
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
            RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
                .fill(palette.groundRaised)
        )
        .padding(.horizontal, PastelMetrics.screenMargin)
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
            // A plain confirmation. What happens to the audio, and when, is the owner's wording.
            Text("You can’t undo this.")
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
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeUIView(context: Context) -> SelectingTextField {
        let field = SelectingTextField()
        field.text = text
        field.delegate = context.coordinator
        field.returnKeyType = .done
        field.clearButtonMode = .whileEditing
        field.autocapitalizationType = .sentences
        field.font = scaledFont
        field.borderStyle = .none
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
        let targetFont = scaledFont
        if field.font != targetFont {
            field.font = targetFont
            field.invalidateIntrinsicContentSize()
        }
        apply(placeholder: placeholder, to: field)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SelectingTextField, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.intrinsicContentSize.width
        let fitted = uiView.sizeThatFits(CGSize(width: max(width, 0), height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(24, ceil(fitted.height)))
    }

    private var scaledFont: UIFont {
        MurmurTextStyle.body.face.uiFont(fixedSize: MurmurTextStyle.body.scaledSize(for: typeSize))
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
