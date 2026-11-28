import MurmurKit
import SwiftUI

/// The left pane: the wordmark, then `All lectures`, then every folder.
///
/// A `List` with `.listStyle(.sidebar)` and not a hand-styled `VStack`, which is the trade piece 4
/// of the design makes explicitly: the native sidebar brings the sidebar material, keyboard
/// navigation between rows and VoiceOver behaviour, and a hand-drawn `VStack` of rows would cost
/// every one of those to match a flat background colour. Column resizing belongs to whatever
/// split view hosts this pane, not to this view.
/// The sidebar is therefore **vibrant material rather than `paperRaised`**, and that is accepted
/// rather than fought.
///
/// Every server string here — the folder names, the failure sentence — is drawn with
/// `Text(verbatim:)`. A folder is named by a person, and `Text(_:)` would run that name through
/// `LocalizedStringKey`, which interprets markdown. "Retry" is the app's own literal.
struct FolderSidebar: View {

    let rows: [SidebarRow]
    /// Only for its `.loading` and `.failed` cases — the rows themselves arrive already built, so
    /// this view never reaches into a `[Folder]`.
    let state: Load<[Folder]>
    @Binding var selection: LibrarySelection?
    let onRetry: () -> Void
    /// "Exporting to Drive · 37 of 214" while an export is moving, or nil.
    var exportFooter: String? = nil
    /// Clicking the footer reopens the progress sheet.
    var onExportFooter: () -> Void = {}
    /// The folder context menu's "Drive folder…" and "Export Folder to Google Drive…". Nil for a
    /// row that is not a folder (`All lectures`).
    var onDriveFolder: (String) -> Void = { _ in }
    var onExportFolder: (String) -> Void = { _ in }

    /// Not `private`, and that is a compiler requirement rather than a preference: the synthesised
    /// memberwise initialiser takes the lowest access level of any stored property, so a
    /// `private let palette` would make `init` private to this file and unreachable from
    /// `LibraryWindow.swift`. Defaulted, so no caller passes it.
    let palette = MurmurPalette.warm

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            wordmark
            content
            if let exportFooter {
                footer(exportFooter)
            }
        }
        .frame(minWidth: 200)
    }

    /// A button, so it is reachable by keyboard and VoiceOver reads it as something to press.
    private func footer(_ text: String) -> some View {
        Button(action: onExportFooter) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text(verbatim: text)
                    .murmurText(MurmurType.homeWorkingDetail)
                    .foregroundStyle(palette.inkDarkMuted)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .accessibilityLabel(text)
        .accessibilityHint(DriveExportText.progressHeading)
    }

    /// 34 above and 18 below, as drawn — the gap the artboard left between the traffic lights and
    /// the wordmark, which survives because the titlebar is transparent and the content runs under
    /// it. The artboard's `32 lectures` beneath is **dropped**: no call returns that number, and
    /// summing folders would omit unfiled lectures.
    private var wordmark: some View {
        Text(verbatim: "Murmur")
            .murmurText(MurmurType.wordmark)
            .foregroundStyle(palette.inkDark)
            .padding(.top, 34)
            .padding(.bottom, 18)
            .padding(.horizontal, 20)
    }

    @ViewBuilder
    private var content: some View {
        // `All lectures` is a row this app synthesises rather than one the server sends, so it is
        // listed even while the folder list is loading or has failed — which is what makes the
        // one view that always works keep working. The spinner and the error go *under* it.
        List(selection: $selection) {
            ForEach(rows) { row in
                sidebarRow(row)
                    .tag(row.selection)
                    .contextMenu { folderMenu(row) }
            }
            if case .loading = state {
                ProgressView().controlSize(.small).padding(.vertical, 6)
            }
            if let failure = state.failure {
                folderListFailure(failure)
            }
        }
        .listStyle(.sidebar)
        .environment(\.defaultMinListRowHeight, 36)
    }

    /// Width of the tint-square lane. The square is 9 wide, and the lane is exactly that, so the
    /// frame is not slack: it states the lane rather than leaving it to whatever the child measures.
    private static let markerLane: CGFloat = 9
    /// Width of the count lane. Sized for four digits at the `rowCount` size (13pt, tabular), so a
    /// library with a thousand lectures in one folder does not push its own label sideways.
    private static let countLane: CGFloat = 32

    private func sidebarRow(_ row: SidebarRow) -> some View {
        HStack(spacing: 11) {
            // 9x9 at radius 3. `All lectures` has no tint and takes a muted neutral square, as
            // drawn: it is a view of the library rather than a seventh folder, and painting it in
            // a folder colour would say otherwise.
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(row.tint.map { palette.dot(for: $0) } ?? palette.inkDarkMuted)
                .frame(width: 9, height: 9)
                .frame(width: Self.markerLane, alignment: .leading)

            Text(verbatim: row.title)
                .murmurText(row.selection == selection ? MurmurType.rowLabelSelected : MurmurType.rowLabel)
                .foregroundStyle(palette.inkDark)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            // The server-computed `captureCount`, and an empty lane for `All lectures`, for which no
            // call returns one. The lane is fixed and always present, and trailing-aligned, so the
            // counts form one right-hand column and the label's width does not depend on whether a
            // count exists. Tabular figures keep one- and two-digit counts on the same digit grid.
            Text(verbatim: row.count.map { String($0) } ?? "")
                .murmurText(MurmurType.rowCount)
                .foregroundStyle(palette.inkDarkMuted)
                .lineLimit(1)
                .frame(width: Self.countLane, alignment: .trailing)
        }
        .frame(height: 36)
        .padding(.horizontal, 10)
    }

    /// The Drive items, on folder rows only: `All lectures` is not a folder and has no pairing.
    @ViewBuilder
    private func folderMenu(_ row: SidebarRow) -> some View {
        if case .folder(let id) = row.selection {
            Button(DriveExportText.driveFolderMenuItem) { onDriveFolder(id) }
            Button(DriveExportText.exportFolderMenuItem) { onExportFolder(id) }
        }
    }

    /// Named, with a Retry — not a silent empty sidebar.
    ///
    /// The Mac in a lecture hall is frequently offline, so this is the common path. `All lectures`
    /// above still works, because it needs no folder list to load.
    private func folderListFailure(_ failure: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: failure)
                .murmurText(MurmurType.homeWorkingDetail)
                .foregroundStyle(palette.inkDarkMuted)
                .fixedSize(horizontal: false, vertical: true)
            Button("Retry", action: onRetry)
                .buttonStyle(.link)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .selectionDisabled()
    }
}
