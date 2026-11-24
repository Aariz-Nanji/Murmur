import MurmurKit
import SwiftUI

/// Settings' "GOOGLE DRIVE" group: connect, the account and default folder, pairings, export, and
/// disconnect. The spec's iPhone section, state by state, with every word from `DriveExportText`.
///
/// Four states, decided by `DriveExportCenter`:
/// - **not set up:** the server answered `503 not_configured`; the closed table's sentence, and
///   nothing to tap, because nothing on the phone can fix it;
/// - **not connected:** "Connect Google Drive" over the privacy footnote;
/// - **connected:** the account, the default folder, "Folders in Drive", "Export all lectures",
///   and "Disconnect" behind a confirmation;
/// - **needs reconnect:** the dark chip, the `needs_reconnect` sentence and "Connect again".
struct DriveSettingsGroup: View {

    @Environment(\.murmurTheme) private var theme

    private let center = DriveExportCenter.shared

    @State private var error: String?
    @State private var isConfirmingDisconnect = false
    @State private var isChoosingDefault = false
    @State private var isShowingPairings = false
    @State private var isShowingExport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Sentence case, like every D group label ("Privacy", "Recording"). The shared
            // `DriveExportText.groupLabel` is the Mac's small-caps form.
            GroupLabel("Google Drive")

            content

            if let error {
                DriveErrorNote(text: error)
            }
        }
        .task { await center.refresh() }
        .confirmationDialog(
            DriveExportText.disconnectConfirmationTitle,
            isPresented: $isConfirmingDisconnect,
            titleVisibility: .visible
        ) {
            Button(DriveExportText.disconnectButton, role: .destructive) {
                Task { error = await center.disconnect() }
            }
            Button(DriveExportText.stayConnected, role: .cancel) {}
        } message: {
            Text(DriveExportText.disconnectConfirmation)
        }
        .sheet(isPresented: $isChoosingDefault) { DriveDefaultFolderSheet() }
        .sheet(isPresented: $isShowingPairings) { DriveFolderPairingsSheet() }
        .sheet(isPresented: $isShowingExport) { DriveExportSheet() }
    }

    @ViewBuilder
    private var content: some View {
        switch center.availability {
        case .unknown:
            GroupSurface {
                ProgressView()
                    .tint(theme.palette.inkMuted)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.vertical, 8)
                    .accessibilityLabel(DriveExportText.checkingDrive)
            }
        case .notConfigured:
            DriveNotConfiguredNote()
        case .unreachable(let sentence):
            GroupSurface { DriveInfoRow(text: sentence) }
            WideQuietButton(title: DriveExportText.tryAgain, systemImage: "arrow.clockwise") {
                Task { await center.refresh() }
            }
            .padding(.horizontal, theme.metrics.gutter)
        case .ready:
            if let connection = center.connection {
                connected(connection)
            } else {
                notConnected
            }
        }
    }

    // MARK: - Not connected

    private var notConnected: some View {
        VStack(alignment: .leading, spacing: 10) {
            WideAccentButton(
                title: DriveExportText.connectButton, systemImage: "link",
                isDisabled: center.isBusy
            ) {
                Task { await connect() }
            }
            .accessibilityHint(DriveExportText.opensGoogleHint)
            .padding(.horizontal, theme.metrics.gutter)
            .padding(.top, 4)

            GroupFootnote(DriveExportText.privacyFootnote)
        }
    }

    /// Connect, then, if there is no default folder yet, go straight to choosing one (the spec's
    /// "Right after connecting with no default folder").
    private func connect() async {
        error = await center.connect()
        if let connection = center.connection, connection.status == .active,
           connection.defaultFolder == nil {
            isChoosingDefault = true
        }
    }

    // MARK: - Connected

    @ViewBuilder
    private func connected(_ connection: GoogleConnection) -> some View {
        if connection.status == .needsReconnect {
            needsReconnect(connection)
        } else {
            GroupSurface {
                DriveInfoRow(text: DriveExportText.accountRow(email: connection.email))
                DriveRowDivider()
                DriveRow(
                    title: DriveExportText.defaultFolderRow(
                        name: connection.defaultFolder?.name ?? DriveExportText.chooseDriveFolder
                    ),
                    hint: DriveExportText.opensPickerHint
                ) { isChoosingDefault = true }
                DriveRowDivider()
                DriveRow(title: DriveExportText.foldersInDrive) { isShowingPairings = true }
                DriveRowDivider()
                if let run = center.activeBulkRun {
                    DriveRow(
                        title: DriveExportText.exportInProgressRow,
                        value: DriveExportText.progressTitle(for: run.counts)
                    ) { isShowingExport = true }
                } else {
                    DriveRow(title: DriveExportText.exportAllLectures) { isShowingExport = true }
                }
            }
        }

        OutlinedDestructiveButton(
            title: DriveExportText.disconnectButton, systemImage: "link.badge.minus"
        ) {
            isConfirmingDisconnect = true
        }
        .padding(.horizontal, theme.metrics.gutter)
        .padding(.top, 4)

        GroupFootnote(DriveExportText.privacyFootnote)
    }

    private func needsReconnect(_ connection: GoogleConnection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupSurface {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        DriveStateChip(text: DriveExportText.needsReconnectChip)
                        Spacer(minLength: 0)
                    }
                    Text(DriveExportText.message(for: .needsReconnect))
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(DriveExportText.accountRow(email: connection.email))
                        .murmurText(.microMuted)
                        .foregroundStyle(theme.palette.inkMuted)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
                .accessibilityElement(children: .combine)
            }

            WideAccentButton(
                title: DriveExportText.connectAgain, systemImage: "arrow.clockwise",
                isDisabled: center.isBusy
            ) {
                Task { await connect() }
            }
            .accessibilityHint(DriveExportText.opensGoogleHint)
            .padding(.horizontal, theme.metrics.gutter)
            .padding(.top, 4)
        }
    }
}
