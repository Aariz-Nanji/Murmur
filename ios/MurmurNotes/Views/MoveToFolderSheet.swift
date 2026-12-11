import SwiftUI
import MurmurKit

/// Where a recording goes: one row per folder, in that folder's pastel.
///
/// Drawn to p-3-0 "L7 Choose a folder": every folder is a row filled in its own colour with ink
/// text, the current one carries a check, "No folder" is outlined in lilac (the colour that means
/// unfiled), and "New folder…" is a `control` row. A sheet rather than a nested menu because a
/// menu can only list names — no colour, no count, no room for "No folder" to sit apart.
///
/// It hands back a `CaptureUpdate.Filing`, never a `String?`: `nil` would mean "unfile", and
/// "the user chose nothing" must not be expressible as that.
struct MoveToFolderSheet: View {

    let captureTitle: String
    let currentFolderId: String?
    let folders: [Folder]
    var headingTitle: String = "Move to folder"
    var unfiledHint: String = "Removes this lecture from its folder"

    let onPick: (CaptureUpdate.Filing) -> Void
    /// Asked for once this sheet has gone; the library opens the folder editor from its
    /// `onDismiss`, because presenting a second sheet while this one animates out is dropped.
    /// Nil hides the "New folder…" row (for example, while recording).
    var onNewFolder: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    var body: some View {
        let palette = theme.palette

        VStack(spacing: 0) {
            SheetGrabHandle()
            heading

            ScrollView {
                VStack(spacing: 8) {
                    if folders.isEmpty {
                        emptyState
                    } else {
                        ForEach(folders) { folder in
                            folderRow(folder)
                        }
                    }

                    if currentFolderId != nil {
                        actionRow(title: "No folder", systemImage: nil, outline: palette.fill(for: .none)) {
                            choose(.unfiled)
                        }
                        .accessibilityLabel("No folder")
                        .accessibilityHint(unfiledHint)
                    }

                    if let onNewFolder {
                        actionRow(title: "New folder…", systemImage: "plus", outline: nil) {
                            onNewFolder()
                            dismiss()
                        }
                    }
                }
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
        }
        .background(palette.groundRaised)
        .presentationBackground(palette.groundRaised)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(theme.metrics.sheetRadius)
    }

    // MARK: - Pieces

    private var heading: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(headingTitle)
                    .murmurText(.sheetTitle)
                    .foregroundStyle(theme.palette.ink)
                    .accessibilityAddTraits(.isHeader)

                Text(captureTitle)
                    .murmurText(.captionMuted)
                    .foregroundStyle(theme.palette.inkQuiet)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            DonePill { dismiss() }
        }
        .padding(.horizontal, theme.metrics.gutter)
        .padding(.bottom, 18)
    }

    private var emptyState: some View {
        // Neutral: the list can be empty while the lecture is in a folder (the list has not loaded),
        // so this says nothing about where it is filed. It points at "New folder…" only when that
        // row is offered; while recording it is hidden.
        Text(onNewFolder == nil
             ? "No folders to show."
             : "No folders to show. You can make one below.")
            .murmurText(.body)
            .foregroundStyle(theme.palette.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, theme.metrics.gutter)
            .padding(.vertical, 8)
    }

    private func folderRow(_ folder: Folder) -> some View {
        let palette = theme.palette
        // `displayTint`, not the derivation: this row has to be the colour the recording's card
        // will turn, and for a folder the user has coloured those are two different answers.
        let tint = folder.displayTint
        let isCurrent = folder.id == currentFolderId

        return Button {
            // Choosing the folder it is already in changes nothing, so it only closes the sheet —
            // a request that "moves" it to where it is would still publish a reload.
            if isCurrent { dismiss() } else { choose(.folder(folder.id)) }
        } label: {
            HStack(spacing: 12) {
                Text(folder.name)
                    .murmurText(isCurrent ? .rowSelected : .row)
                    .foregroundStyle(palette.inkOnCard)
                    .lineLimit(1)

                Spacer(minLength: 10)

                Text(Self.countText(folder.captureCount))
                    .murmurText(.cardMeta)
                    .foregroundStyle(palette.mutedInk(on: tint))
                    .lineLimit(1)

                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(palette.inkOnCard)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(
                palette.fill(for: tint),
                in: RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill(dims: true))
        .padding(.horizontal, theme.metrics.gutter)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(folder.name)
        .accessibilityValue(Self.countText(folder.captureCount))
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }

    /// "No folder" (outlined in lilac) and "New folder…" (a `control` row).
    private func actionRow(
        title: String, systemImage: String?, outline: Color?, action: @escaping () -> Void
    ) -> some View {
        let palette = theme.palette
        let shape = RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)

        return Button(action: action) {
            HStack(spacing: 12) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.ink)
                }
                Text(title)
                    .murmurText(.row)
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background {
                if let outline {
                    shape.fill(palette.groundRaised)
                    shape.strokeBorder(outline, lineWidth: PastelMetrics.rimWidth)
                } else {
                    shape.fill(palette.control)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedFill())
        .padding(.horizontal, theme.metrics.gutter)
    }

    // MARK: - Acting

    /// Close first, then report — the library's reload is driven by the pick, and the sheet should
    /// already be on its way out when the rows change behind it.
    private func choose(_ filing: CaptureUpdate.Filing) {
        dismiss()
        onPick(filing)
    }

    private static func countText(_ count: Int) -> String {
        count == 1 ? "1 lecture" : "\(count) lectures"
    }
}
