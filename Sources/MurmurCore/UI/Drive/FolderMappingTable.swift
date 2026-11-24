import MurmurKit
import SwiftUI

/// "Folders in Drive": each Murmur folder and the Drive folder it is paired with, with a
/// "Choose…" and a "Create…" per row. Used in the Drive tab and the export sheet's map mode.
///
/// Folder names are a person's, so every one is drawn with `Text(verbatim:)`, as the sidebar
/// draws them.
struct FolderMappingTable: View {
    @Bindable var model: DriveSettingsModel
    /// The Drive folder an unpaired Murmur folder goes to: the export's destination, or the
    /// default folder in Settings.
    let destinationName: String
    /// What an unpaired row says it will do. Nil draws "→ <destination>".
    var unpairedLine: ((Folder) -> String)?

    var body: some View {
        if model.murmurFolders.isEmpty {
            Text(DriveExportText.noMurmurFolders)
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            ForEach(model.murmurFolders) { folder in
                FolderMappingRow(
                    model: model, folder: folder, destinationName: destinationName,
                    unpairedLine: unpairedLine?(folder)
                        ?? DriveExportText.unpairedLine(defaultFolderName: destinationName)
                )
            }
        }
    }
}

/// One Murmur folder's row: swatch, name and count, its pairing, and the two buttons.
struct FolderMappingRow: View {
    @Bindable var model: DriveSettingsModel
    let folder: Folder
    let destinationName: String
    let unpairedLine: String

    private let palette = MurmurPalette.warm

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(palette.dot(for: folder.displayTint))
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: folder.name).lineLimit(1)
                    Text(verbatim: String(folder.captureCount))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Text(verbatim: pairing)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            FolderPairingMenu(
                model: model, folder: folder, destinationName: destinationName,
                title: DriveExportText.chooseEllipsis
            )
            Button(DriveExportText.createEllipsis) {
                Task { await model.createMapping(folderId: folder.id, name: folder.name) }
            }
            .help(DriveExportText.createFolderChoice(folderName: folder.name, in: destinationName))
            .accessibilityLabel(DriveExportText.createFolderChoice(folderName: folder.name, in: destinationName))
            .disabled(model.isWorking || model.defaultFolder == nil)
        }
    }

    private var pairing: String {
        if let mapping = model.mapping(for: folder.id) {
            return DriveExportText.pairedLine(driveFolderName: mapping.driveFolder.name)
        }
        return unpairedLine
    }
}

/// The pairing choices for one Murmur folder, as a menu: the Picker, the Drive folders Murmur
/// already knows, "Create “Math” in Murmur Notes" and "Put in Murmur Notes".
struct FolderPairingMenu: View {
    @Bindable var model: DriveSettingsModel
    let folder: Folder
    let destinationName: String
    let title: String

    var body: some View {
        Menu(title) {
            Button(DriveExportText.chooseDriveFolder) {
                Task { await model.pickMapping(folderId: folder.id) }
            }
            if !model.driveFolders.isEmpty {
                Section(DriveExportText.knownFoldersHeading) {
                    ForEach(model.driveFolders) { drive in
                        Button { Task { await model.setMapping(folderId: folder.id, to: drive) } } label: {
                            Text(verbatim: drive.name)
                        }
                    }
                }
            }
            Divider()
            Button(DriveExportText.createFolderChoice(folderName: folder.name, in: destinationName)) {
                Task { await model.createMapping(folderId: folder.id, name: folder.name) }
            }
            .disabled(model.defaultFolder == nil)
            if model.mapping(for: folder.id) != nil {
                Button(DriveExportText.putInChoice(defaultFolderName: destinationName)) {
                    Task { await model.removeMapping(folderId: folder.id) }
                }
            }
        }
        .fixedSize()
        .disabled(model.isWorking)
        .accessibilityLabel("\(title) \(folder.name)")
    }
}

/// "Drive folder…" from the Library sidebar: one folder's pairing, in a small sheet.
struct FolderPairingSheet: View {
    @Bindable var model: DriveSettingsModel
    let folder: Folder
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: DriveExportText.driveFolderMenuItem)
                .font(.headline)
            if model.canExport {
                FolderMappingRow(
                    model: model, folder: folder,
                    destinationName: model.defaultFolder?.name ?? "",
                    unpairedLine: DriveExportText.unpairedLine(
                        defaultFolderName: model.defaultFolder?.name ?? ""
                    )
                )
            } else {
                DriveNotReadyNotice(model: model)
            }
            if let notice = model.notice {
                Label { Text(verbatim: notice) } icon: { Image(systemName: "exclamationmark.triangle") }
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button(DriveExportText.close, action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .task { await model.refresh() }
    }
}

/// What to say in a Library sheet when there is nothing to export to yet: the server is not set
/// up, the Mac is not registered, Google is not connected, or no default folder is chosen. The
/// fix for each is in Settings → Drive.
struct DriveNotReadyNotice: View {
    @Bindable var model: DriveSettingsModel

    var body: some View {
        Text(verbatim: sentence)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var sentence: String {
        switch model.connection {
        case .notEnrolled: return LibraryModel.notConnected
        case .notConfigured: return DriveExportText.message(for: .notConfigured)
        case .needsReconnect: return DriveExportText.message(for: .needsReconnect)
        case .failed(let message): return message
        case .unknown, .loading: return DriveExportText.checkingDriveVisible
        case .notConnected: return DriveExportText.message(for: .notConnected)
        case .connected: return DriveExportText.message(for: .noDefaultFolder)
        }
    }
}
