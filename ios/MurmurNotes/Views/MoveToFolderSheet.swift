import SwiftUI
import MurmurKit

/// Where a recording goes, asked as a bottom sheet rather than as a context menu.
///
/// Built to the approved design (Paper file `Murmur-UI`, artboard "Move to folder"). Drawn entirely
/// through `\.murmurTheme`; there is no colour literal in this file.
///
/// ### Why the layout is the way it is
///
/// The folders are one list and "Remove from folder" sits below a rule, on its own. That is not
/// spacing — it is the difference between a choice and the absence of one. Every row above the rule
/// answers "which folder?"; the row below it answers "no folder", which is a different question
/// with a different consequence, and putting it seventh in a list of six would make it look like a
/// seventh folder. The library's cards make the same distinction in colour: `folderNone` is a
/// raised neutral rather than a seventh tint, for exactly this reason.
///
/// ### The absent-versus-null trap
///
/// This sheet hands back a `CaptureUpdate.Filing`, never a `String?`. The moment the answer is an
/// optional id, the third case is gone: `nil` has to mean "unfile", so there is nowhere left to say
/// "the sheet was dismissed without a choice" — and a dismissal that encoded as `folderId: null`
/// would unfile the recording the user decided not to move. `Filing` carries all three the whole
/// way to `CaptureUpdate.encode(to:)`, which writes no `folderId` key at all for `.unchanged`. See
/// `CaptureUpdate`, whose encoder is hand-written for this.
struct MoveToFolderSheet: View {

    /// The recording being filed. Shown under the heading so the sheet cannot be about one lecture
    /// while the user is reading another's name — the same reason the delete dialog is driven by a
    /// single optional rather than by a flag and a separate value.
    let captureTitle: String
    /// Where it is now. Nil when it is unfiled.
    let currentFolderId: String?
    let folders: [Folder]

    /// Called with the user's choice. Never called with `.unchanged` — a dismissal simply does not
    /// call it, which is what keeps "no answer" out of the encoder entirely.
    let onPick: (CaptureUpdate.Filing) -> Void
    /// Make a folder. Closes this sheet and opens the folder manager; see `LibraryView`.
    let onNewFolder: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette

        VStack(spacing: 0) {
            grabHandle
            heading

            ScrollView {
                VStack(spacing: 0) {
                    if folders.isEmpty {
                        emptyState
                    } else {
                        ForEach(folders) { folder in
                            folderRow(folder)
                        }
                    }

                    Rectangle()
                        .fill(palette.hairline)
                        .frame(height: 1)
                        .padding(.vertical, 10)
                        .padding(.horizontal, theme.metrics.gutter)

                    // Only offered when there is something to remove it from. Offering it on an
                    // already-unfiled recording would be a row that sends a `PATCH` changing
                    // nothing — which the server answers 400 to, and which `CaptureUpdate.file(_:)`
                    // would be right to refuse.
                    if currentFolderId != nil {
                        actionRow(
                            title: "Remove from folder",
                            systemImage: "folder.badge.minus"
                        ) {
                            choose(.unfiled)
                        }
                    }

                    // The flag first, the dismissal second. The library acts on this in the
                    // sheet's `onDismiss` — see there for why — so the intent has to be recorded
                    // before the dismissal that triggers reading it.
                    actionRow(title: "New folder…", systemImage: "folder.badge.plus") {
                        onNewFolder()
                        dismiss()
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
        }
        .background(palette.ground)
        // A sheet is presented into its own hosting controller, and without this its background is
        // the system's material — a light grey card under a dark screen.
        .presentationBackground(palette.ground)
        .presentationDetents([.medium, .large])
        // The system indicator is drawn in a fixed system grey that no theme can reach. Ours is
        // above, in `hairline`.
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(theme.metrics.sheetRadius)
    }

    // MARK: - Pieces

    private var grabHandle: some View {
        Capsule()
            .fill(theme.palette.hairline)
            .frame(width: 40, height: 5)
            .padding(.top, 10)
            .padding(.bottom, 18)
            .accessibilityHidden(true)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Move to folder")
                .murmurText(.sheetTitle)
                .foregroundStyle(theme.palette.ink)
                .accessibilityAddTraits(.isHeader)

            Text(captureTitle)
                .murmurText(.captionMuted)
                .foregroundStyle(theme.palette.inkMuted)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, theme.metrics.gutter)
        .padding(.bottom, 18)
    }

    private var emptyState: some View {
        Text("No folders yet. Make one below, then move this recording into it.")
            .murmurText(.body)
            .foregroundStyle(theme.palette.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, theme.metrics.gutter)
            .padding(.vertical, 8)
    }

    /// One folder: its tint swatch, its name, and a tick when it is the one the recording is in.
    ///
    /// The current folder is marked three ways — a tick, a heavier weight, and an accent outline —
    /// and that redundancy is deliberate. `accent` on `ground` measures 3.44:1, which is fine for a
    /// border (a non-text element needs 3:1) and would be nowhere near enough to carry the meaning
    /// on its own. The tick is what a colour-blind user reads; the outline is what everyone else
    /// notices first.
    private func folderRow(_ folder: Folder) -> some View {
        let palette = theme.palette
        let tint = FolderTint.forFolder(id: folder.id)
        let isCurrent = folder.id == currentFolderId

        return Button {
            // Choosing the folder it is already in is not a change. Dismiss and say nothing rather
            // than sending a `PATCH` that moves a recording to where it already is.
            if isCurrent { dismiss() } else { choose(.folder(folder.id)) }
        } label: {
            HStack(spacing: 14) {
                // The six tints measure 7.28:1 (clay) to 8.56:1 (tan) against `ground`, so a
                // swatch is legible at this size. `folderNone` is 1.57:1 and would be invisible —
                // which never arises here, because this list holds folders and `folderNone` means
                // the absence of one.
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.fill(for: tint))
                    .frame(width: 26, height: 26)

                Text(folder.name)
                    .murmurText(isCurrent ? .rowSelected : .row)
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)

                Spacer(minLength: 10)

                Text(Self.countText(folder.captureCount))
                    .murmurText(.microMuted)
                    .foregroundStyle(palette.inkMuted)
                    .lineLimit(1)

                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(palette.accent)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .background {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(palette.controlWash)
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(palette.accent, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, theme.metrics.gutter - 14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(folder.name)
        .accessibilityValue(Self.countText(folder.captureCount))
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }

    /// A row below the rule: an action rather than a folder, so a glyph rather than a swatch.
    private func actionRow(
        title: String, systemImage: String, action: @escaping () -> Void
    ) -> some View {
        let palette = theme.palette

        return Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
                    .frame(width: 26, height: 26)

                Text(title)
                    .murmurText(.row)
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, theme.metrics.gutter - 14)
    }

    // MARK: - Choosing

    /// Dismiss first, then report.
    ///
    /// The order matters on the library's side: the pick triggers a `PATCH` and then one reload, and
    /// a sheet still on screen while its parent's rows change is a presentation fighting an update.
    /// Dismissing first also means the user sees the sheet go the instant they tap, rather than
    /// after a network round trip.
    private func choose(_ filing: CaptureUpdate.Filing) {
        dismiss()
        onPick(filing)
    }

    private static func countText(_ count: Int) -> String {
        count == 1 ? "1 recording" : "\(count) recordings"
    }
}

#Preview("Move to folder") {
    MoveToFolderSheet(
        captureTitle: "Fluid Mechanics — Week 3",
        currentFolderId: "b",
        folders: [
            Folder(id: "a", name: "Physics", captureCount: 12, createdAt: .now, updatedAt: .now),
            Folder(id: "b", name: "Fluid Mechanics", captureCount: 4, createdAt: .now, updatedAt: .now),
            Folder(id: "c", name: "Thermodynamics", captureCount: 1, createdAt: .now, updatedAt: .now),
        ],
        onPick: { _ in },
        onNewFolder: {}
    )
}
