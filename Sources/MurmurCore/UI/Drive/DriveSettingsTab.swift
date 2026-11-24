import MurmurKit
import SwiftUI

/// Settings → Drive: the Google account, the default folder, the pairings and "Export all".
///
/// The existing `Form` and `Section` style, as every other tab. Each state of the connection is
/// its own screen: not registered, not set up on the server, not connected, connected, and
/// needs-reconnect. Connected with no default folder goes straight to "Choose a default folder".
struct DriveSettingsTab: View {
    @Bindable var model: DriveSettingsModel

    @State private var confirmsDisconnect = false
    @State private var sheet: Sheet?

    private enum Sheet: String, Identifiable {
        case export
        case progress
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            accountSection

            if let connection = model.connection.googleConnection {
                defaultFolderSection(connection)
                if connection.defaultFolder != nil {
                    Section(DriveExportText.foldersInDrive) {
                        FolderMappingTable(
                            model: model, destinationName: connection.defaultFolder?.name ?? ""
                        )
                    }
                    exportSection
                }
            }
        }
        .formStyle(.grouped)
        .task { await model.refresh() }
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
    private var accountSection: some View {
        Section(DriveExportText.googleAccountSection) {
            switch model.connection {
            case .unknown, .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(DriveExportText.checkingDriveVisible).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            case .notEnrolled:
                Text(verbatim: LibraryModel.notConnected)
                    .foregroundStyle(.secondary)
            case .notConfigured:
                Label {
                    Text(verbatim: DriveExportText.message(for: .notConfigured))
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .foregroundStyle(.secondary)
            case .failed(let message):
                Text(verbatim: message).foregroundStyle(.secondary)
                Button(DriveExportText.tryAgain) { Task { await model.refresh() } }
            case .notConnected:
                Button(DriveExportText.connectButton) { Task { await model.connect() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isWorking)
                privacyFootnote
            case .connected(let connection):
                Text(verbatim: DriveExportText.accountRow(email: connection.email))
                LabeledContent(DriveExportText.statusRowLabel, value: DriveExportText.connectedStatus)
                disconnectButton
                privacyFootnote
            case .needsReconnect(let connection):
                Text(verbatim: DriveExportText.accountRow(email: connection.email))
                LabeledContent(DriveExportText.statusRowLabel) {
                    DriveChip(text: DriveExportText.needsReconnectChip)
                }
                Text(verbatim: DriveExportText.message(for: .needsReconnect))
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(DriveExportText.connectAgain) { Task { await model.connect() } }
                        .buttonStyle(.borderedProminent)
                    disconnectButton
                }
                .disabled(model.isWorking)
                privacyFootnote
            }

            if let notice = model.notice {
                Label { Text(verbatim: notice) } icon: { Image(systemName: "exclamationmark.triangle") }
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var disconnectButton: some View {
        Button(DriveExportText.disconnectButton, role: .destructive) { confirmsDisconnect = true }
            .disabled(model.isWorking)
    }

    private var privacyFootnote: some View {
        Text(verbatim: DriveExportText.privacyFootnote)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Default folder

    @ViewBuilder
    private func defaultFolderSection(_ connection: GoogleConnection) -> some View {
        Section(DriveExportText.defaultFolderSection) {
            if let folder = connection.defaultFolder {
                LabeledContent {
                    HStack {
                        Link(DriveExportText.open, destination: folder.url)
                        Menu(DriveExportText.chooseEllipsis) {
                            Button(DriveExportText.chooseDriveFolder) {
                                Task { await model.chooseDefaultFolder() }
                            }
                            if model.driveFolders.count > 1 {
                                Section(DriveExportText.knownFoldersHeading) {
                                    ForEach(model.driveFolders.filter { $0.id != folder.id }) { other in
                                        Button { Task { await model.setDefaultFolder(other) } } label: {
                                            Text(verbatim: other.name)
                                        }
                                    }
                                }
                            }
                        }
                        .fixedSize()
                        .accessibilityLabel(DriveExportText.chooseDefaultFolderTitle)
                    }
                } label: {
                    Text(verbatim: DriveExportText.defaultFolderRow(name: folder.name))
                }
            } else {
                Text(verbatim: DriveExportText.chooseDefaultFolderTitle)
                    .font(.headline)
                HStack {
                    Button(DriveExportText.chooseDriveFolder) {
                        Task { await model.chooseDefaultFolder() }
                    }
                    .buttonStyle(.borderedProminent)
                    Button(DriveExportText.makeMurmurFolder) {
                        Task { await model.makeMurmurFolder() }
                    }
                }
                .disabled(model.isWorking)
            }
        }
        .disabled(connection.status == .needsReconnect)
    }

    // MARK: - Export

    private var exportSection: some View {
        Section(DriveExportText.exportSection) {
            if let footer = model.sidebarFooter {
                LabeledContent {
                    Button(DriveExportText.progressHeading) { sheet = .progress }
                } label: {
                    Text(verbatim: footer).monospacedDigit()
                }
            } else {
                Button(DriveExportText.exportAllLecturesEllipsis) { sheet = .export }
                    .disabled(!model.canExport)
            }
            Text(DriveExportText.reExportReplacesEdits)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: DriveExportText.progressFootnote)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
