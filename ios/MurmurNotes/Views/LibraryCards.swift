import SwiftUI
import MurmurKit

/// The library's own pieces, on top of the D components in `Design/PastelComponents.swift`.
///
/// Every one of them takes its colours from `\.murmurTheme` and none of them contains a colour.

// MARK: - A recording, as a card

/// A lecture the server has, as a `LectureCard` that opens its notes.
///
/// **Colour is the folder; the card's form is the state** (DESIGN.md › The Folder Owns the Colour
/// Rule). Filled when notes are ready, a dashed outline with the stage bars while it is on its
/// way, a rim and a dark chip when it failed. The treatment is decided once, in `CardTreatment`.
struct CaptureCard: View {

    let capture: CaptureSummary
    let size: LectureCard.Size
    /// What colour this card is, worked out by the screen that owns the folder list — a folder's
    /// colour can be one the user chose, which lives on the `Folder`, not in the capture. See
    /// `MurmurTheme.tint(forFolder:in:)`.
    let tint: FolderTint
    /// The folder this is filed in ("No folder" when unfiled), when the library is not already
    /// showing one folder's worth. Nil in a single-folder view, where it says nothing.
    let folderName: String?
    /// The folder's subject, used for subject-specific progress wording ("Writing science notes…").
    var subject: FolderSubject? = nil
    /// Why the note queue is not moving, when it is not moving for a reason a person can fix.
    let queueNote: String?
    /// Notes arrived or failed since this lecture was last opened.
    var isChanged = false

    /// Called when the lecture screen this card opens appears — however it was opened (tap,
    /// VoiceOver activate, keyboard), which a tap gesture on the card would not all catch.
    var onOpen: () -> Void = {}
    let onRename: () -> Void
    /// Raise the move-to-folder sheet for this recording.
    let onMove: () -> Void
    let onDelete: () -> Void

    var body: some View {
        NavigationLink {
            CaptureDetailView(summary: capture)
                .onAppear { onOpen() }
        } label: {
            LectureCard(
                title: capture.title,
                meta: meta,
                summary: capture.noteSummary,
                tint: tint,
                treatment: CardTreatment.of(capture, queueNote: queueNote, subject: subject),
                size: size,
                isChanged: isChanged,
                metaLineLimit: 1
            )
        }
        .buttonStyle(PressedFill())
        // The board draws no `⋯` on a card, so the three actions live behind a long press — the
        // gesture an iOS user reaches for first — and are named for VoiceOver as actions on the
        // card, so they are never only a gesture away.
        .contextMenu { actions }
        .accessibilityAction(named: "Rename") { onRename() }
        .accessibilityAction(named: "Move to folder") { onMove() }
        .accessibilityAction(named: "Delete") { onDelete() }
    }

    @ViewBuilder
    private var actions: some View {
        Button { onRename() } label: { Label("Rename", systemImage: "pencil") }
        Button { onMove() } label: { Label("Move to folder…", systemImage: "folder") }
        Divider()
        Button(role: .destructive) { onDelete() } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    /// Wide cards carry "Today, 09:00 · 52 min · Physics" on one line; grid cards omit duration
    /// and give the date and folder one line each. Every line truncates rather than wraps (see
    /// `metaLineLimit`), so a long folder name cannot push a card to three lines.
    private var meta: [String] {
        let stamp = CardMetaText.libraryStamp(for: capture.startedAt)
        if size == .wide {
            let footer = CaptureCardText.footer(seconds: capture.durationSeconds, folderName: folderName)
            let lines = [stamp, footer].filter { !$0.isEmpty }
            return [lines.joined(separator: " · ")]
        }
        return [stamp, folderName].compactMap { line in
            guard let line, !line.isEmpty else { return nil }
            return line
        }
    }
}

// MARK: - Controls

extension View {
    /// The D rounded-square control, for a label that has to be a `Menu`'s rather than a
    /// `Button`'s. See `PastelControlLabel`.
    func roundControl() -> some View {
        pastelControl()
    }
}

/// The way back into a recording that has been minimised.
///
/// Takes the Record pill's place, and that substitution is the safety property rather than a
/// layout choice: while a lecture is live there must be exactly one thing in this corner and it
/// must lead to the Stop button. A Record pill here would open a second microphone over the first.
///
/// The same pill shape and position as Record, in the dark chip colour, with the red dot and the
/// word — so it cannot be mistaken for Record, and the red still only means "recording now".
struct ReturnToRecordingButton: View {

    let isPaused: Bool
    let action: () -> Void

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                RecordingDot(isLive: !isPaused, size: 10)
                Text(isPaused ? "Paused" : "Recording")
                    .murmurText(.fabLabel)
                    .foregroundStyle(theme.palette.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.up")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.palette.ink)
            }
            .padding(.leading, 20)
            .padding(.trailing, 22)
            .frame(minHeight: PastelMetrics.fabHeight)
            .background(theme.palette.fab, in: Capsule())
            .overlay(Capsule().strokeBorder(theme.palette.ink.opacity(0.06), lineWidth: 1))
            .shadow(color: theme.palette.shadow, radius: 12, x: 0, y: 8)
            .contentShape(Capsule())
        }
        .buttonStyle(PressedFill())
        .accessibilityLabel(isPaused ? "Paused recording" : "Recording in progress")
        .accessibilityHint("Opens the recording screen")
    }
}
