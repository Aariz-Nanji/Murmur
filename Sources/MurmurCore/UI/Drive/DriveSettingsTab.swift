import AppKit
import MurmurKit
import SwiftUI

/// Settings → Drive: the Google account, the default folder, the pairings and "Export all".
///
/// Drawn in Design D like every other tab: groups on `#2F2F2F`, D buttons and menus. Each state
/// of the connection is its own screen: not registered, not set up on the server, not connected,
/// connected, and needs-reconnect. Connected with no default folder goes straight to "Choose a
/// default folder". The pairing rows here are this tab's own; `FolderMappingTable` stays as it is
/// for the export sheets, which sit on the Library window.
struct DriveSettingsTab: View {
    @Bindable var model: DriveSettingsModel
    var embeddedInSyncTab = false
    /// This Mac's enrolment, from the Sync & Drive tab, which connects and disconnects the Mac
    /// while this section stays mounted. Nil (the design snapshots, the old standalone tab) draws
    /// the model as it is.
    var isEnrolled: Bool? = nil

    @State private var confirmsDisconnect = false
    @State private var sheet: Sheet?

    private enum Sheet: String, Identifiable {
        case export
        case progress
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            accountGroup

            if let connection = connection.googleConnection {
                defaultFolderGroup(connection)
                if let folder = connection.defaultFolder {
                    SettingsGroup(DriveExportText.foldersInDrive) {
                        if model.murmurFolders.isEmpty {
                            note(DriveExportText.noMurmurFolders)
                        } else {
                            ForEach(model.murmurFolders) { murmurFolder in
                                DriveFolderRow(model: model, folder: murmurFolder, destinationName: folder.name)
                            }
                        }
                    }
                    exportGroup
                }
            }
        }
        // Keyed on the enrolment so the section asks again after "Connect this Mac" or
        // "Disconnect this Mac" above it, instead of keeping the answer from when it appeared.
        .task(id: isEnrolled) { await model.refresh() }
        // A sheet or a confirmation opened for one account is not carried to the next.
        .onChange(of: model.accountGeneration) {
            sheet = nil
            confirmsDisconnect = false
        }
        .confirmationDialog(
            DriveExportText.disconnectConfirmationTitle, isPresented: $confirmsDisconnect
        ) {
            Button(DriveExportText.disconnectButton, role: .destructive) {
                Task { await model.disconnect() }
            }
        } message: {
            Text(verbatim: DriveExportText.disconnectConfirmation)
        }
        .sheet(item: $sheet) { which in
            DriveExportFlow(
                model: model, lectureCount: nil, startsWithProgress: which == .progress,
                onClose: { sheet = nil }
            )
        }
    }

    // MARK: - Google account

    @ViewBuilder
    private var accountGroup: some View {
        SettingsGroup(DriveExportText.googleAccountSection, footnote: accountFootnote) {
            switch connection {
            case .unknown, .loading:
                note(DriveExportText.checkingDriveVisible)
            case .notEnrolled:
                note(
                    embeddedInSyncTab
                        ? "Connect this Mac above to set up Google Drive."
                        : DriveExportText.macNotConnectedInSettings
                )
            case .notConfigured:
                statement(DriveExportText.message(for: .notConfigured), systemImage: "exclamationmark.circle")
            case .failed(let message):
                statement(message, systemImage: "exclamationmark.circle")
                PastelButton(DriveExportText.tryAgain) { Task { await model.refresh() } }
                    .pastelButton(.primary)
            case .notConnected:
                SettingsRow(DriveExportText.statusRowLabel) {
                    PastelButton(DriveExportText.connectButton) { Task { await model.connect() } }
                        .pastelButton(.primary)
                        .disabled(model.isWorking)
                }
            case .connected(let connection):
                SettingsRow(DriveExportText.accountRow(email: connection.email)) {
                    SettingsStatus(text: DriveExportText.connectedStatus, systemImage: "checkmark.circle")
                }
                disconnectButton
            case .needsReconnect(let connection):
                SettingsRow(
                    DriveExportText.accountRow(email: connection.email),
                    detail: DriveExportText.message(for: .needsReconnect)
                ) {
                    PastelChip(text: DriveExportText.needsReconnectChip, systemImage: "exclamationmark.circle")
                }
                HStack(spacing: 8) {
                    PastelButton(DriveExportText.connectAgain) { Task { await model.connect() } }
                        .pastelButton(.primary)
                    disconnectButton
                }
                .disabled(model.isWorking)
            }

            if let notice = model.notice {
                statement(notice, systemImage: "exclamationmark.circle")
            }
        }
    }

    /// What to draw: the model's connection, except where it is stale for this Mac's enrolment.
    private var connection: DriveSettingsModel.Connection {
        DriveSettingsPresentation.connection(model.connection, isEnrolled: isEnrolled)
    }

    /// The privacy footnote, under the states where an account can be or is connected.
    private var accountFootnote: String? {
        switch connection {
        case .notConnected, .connected, .needsReconnect: return DriveExportText.privacyFootnote
        case .unknown, .loading, .notEnrolled, .notConfigured, .failed: return nil
        }
    }

    private var disconnectButton: some View {
        PastelButton(DriveExportText.disconnectButton) { confirmsDisconnect = true }
            .pastelButton(.secondary)
            .disabled(model.isWorking)
    }

    // MARK: - Default folder

    @ViewBuilder
    private func defaultFolderGroup(_ connection: GoogleConnection) -> some View {
        SettingsGroup(DriveExportText.defaultFolderSection) {
            if let folder = connection.defaultFolder {
                SettingsRow(DriveExportText.defaultFolderRow(name: folder.name)) {
                    HStack(spacing: 8) {
                        PastelButton(DriveExportText.open) { NSWorkspace.shared.open(folder.url) }
                            .pastelButton(.secondary)
                        PastelMenuButton(accessibilityLabel: DriveExportText.chooseDefaultFolderTitle) {
                            defaultFolderItems(excluding: folder)
                        } label: {
                            PastelPopupLabel(title: DriveExportText.chooseEllipsis)
                        }
                        .fixedSize()
                    }
                }
            } else {
                SettingsRow(DriveExportText.chooseDefaultFolderTitle)
                HStack(spacing: 8) {
                    PastelButton(DriveExportText.chooseDriveFolder) {
                        Task { await model.chooseDefaultFolder() }
                    }
                    .pastelButton(.primary)
                    PastelButton(DriveExportText.makeMurmurFolder) {
                        Task { await model.makeMurmurFolder() }
                    }
                    .pastelButton(.secondary)
                }
                .disabled(model.isWorking)
            }
        }
        .disabled(connection.status == .needsReconnect)
    }

    private func defaultFolderItems(excluding folder: DriveFolderRef) -> [PastelMenuItem] {
        var items: [PastelMenuItem] = [
            .action(DriveExportText.chooseDriveFolder) { Task { await model.chooseDefaultFolder() } },
        ]
        let others = model.driveFolders.filter { $0.id != folder.id }
        if !others.isEmpty {
            items.append(.heading(DriveExportText.knownFoldersHeading))
            items += others.map { other in
                .action(other.name) { Task { await model.setDefaultFolder(other) } }
            }
        }
        return items
    }

    // MARK: - Export

    private var exportGroup: some View {
        SettingsGroup(
            DriveExportText.exportSection,
            footnote: DriveExportText.reExportReplacesEdits + " " + DriveExportText.progressFootnote
        ) {
            if let footer = model.sidebarFooter {
                SettingsRow(footer) {
                    PastelButton(DriveExportText.progressHeading) { sheet = .progress }
                        .pastelButton(.secondary)
                }
            } else {
                PastelButton(DriveExportText.exportAllLecturesEllipsis) { sheet = .export }
                    .pastelButton(.primary)
                    .disabled(!model.canExport)
            }
        }
    }

    // MARK: - Pieces

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(PastelType.settingsValue.font)
            .foregroundStyle(PastelCards.textSecondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func statement(_ text: String, systemImage: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 14))
                .foregroundStyle(PastelCards.textPrimary)
                .accessibilityHidden(true)
            note(text)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One Murmur folder and where it goes in Drive: its pastel swatch, its name and count, and a
/// single menu showing its current Drive destination (with Create… inside the menu).
private struct DriveFolderRow: View {
    @Bindable var model: DriveSettingsModel
    let folder: Folder
    let destinationName: String

    /// The destination menu's widest, so a long Drive folder name cannot push the Murmur
    /// folder's name out of the row. The full name stays in the accessibility label and tooltip.
    static let menuMaxWidth: CGFloat = 240

    var body: some View {
        let mapping = model.mapping(for: folder.id)
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(PastelChrome.pastel(for: folder.displayTint).fill)
                .frame(width: 12, height: 12)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: folder.name)
                        .font(PastelType.settingsRowTitle.font)
                        .foregroundStyle(PastelCards.textPrimary)
                        .lineLimit(1)
                    Text(verbatim: String(folder.captureCount))
                        .font(PastelType.settingsValue.font.monospacedDigit())
                        .foregroundStyle(PastelCards.textQuiet)
                }
                if mapping == nil {
                    Text(verbatim: DriveExportText.unpairedLine(defaultFolderName: destinationName))
                        .font(PastelType.settingsRowDetail.font)
                        .foregroundStyle(PastelCards.textTertiary)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            // The Murmur folder's name keeps its room; a long Drive name truncates in the menu.
            .layoutPriority(1)
            Spacer(minLength: 8)
            PastelMenuButton(accessibilityLabel: "\(folder.name), \(pairingLabel(for: mapping))") {
                pairingItems
            } label: {
                PastelPopupLabel(title: menuTitle(for: mapping))
            }
            .frame(maxWidth: Self.menuMaxWidth, alignment: .trailing)
            .help(pairingLabel(for: mapping))
            .disabled(model.isWorking)
        }
    }

    private func menuTitle(for mapping: FolderMapping?) -> String {
        if let mapping {
            return DriveExportText.pairedLine(driveFolderName: mapping.driveFolder.name)
        }
        return DriveExportText.driveFolderMenuItem
    }

    private func pairingLabel(for mapping: FolderMapping?) -> String {
        if let mapping {
            return DriveExportText.pairedLine(driveFolderName: mapping.driveFolder.name)
        }
        return DriveExportText.unpairedLine(defaultFolderName: destinationName)
    }

    /// The same choices `FolderPairingMenu` offers, as a D menu.
    private var pairingItems: [PastelMenuItem] {
        var items: [PastelMenuItem] = [
            .action(DriveExportText.chooseDriveFolder) { Task { await model.pickMapping(folderId: folder.id) } },
        ]
        if !model.driveFolders.isEmpty {
            items.append(.heading(DriveExportText.knownFoldersHeading))
            items += model.driveFolders.map { drive in
                .action(drive.name) { Task { await model.setMapping(folderId: folder.id, to: drive) } }
            }
        }
        items.append(.separator)
        items.append(.action(
            DriveExportText.createFolderChoice(folderName: folder.name, in: destinationName),
            isEnabled: model.defaultFolder != nil
        ) { Task { await model.createMapping(folderId: folder.id, name: folder.name) } })
        if model.mapping(for: folder.id) != nil {
            items.append(.action(DriveExportText.putInChoice(defaultFolderName: destinationName)) {
                Task { await model.removeMapping(folderId: folder.id) }
            })
        }
        return items
    }
}


/// What the Drive section draws for this Mac's enrolment. The model is shared with the Library
/// window and its replies can land after the enrolment has changed, so its connection is only
/// trusted when it agrees with the enrolment the Sync & Drive tab knows.
enum DriveSettingsPresentation {
    static func connection(
        _ connection: DriveSettingsModel.Connection, isEnrolled: Bool?
    ) -> DriveSettingsModel.Connection {
        switch isEnrolled {
        case nil:
            return connection
        case false?:
            // Disconnected: an account read with the old device key is stale.
            return .notEnrolled
        case true?:
            // Just connected: "not enrolled" is from before; the keyed refresh is on its way.
            if case .notEnrolled = connection { return .loading }
            return connection
        }
    }
}
