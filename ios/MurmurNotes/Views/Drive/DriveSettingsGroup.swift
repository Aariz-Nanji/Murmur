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

    /// False when shown as its own pushed Settings page, whose `PageHeading` already carries the title.
    var showsGroupLabel = true

    /// How "Folders in Drive" opens: pushed on Settings' `NavigationStack`, or as a sheet where
    /// there is no stack to push onto (the debug Drive demo hosts this group in a plain sheet).
    enum PairingsRoute { case pushed, sheet }
    var pairingsRoute: PairingsRoute = .pushed

    @Environment(\.murmurTheme) private var theme

    private let center = DriveExportCenter.shared

    @State private var error: String?
    @State private var isConfirmingDisconnect = false
    @State private var isChoosingDefault = false
    @State private var isShowingPairings = false
    @State private var isShowingExport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsGroupLabel {
                // Sentence case, like every D group label ("Privacy", "Recording"). The shared
                // `DriveExportText.groupLabel` is the Mac's small-caps form.
                GroupLabel("Google Drive")
            }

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
        .modifier(PairingsPresenter(isShowing: $isShowingPairings, route: pairingsRoute))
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
                RowDivider()
                SettingsRow(
                    title: DriveExportText.defaultFolderSection,
                    value: connection.defaultFolder?.name ?? DriveExportText.chooseDriveFolder
                ) { isChoosingDefault = true }
                .accessibilityHint(DriveExportText.opensPickerHint)
                RowDivider()
                SettingsRow(title: DriveExportText.foldersInDrive) { isShowingPairings = true }
                RowDivider()
                if let run = center.activeBulkRun {
                    SettingsRow(
                        title: DriveExportText.exportInProgressRow,
                        value: DriveExportText.progressTitle(for: run.counts)
                    ) { isShowingExport = true }
                } else {
                    SettingsRow(title: DriveExportText.exportAllLectures) { isShowingExport = true }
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

        GroupFootnote(
            "Exports write your notes to the Drive folders you choose as Google Docs. Disconnect here or in your Google account settings."
        )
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

/// Presents "Folders in Drive" the way `DriveSettingsGroup.PairingsRoute` says. A modifier so the
/// sheet route never declares a `navigationDestination` outside a `NavigationStack`.
private struct PairingsPresenter: ViewModifier {
    @Binding var isShowing: Bool
    let route: DriveSettingsGroup.PairingsRoute

    func body(content: Content) -> some View {
        switch route {
        case .pushed:
            content.navigationDestination(isPresented: $isShowing) {
                DriveFolderPairingsSheet(presentation: .pushed)
            }
        case .sheet:
            content.sheet(isPresented: $isShowing) {
                DriveFolderPairingsSheet(presentation: .sheet)
            }
        }
    }
}
