import MurmurKit
import SwiftUI

/// "Choose a default folder": Google's picker, a new "Murmur" folder in My Drive, or one of the
/// Drive folders Murmur can already add to.
///
/// Opened from Settings' "Default folder" row, straight after connecting when there is none, and
/// from the export screens when an export needs one. Closes itself once a default is set.
struct DriveDefaultFolderSheet: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    private let center = DriveExportCenter.shared

    /// One per sheet: a second tap on "Make a “Murmur” folder" after a timeout is the same request,
    /// and the server answers it with the same folder rather than making two.
    @State private var requestId = UUID()
    @State private var error: String?

    var body: some View {
        DriveSheetBody(
            title: DriveExportText.chooseDefaultFolderTitle,
            subtitle: center.connection.map { DriveExportText.accountRow(email: $0.email) }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                WideAccentButton(
                    title: DriveExportText.chooseDriveFolder, systemImage: "folder",
                    isDisabled: center.isBusy
                ) {
                    Task { await pick() }
                }
                .accessibilityHint(DriveExportText.opensPickerHint)

                WideQuietButton(
                    title: DriveExportText.makeMurmurFolder, systemImage: "folder.badge.plus",
                    isDisabled: center.isBusy
                ) {
                    Task { await makeFolder() }
                }
            }
            .padding(.horizontal, theme.metrics.gutter)

            if center.isBusy {
                ProgressView()
                    .tint(theme.palette.inkMuted)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .accessibilityLabel("Updating Google Drive folder")
            }

            if let error {
                DriveErrorNote(text: error)
            }

            if !center.knownFolders.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    GroupLabel(DriveExportText.knownFoldersHeading.uppercased())
                    GroupSurface {
                        ForEach(Array(center.knownFolders.enumerated()), id: \.element.id) { index, folder in
                            if index > 0 { DriveRowDivider() }
                            DriveRow(
                                title: folder.name,
                                showsChevron: false,
                                isSelected: folder.id == center.connection?.defaultFolder?.id
                            ) {
                                Task { await choose(folder) }
                            }
                        }
                    }
                    .disabled(center.isBusy)
                }
            }

            GroupFootnote(DriveExportText.privacyFootnote)
        }
        .task { _ = await center.loadDriveFolders() }
    }

    private func pick() async {
        let result = await center.pick(.defaultFolder)
        error = result.error
        // The picker's `default` target sets the default on the server; the connection was
        // re-read when the trip ended.
        if result.error == nil, center.connection?.defaultFolder != nil, !result.folders.isEmpty {
            dismiss()
        }
    }

    private func makeFolder() async {
        error = await center.makeMurmurFolder(requestId: requestId)
        if error == nil, center.connection?.defaultFolder != nil { dismiss() }
    }

    private func choose(_ folder: DriveFolderRef) async {
        guard !center.isBusy else { return }
        error = await center.setDefaultFolder(folder)
        if error == nil { dismiss() }
    }
}
