import MurmurKit
import SwiftUI

/// The left pane in Design D: the wordmark, `All lectures`, `Unfiled`, then every folder with its
/// pastel swatch and count, on the flat `#1C1C1C` sidebar ground, and the status card at its foot.
///
/// Hand-drawn rows rather than a `List(.sidebar)`: D's sidebar is a flat tone with a `#3B3B3B`
/// rounded selection, and the system sidebar's vibrant material and accent-coloured selection
/// cannot be turned into that. Each row is a button, so it is reachable by Tab, read by VoiceOver
/// with its count and selected state, and the arrow keys move between rows.
///
/// Measures are the boards': 232 wide, 12 of inset with 8 more inside a row (text starts at 20),
/// rows 34 tall and 4 apart, 22 between the groups, a 28pt count lane.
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
    /// What is wrong with the connection, or nil when the library is reachable. The status card
    /// says it in a word.
    var connection: LibraryStateText.Failure.Kind? = nil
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
    @FocusState private var isExportFooterFocused: Bool

    /// 13/18 semibold and 12/17: the rimmed card that stands in for a folder list that did not
    /// load. 13/19 for the line under an empty list.
    private static let cardTitle = PastelTextStyle(13, 18, weight: 600)
    private static let cardBody = PastelTextStyle(12, 17)
    private static let emptyLine = PastelTextStyle(13, 19)
    private static let statusDetail = PastelTextStyle(12, 16)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            wordmark
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if let all = rows.first { row(all) }
                    row(unfiledRow)

                    Text(verbatim: LibraryStateText.foldersHeading)
                        .pastelText(PastelType.sidebarHeading)
                        .foregroundStyle(LibraryPalette.textQuiet)
                        .padding(.horizontal, LibraryMetrics.sidebarRowInset)
                        .padding(.top, 18)
                        .padding(.bottom, 6)
                        .accessibilityAddTraits(.isHeader)

                    ForEach(rows.dropFirst()) { folder in
                        row(folder).contextMenu { folderMenu(folder) }
                    }
                    folderListState
                }
                .padding(.horizontal, LibraryMetrics.sidebarInset)
                .padding(.bottom, 12)
            }
            if let exportFooter {
                footer(exportFooter)
            }
            statusCard
        }
        .frame(width: LibraryMetrics.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(LibraryPalette.sidebar)
    }

    /// 54 above, so the wordmark clears the traffic lights: the titlebar is transparent and the
    /// content runs under it.
    private var wordmark: some View {
        Text(verbatim: "Murmur")
            .pastelText(PastelType.wordmark)
            .foregroundStyle(LibraryPalette.textPrimary)
            .padding(.top, 54)
            .padding(.bottom, 22)
            .padding(.horizontal, LibraryMetrics.sidebarInset + LibraryMetrics.sidebarRowInset)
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
                VStack(spacing: 4) {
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
                    .pastelText(Self.emptyLine)
                    .foregroundStyle(LibraryPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, LibraryMetrics.sidebarRowInset)
            }
        }
    }

    /// Named, with a way to try again, on a `#2F2F2F` card with the neutral rim. A Mac in a
    /// lecture hall is often offline, so this is a common path, and the two rows above it still
    /// work.
    private func folderListFailure(_ failure: String) -> some View {
        let words = LibraryStateText.foldersFailure(
            message: failure, isNotConnected: LibraryModel.isNotConnected(failure))
        return VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: words.title)
                .pastelText(Self.cardTitle)
                .foregroundStyle(LibraryPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: words.body)
                .pastelText(Self.cardBody)
                .foregroundStyle(LibraryPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if words.showsRetry {
                PastelButton(LibraryStateText.retryShort, action: onRetry).pastelButton(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                .fill(LibraryPalette.raised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                .strokeBorder(LibraryPalette.neutralRim, lineWidth: LibraryMetrics.outlineWidth)
        )
        .padding(.top, 2)
    }

    // MARK: - Status card

    /// "Ready" over what happens to a recording today, in `PrivacyCopy`'s words and no others, or
    /// what is wrong with the connection over where classes wait meanwhile. The whole data flow
    /// is in the tooltip and read to VoiceOver. A description, never a promise.
    private var statusCard: some View {
        let status = LibraryStateText.sidebarStatus(
            connection, privacyLine: PrivacyCopy.statusLine(on: .mac))
        return HStack(alignment: .center, spacing: 10) {
            Group {
                if status.isReady {
                    Circle().fill(LibraryPalette.fill(.sage))
                } else {
                    // Hollow and white, not a warning hue: the word beside it says what is wrong.
                    Circle().strokeBorder(LibraryPalette.textPrimary, lineWidth: 1.5)
                }
            }
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: status.title)
                    .pastelText(PastelType.sidebarHeading)
                    .foregroundStyle(status.isReady ? LibraryPalette.textSecondary : LibraryPalette.textPrimary)
                    .lineLimit(1)
                Text(verbatim: status.detail)
                    .pastelText(Self.statusDetail)
                    .foregroundStyle(LibraryPalette.textQuiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, status.isReady ? LibraryMetrics.sidebarRowInset : 10)
        .padding(.vertical, status.isReady ? 6 : 10)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                .fill(status.isReady ? .clear : LibraryPalette.raised)
        )
        .padding(.horizontal, LibraryMetrics.sidebarInset)
        .padding(.bottom, 16)
        .help(PrivacyCopy.whereItGoes(on: .mac))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(status.title). \(status.detail) \(PrivacyCopy.whereItGoes(on: .mac))")
    }

    // MARK: - Drive export footer

    /// A button, so it is reachable by keyboard and VoiceOver reads it as something to press.
    /// Stacked over the status card while an export runs.
    private func footer(_ text: String) -> some View {
        Button(action: onExportFooter) {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LibraryPalette.textPrimary)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: text)
                        .pastelText(PastelType.sidebarHeading)
                        .foregroundStyle(LibraryPalette.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(verbatim: "Click to show progress")
                        .pastelText(Self.statusDetail)
                        .foregroundStyle(LibraryPalette.textQuiet)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                    .fill(LibraryPalette.raised)
            )
            .overlay {
                RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                    .strokeBorder(LibraryPalette.textPrimary, lineWidth: 2)
                    .opacity(isExportFooterFocused ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($isExportFooterFocused)
        .focusEffectDisabled()
        .onKeyPress(.space) { onExportFooter(); return .handled }
        .onKeyPress(.return) { onExportFooter(); return .handled }
        .padding(.horizontal, LibraryMetrics.sidebarInset)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .accessibilityLabel(text)
        .accessibilityHint(DriveExportText.progressHeading)
    }
}

/// One sidebar row, 34pt tall: an 18pt icon lane, the name, and the count in a fixed 28pt lane so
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

                // Reserved whether or not there is a count. Tertiary on the selected row: quiet
                // fails on the `#3B3B3B` selection.
                Text(verbatim: row.count.map { String($0) } ?? "")
                    .pastelText(PastelType.sidebarCount)
                    .foregroundStyle(isSelected ? LibraryPalette.textTertiary : LibraryPalette.textQuiet)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: LibraryMetrics.sidebarCountLane, alignment: .trailing)
            }
            .padding(.horizontal, LibraryMetrics.sidebarRowInset)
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

    /// A 12pt swatch at radius 4 in the folder's pastel (lilac for Unfiled). `All lectures` is a
    /// view of the library, not a folder, so it takes the masonry glyph instead of a colour.
    @ViewBuilder
    private var marker: some View {
        if let tint = row.tint {
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusSwatch, style: .continuous)
                .fill(LibraryPalette.fill(tint))
                .frame(width: LibraryMetrics.swatch, height: LibraryMetrics.swatch)
        } else {
            MasonryGlyph()
                .stroke(LibraryPalette.textPrimary, lineWidth: 1.4)
                .frame(width: 16, height: 16)
        }
    }
}

/// The `All lectures` glyph: four rounded cells in two uneven columns, the grid in miniature.
/// Drawn on the board's 16pt square.
private struct MasonryGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 16
        func cell(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(
                x: rect.minX + x * unit, y: rect.minY + y * unit, width: 5.5 * unit, height: height * unit)
        }
        var path = Path()
        for frame in [cell(1.5, 1.5, 7), cell(9, 1.5, 4), cell(1.5, 10.5, 4), cell(9, 7.5, 7)] {
            path.addRoundedRect(in: frame, cornerSize: CGSize(width: 1.5 * unit, height: 1.5 * unit))
        }
        return path
    }
}
