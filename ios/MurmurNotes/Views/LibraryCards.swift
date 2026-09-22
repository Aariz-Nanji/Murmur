import SwiftUI
import MurmurKit

/// The pieces the library is drawn from.
///
/// Every one of them takes its colours from `\.murmurTheme` and none of them contains a colour.
/// That is not a style rule — it is the whole of what makes a user-supplied theme a small feature
/// later rather than a rewrite, and one `Color.orange` written in here is a colour no theme can
/// reach. See `MurmurPalette`.

// MARK: - A recording, as a card

/// How much room a capture's card gets.
///
/// **Size encodes recency; colour encodes which folder.** Two signals, one meaning each, and they
/// are deliberately independent: the newest recording is large whatever folder it is in, and a
/// Physics lecture is sage whether it is large or small. Collapsing them — making the big card a
/// special colour, say — would leave the user with one signal carrying two meanings and no way to
/// read either.
enum CaptureCardSize {
    /// The newest recording: full width, with room for the failure sentence and a status pill.
    case full
    /// Everything else: half width, in a two-column grid.
    case grid
}

/// A recording's card.
///
/// It used to be generic over a filing *menu*, which the library built and handed down. Filing is a
/// bottom sheet now — see `MoveToFolderSheet` — so what the card needs is a way to ask for it, and
/// a closure is the whole of that. Dropping the generic parameter takes a type parameter out of
/// every call site in a scrolling grid and loses nothing: the wording still lives in one place, it
/// is just the sheet's rather than the menu's.
struct CaptureCard: View {

    let capture: CaptureSummary
    let size: CaptureCardSize
    /// What colour this card is, worked out by the screen that owns the folder list.
    ///
    /// Passed in rather than derived here, and that is a change of ownership rather than a
    /// convenience: a folder's colour can now be one the user *chose*, which lives on the `Folder`
    /// and not in the capture's id — so the answer needs the folder list, and a card has no
    /// business holding one. See `MurmurTheme.tint(forFolder:in:)`.
    let tint: FolderTint
    /// Which folder this is filed in, when the library is not already showing one folder's worth.
    /// Nil both for an unfiled recording and for a single-folder view, where repeating the name on
    /// every card says nothing.
    let folderName: String?
    /// Why the note queue is not moving, when it is not moving for a reason a person can fix.
    let queueNote: String?

    let onRename: () -> Void
    /// Raise the move-to-folder sheet for this recording.
    let onMove: () -> Void
    let onDelete: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        ZStack(alignment: .topTrailing) {
            NavigationLink {
                CaptureDetailView(summary: capture)
            } label: {
                body(tint: tint)
            }
            .buttonStyle(.plain)

            CardOverflowMenu(tint: tint) { actions }
        }
        // Long press reaches the same three actions. Both affordances, because the `⋯` is
        // discoverable and the long press is the one a user who knows iOS reaches for first.
        .contextMenu { actions }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var actions: some View {
        Button { onRename() } label: { Label("Rename", systemImage: "pencil") }
        // A button that opens a sheet, rather than a nested `Menu` of folders. The submenu could
        // only ever be a list of names — no tint swatch, no count, no room for "Remove from
        // folder" to sit apart from the folders — which is most of what the approved design of
        // this interaction is.
        Button { onMove() } label: { Label("Move to folder…", systemImage: "folder") }
        Divider()
        Button(role: .destructive) { onDelete() } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func body(tint: FolderTint) -> some View {
        let palette = theme.palette

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Text(stamp)
                    .murmurText(size == .full ? .caption : .micro)
                    .foregroundStyle(palette.mutedInk(on: tint))
                Spacer(minLength: 8)
                // The room the overflow menu occupies. Drawn as nothing and reserved here so the
                // date cannot run underneath the button that is laid over it — the menu is an
                // overlay (it has to be, or its taps would go to the NavigationLink), and an
                // overlay takes no space unless the layout gives it some.
                Color.clear.frame(width: 30, height: 18)
            }

            Text(capture.title)
                .murmurText(size == .full ? .cardTitle : .gridTitle)
                .foregroundStyle(palette.ink(on: tint))
                .lineLimit(size == .full ? 3 : 4)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, size == .full ? 20 : 14)

            // The design has a transcript snippet here. The server does not send one — a
            // `CaptureSummary` has no excerpt field and adding one is a backend change — so the
            // slot carries the only sentence the server *does* send about a capture: why its notes
            // failed. Present on almost nothing, which is right for a line this prominent.
            if size == .full, let failure = capture.noteFailure, !failure.isEmpty {
                Text(failure)
                    .murmurText(.body)
                    .foregroundStyle(palette.mutedInk(on: tint))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }

            if size == .grid { Spacer(minLength: 12) }

            footer(tint: tint)
                .padding(.top, size == .full ? 18 : 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: size == .grid ? 168 : 0, alignment: .top)
        .padding(size == .full ? 18 : 16)
        .background(palette.fill(for: tint), in: RoundedRectangle(
            cornerRadius: theme.metrics.cardRadius, style: .continuous
        ))
    }

    /// The pill and the "52 min · Physics" line, side by side when they fit and stacked when they
    /// do not.
    ///
    /// `ViewThatFits` rather than a size class or a hardcoded breakpoint, because the thing that
    /// makes them not fit is Dynamic Type rather than the device: at `accessibility3` the pill
    /// alone is wider than a grid column, and the horizontal arrangement would truncate the
    /// duration to "5…" rather than wrap.
    @ViewBuilder
    private func footer(tint: FolderTint) -> some View {
        let badge = CaptureBadge.of(capture, queueNote: queueNote)
        let line = CaptureCardText.footer(
            seconds: capture.durationSeconds, folderName: folderName
        )

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                if let badge { StatusPill(badge: badge, tint: tint, size: size) }
                Text(line)
                    .murmurText(size == .full ? .captionMuted : .microMuted)
                    .foregroundStyle(theme.palette.mutedInk(on: tint))
                    .lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 8) {
                if let badge { StatusPill(badge: badge, tint: tint, size: size) }
                Text(line)
                    .murmurText(size == .full ? .captionMuted : .microMuted)
                    .foregroundStyle(theme.palette.mutedInk(on: tint))
            }
        }
    }

    private var stamp: String {
        CaptureCardText.stamp(
            for: capture.startedAt,
            now: Date(),
            style: size == .full ? .full : .compact
        )
    }
}

/// The `⋯` in a card's corner — rename, move, delete.
///
/// An overlay rather than a button inside the card's own layout, because the card is a
/// `NavigationLink` and a button nested inside a link's label does not get the tap: the link takes
/// it and pushes the detail screen. Laid over the top, it is above the link in the z-order and
/// wins.
private struct CardOverflowMenu<Actions: View>: View {

    let tint: FolderTint
    @ViewBuilder let actions: () -> Actions

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Menu {
            actions()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.palette.mutedInk(on: tint))
                // A glyph is about 14pt across and a 14pt target is unhittable. The frame is the
                // tap area; `contentShape` is what makes the empty part of it count, since a
                // `Menu`'s label is hit-tested against its drawn content otherwise.
                .frame(width: 44, height: 38)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More actions")
    }
}

/// "Notes ready", "Making notes…", or why something needs a person.
struct StatusPill: View {

    let badge: CaptureBadge
    let tint: FolderTint
    let size: CaptureCardSize

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette

        HStack(spacing: 6) {
            mark
            Text(badge.label)
                .murmurText(size == .full ? .caption : .micro)
                .lineLimit(1)
        }
        // Full ink, not muted. The pill is the one thing on a card that has to be read rather than
        // scanned, and it sits on a wash that was chosen to keep it at 6.8:1 or better on every
        // one of the seven fills — see `MurmurPalette.pillFill(on:)`.
        .foregroundStyle(palette.ink(on: tint))
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(palette.pillFill(on: tint), in: Capsule())
    }

    @ViewBuilder
    private var mark: some View {
        switch badge.mark {
        case .done:
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
        case .working:
            WorkingMark()
        case .attention:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
        case .plain:
            EmptyView()
        }
    }
}

/// The spinner beside "Making notes…".
///
/// Honours `accessibilityReduceMotion`, and does it by not animating rather than by animating
/// slower. The setting is there for people for whom looping motion is a symptom trigger, and a
/// slow loop is still a loop — so the reduced form is a static ring, which says the same thing
/// ("this is in progress") without moving at all.
private struct WorkingMark: View {

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        Group {
            if reduceMotion {
                Image(systemName: "circle.dotted").font(.system(size: 11, weight: .semibold))
            } else {
                Circle()
                    .trim(from: 0, to: 0.72)
                    .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    .frame(width: 12, height: 12)
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .animation(
                        .linear(duration: 1.1).repeatForever(autoreverses: false), value: spinning
                    )
                    .onAppear { spinning = true }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - The folder chips

/// One filter in the row under the title.
///
/// Active is a filled accent capsule; inactive is an outline. The dot beside the label is the
/// folder's tint, which is what ties a chip to the cards it filters for — and it is drawn only
/// beside an actual folder. All and Unfiled get no dot, so they read as views of the library
/// rather than as two more folders, and `folderNone` (1.57:1 on the ground, invisible at 8pt)
/// never has to be drawn as one.
struct FolderChip: View {

    let title: String
    let tint: FolderTint?
    let isActive: Bool
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette

        Button(action: action) {
            HStack(spacing: 8) {
                if let tint, tint != .none {
                    Circle()
                        .fill(isActive ? palette.onAccent : palette.dot(for: tint))
                        .frame(width: 8, height: 8)
                }
                Text(title)
                    // Semibold when filled. `onAccent` on `accent` measures 4.32:1 — clear of AA
                    // for large text, a shade under the 4.5:1 body threshold — so nothing small
                    // and thin is ever set on the accent. The weight is the fix, and it is why
                    // this is two styles rather than one with a `.fontWeight` on top.
                    .murmurText(isActive ? .chip : .chipInactive)
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? palette.onAccent : palette.ink)
            .padding(.vertical, 11)
            .padding(.horizontal, isActive ? 22 : 20)
            .background {
                if isActive {
                    Capsule().fill(palette.accent)
                } else {
                    Capsule().strokeBorder(palette.hairline, lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - A recording that has not reached the server

/// One of the outbox's recordings, drawn as a card so it sits in the same language as the rest.
///
/// Deliberately not navigable: a waiting capture has no server id, so a detail screen for one
/// would fetch a capture that does not exist and render an error. It is also deliberately not
/// tinted — it is on this phone and in no folder by definition, so it takes the raised ground and
/// says what it is waiting for.
struct WaitingCard: View {

    let item: QueuedCapture
    let onDiscard: () -> Void

    @Environment(\.murmurTheme) private var theme

    /// The glyph, which is the one thing about the status line that is not copy.
    ///
    /// Three rather than two now: an upward arrow for something on its way, a waveform with a
    /// mark for a recording that has not been turned into text, and the retry glyph for an upload
    /// that gave up. A recording awaiting a transcript with an upload arrow on it would be a
    /// picture of the wrong step.
    private var symbol: String {
        if item.needsTranscription { return "waveform.badge.exclamationmark" }
        return item.isParked ? "exclamationmark.arrow.triangle.2.circlepath" : "arrow.up.circle"
    }

    var body: some View {
        let palette = theme.palette

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Text(CaptureCardText.stamp(
                    for: item.payload.startedAt, now: Date(), style: .compact
                ))
                .murmurText(.micro)
                .foregroundStyle(palette.inkMuted)
                Spacer(minLength: 8)
                Color.clear.frame(width: 30, height: 18)
            }

            Text(item.payload.title)
                .murmurText(.gridTitle)
                .foregroundStyle(palette.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)

            // Both the words and whether they are urgent come from one function in MurmurKit, so
            // a card cannot say "Waiting to upload" in a calm grey over a recording that has not
            // been transcribed and is not going anywhere. There used to be two independent
            // ternaries here on the same condition; there is now one value with both halves in
            // it. See `WaitingSectionText.status`.
            let status = WaitingSectionText.status(for: item)

            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12))
                Text(status.label)
                    .murmurText(.microMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // `attention` for the cases that are asking for something, `inkMuted` otherwise.
            // Both are palette roles rather than `.orange` and `.secondary`, which is what the
            // rows used to say and is exactly the kind of literal a theme cannot reach.
            .foregroundStyle(status.needsAttention ? palette.attention : palette.inkMuted)
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(palette.groundRaised, in: RoundedRectangle(
            cornerRadius: theme.metrics.cardRadius, style: .continuous
        ))
        .overlay(alignment: .topTrailing) {
            Menu {
                Button(role: .destructive) { onDiscard() } label: {
                    Label("Discard", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
                    .frame(width: 44, height: 38)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More actions")
        }
        .contextMenu {
            Button(role: .destructive) { onDiscard() } label: {
                Label("Discard", systemImage: "trash")
            }
        }
    }
}

// MARK: - Controls

extension View {
    /// The round, translucent control that sits on the ground — the library's overflow.
    ///
    /// A modifier rather than a wrapper view because the two things that need it are a `Button`
    /// and a `Menu`, and a wrapper would have to take an action closure that a `Menu` does not
    /// have. Applied to the *label*, it works for either.
    func roundControl() -> some View {
        modifier(RoundControl())
    }
}

private struct RoundControl: ViewModifier {

    @Environment(\.murmurTheme) private var theme

    func body(content: Content) -> some View {
        content
            .foregroundStyle(theme.palette.ink)
            .frame(width: 46, height: 46)
            .background {
                Circle().fill(theme.palette.controlWash)
                Circle().strokeBorder(theme.palette.hairline, lineWidth: 1)
            }
            .contentShape(Circle())
    }
}

/// The record button.
///
/// A circle with a microphone and no words, which is what the design asks for — and the wording
/// the old full-width button carried ("Record into Physics") is not lost, it moves into the
/// accessibility label. Sighted users get the same information from the chip row, where the folder
/// being recorded into is the one that is filled in accent.
struct RecordButton: View {

    let title: String
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette
        let diameter = theme.metrics.recordButton

        Button(action: action) {
            Image(systemName: "mic.fill")
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(palette.onAccent)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(palette.accent))
                // The one shadow in the design, and it is doing a job rather than decorating: the
                // button floats over scrolling cards, and without it the accent circle reads as a
                // card that happens to be round.
                .shadow(color: palette.shadow, radius: 14, x: 0, y: 10)
        }
        .buttonStyle(RecordButtonStyle())
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
        .accessibilityLabel(title)
    }
}

/// The way back into a recording that has been minimised.
///
/// Takes the record button's place, and that substitution is the safety property rather than a
/// layout choice: while a lecture is live there must be exactly one thing in this corner and it
/// must lead to the Stop button. A record button here would open a second microphone over the top
/// of the first.
///
/// Wider than the circle it replaces, with words in it, because it is not the button the user
/// expects to find — a silent swap of one circle for another would be read as "record" and tapped
/// as "record". `recording` for the dot and `ink` for the words: `recording` measures 4.21:1 on
/// `ground`, past the 3:1 an indicator needs and short of the 4.5:1 the label would need.
struct ReturnToRecordingButton: View {

    let isPaused: Bool
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDim = false

    var body: some View {
        let palette = theme.palette

        Button(action: action) {
            HStack(spacing: 9) {
                Circle()
                    .fill(isPaused ? palette.inkMuted : palette.recording)
                    .frame(width: 9, height: 9)
                    // Stops dead under Reduce Motion, like the pill on the recording screen. The
                    // dot and the words both remain. Gated on `isPaused` too, so the dot does not
                    // freeze half-faded when the animation is withdrawn — see `RecordingStatePill`.
                    .opacity(!isPaused && isDim ? 0.35 : 1)
                    .animation(
                        reduceMotion || isPaused
                            ? nil
                            : .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                        value: isDim
                    )
                    .onAppear { if !reduceMotion { isDim = true } }

                Text(isPaused ? "Paused" : "Recording")
                    .murmurText(.chip)
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 20)
            .background {
                Capsule().fill(palette.groundRaised)
                Capsule().strokeBorder(palette.hairline, lineWidth: 1)
            }
            .shadow(color: palette.shadow, radius: 14, x: 0, y: 10)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPaused ? "Paused recording" : "Recording in progress")
        .accessibilityHint("Opens the recording screen")
    }
}

/// Pressed state through the palette rather than through the default button styling.
///
/// `.buttonStyle(.plain)` gives a fade to 30% opacity on press, which on an accent circle over a
/// dark ground makes the button look like it is disappearing. `accentPressed` is a token the
/// design provides precisely so that "pressed" is a colour rather than a transparency.
private struct RecordButtonStyle: ButtonStyle {

    @Environment(\.murmurTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if configuration.isPressed {
                    Circle().fill(theme.palette.accentPressed)
                        .overlay {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 25, weight: .medium))
                                .foregroundStyle(theme.palette.onAccent)
                        }
                }
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
