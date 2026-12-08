import MurmurKit
import SwiftUI

/// The left pane in Design D: the wordmark, `All lectures`, `Unfiled`, then every folder with its
/// pastel swatch and count, on the flat `#1C1C1C` sidebar ground.
///
/// Hand-drawn rows rather than a `List(.sidebar)`: D's sidebar is a flat tone with a `#3B3B3B`
/// rounded selection, and the system sidebar's vibrant material and accent-coloured selection
/// cannot be turned into that. Each row is a button, so it is reachable by Tab, read by VoiceOver
/// with its count and selected state, and the arrow keys move between rows.
///
/// Every server string (folder names, the failure sentence) is drawn with `Text(verbatim:)`: a
/// folder is named by a person and must not be read as markdown.
struct FolderSidebar: View {

    /// `All lectures` first, then the server's folders.
    let rows: [SidebarRow]
    let unfiledRow: SidebarRow
    /// Only for its `.loading` and `.failed` cases: the rows arrive already built.
    let state: Load<[Folder]>
    let selection: LibrarySelection
    let onSelect: (LibrarySelection) -> Void
    let onRetry: () -> Void
    /// "Exporting to Drive · 37 of 214" while an export is moving, or nil.
    var exportFooter: String? = nil
    /// Clicking the footer reopens the progress sheet.
    var onExportFooter: () -> Void = {}
    /// The folder context menu's "Drive folder…" and "Export Folder to Google Drive…".
    var onDriveFolder: (String) -> Void = { _ in }
    var onExportFolder: (String) -> Void = { _ in }

    @FocusState private var focusedRow: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            wordmark
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if let all = rows.first { row(all) }
                    row(unfiledRow)

                    Text(verbatim: LibraryStateText.foldersHeading)
                        .pastelText(PastelType.sidebarHeading)
                        .foregroundStyle(LibraryPalette.textQuiet)
                        .padding(.horizontal, 10)
                        .padding(.top, 18)
                        .padding(.bottom, 6)
                        .accessibilityAddTraits(.isHeader)

                    ForEach(rows.dropFirst()) { folder in
                        row(folder).contextMenu { folderMenu(folder) }
                    }
                    folderListState
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            if let exportFooter {
                footer(exportFooter)
            }
            privacyCard
        }
        .frame(width: LibraryMetrics.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(LibraryPalette.sidebar)
    }

    /// 52 above, so the wordmark clears the traffic lights: the titlebar is transparent and the
    /// content runs under it.
    private var wordmark: some View {
        Text(verbatim: "Murmur")
            .pastelText(PastelType.wordmark)
            .foregroundStyle(LibraryPalette.textPrimary)
            .padding(.top, 52)
            .padding(.bottom, 18)
            .padding(.horizontal, 20)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Rows

    /// Every row a keyboard can reach, in the order drawn.
    private var orderedRows: [SidebarRow] {
        guard let all = rows.first else { return [unfiledRow] }
        return [all, unfiledRow] + rows.dropFirst()
    }

    private func row(_ row: SidebarRow) -> some View {
        let isSelected = row.selection == selection
        return SidebarRowButton(
            row: row, isSelected: isSelected, isFocused: focusedRow == row.id
        ) {
            onSelect(row.selection)
        }
        .focusable()
        .focused($focusedRow, equals: row.id)
        .focusEffectDisabled()
        .onKeyPress(.space) { onSelect(row.selection); return .handled }
        .onKeyPress(.return) { onSelect(row.selection); return .handled }
        .onKeyPress(.downArrow) { move(from: row, by: 1) }
        .onKeyPress(.upArrow) { move(from: row, by: -1) }
        .accessibilityLabel(accessibilityLabel(for: row))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// Arrow keys move through the rows and select as they go, the way a sidebar list does.
    private func move(from row: SidebarRow, by step: Int) -> KeyPress.Result {
        let all = orderedRows
        guard let index = all.firstIndex(where: { $0.id == row.id }) else { return .ignored }
        let next = index + step
        guard all.indices.contains(next) else { return .handled }
        focusedRow = all[next].id
        onSelect(all[next].selection)
        return .handled
    }

    private func accessibilityLabel(for row: SidebarRow) -> String {
        guard let count = row.count else { return row.title }
        return "\(row.title), \(LibraryStateText.lectureCount(count))"
    }

    /// The Drive items, on folder rows only.
    @ViewBuilder
    private func folderMenu(_ row: SidebarRow) -> some View {
        if case .folder(let id) = row.selection {
            Button(DriveExportText.driveFolderMenuItem) { onDriveFolder(id) }
            Button(DriveExportText.exportFolderMenuItem) { onExportFolder(id) }
        }
    }

    // MARK: - The folder list's own states

    /// Loading, failed and empty go under the two rows that always work: `All lectures` and
    /// `Unfiled` need no folder list.
    @ViewBuilder
    private var folderListState: some View {
        switch state {
        case .idle, .loading:
            if rows.count <= 1 {
                VStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(LibraryPalette.raised)
                            .frame(height: LibraryMetrics.sidebarRow - 6)
                            .padding(.vertical, 3)
                    }
                }
                .accessibilityHidden(true)
            }
        case .failed(let failure):
            folderListFailure(failure)
        case .loaded(let folders):
            if folders.isEmpty {
                Text(verbatim: LibraryStateText.noFolders)
                    .pastelText(PastelType.statusLine)
                    .foregroundStyle(LibraryPalette.textQuiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.top, 2)
            }
        }
    }

    /// Named, with a way to try again. A Mac in a lecture hall is often offline, so this is a
    /// common path, and the two rows above it still work.
    private func folderListFailure(_ failure: String) -> some View {
        let words = LibraryStateText.failure(
            message: failure, isNotConnected: LibraryModel.isNotConnected(failure))
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: words.kind == .unreachable ? "Folders didn't load. \(words.body)" : words.title)
                .pastelText(PastelType.statusLine)
                .foregroundStyle(LibraryPalette.textQuiet)
                .fixedSize(horizontal: false, vertical: true)
            if words.kind != .notConnected {
                PastelButton(LibraryStateText.retryAction, action: onRetry).pastelButton(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
    }

    // MARK: - Privacy card

    /// What happens to a recording today, in `PrivacyCopy`'s words and no others: the short line
    /// on the card, the whole data flow in its tooltip and to VoiceOver. A description, never a
    /// promise.
    private var privacyCard: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "lock")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LibraryPalette.textTertiary)
                .accessibilityHidden(true)
            Text(verbatim: PrivacyCopy.statusLine(on: .mac))
                .pastelText(PastelType.statusLine)
                .foregroundStyle(LibraryPalette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                .fill(LibraryPalette.raised)
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .help(PrivacyCopy.whereItGoes(on: .mac))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PrivacyCopy.whereItGoes(on: .mac))
    }

    // MARK: - Drive export footer

    /// A button, so it is reachable by keyboard and VoiceOver reads it as something to press.
    private func footer(_ text: String) -> some View {
        Button(action: onExportFooter) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text(verbatim: text)
                    .pastelText(PastelType.statusLine)
                    .foregroundStyle(LibraryPalette.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                    .fill(LibraryPalette.raised)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .accessibilityLabel(text)
        .accessibilityHint(DriveExportText.progressHeading)
    }
}

/// One sidebar row, 34pt tall: an 18pt icon lane, the name, and the count in a fixed 36pt lane so
/// the counts form one right-hand column whatever the name's length.
private struct SidebarRowButton: View {
    let row: SidebarRow
    let isSelected: Bool
    let isFocused: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                marker.frame(width: 18, alignment: .center)

                Text(verbatim: row.title)
                    .pastelText(isSelected ? PastelType.sidebarRowSelected : PastelType.sidebarRow)
                    .foregroundStyle(isSelected ? LibraryPalette.textPrimary : LibraryPalette.textBody)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                // Reserved whether or not there is a count. Wide enough for four digits. Tertiary
                // on the selected row: quiet fails on the `#3B3B3B` selection.
                Text(verbatim: row.count.map { String($0) } ?? "")
                    .pastelText(PastelType.sidebarCount)
                    .foregroundStyle(isSelected ? LibraryPalette.textTertiary : LibraryPalette.textQuiet)
                    .lineLimit(1)
                    .frame(width: 36, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .frame(height: LibraryMetrics.sidebarRow)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(background)
            )
            .overlay {
                // Inside the row, so the ring is not clipped by the scroll view's edge.
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(LibraryPalette.textPrimary, lineWidth: 2)
                    .opacity(isFocused ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(row.title)
    }

    private var background: Color {
        if isSelected { return LibraryPalette.control }
        return isHovering ? LibraryPalette.raised : .clear
    }

    /// A 12pt swatch at radius 3 in the folder's pastel (lilac for Unfiled). `All lectures` is a
    /// view of the library, not a folder, so it takes a glyph instead of a colour.
    @ViewBuilder
    private var marker: some View {
        if let tint = row.tint {
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusSwatch, style: .continuous)
                .fill(LibraryPalette.fill(tint))
                .frame(width: LibraryMetrics.swatch, height: LibraryMetrics.swatch)
        } else {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(isSelected ? LibraryPalette.textPrimary : LibraryPalette.textTertiary)
        }
    }
}
