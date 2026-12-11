import MurmurKit
import SwiftUI

/// One Murmur folder's Drive folder: where "Choose a folder for each" puts its lectures.
///
/// Opened from the folder's "Drive folder…" menu item in `FoldersView`, and from Settings'
/// "Folders in Drive" list. The choices are the spec's: "Choose a Drive folder…" (Google's picker,
/// `mapping` target), "Create “Math” in Murmur Notes" (a new folder saved as the pairing in the same
/// request), and "Put in Murmur Notes" (no pairing, so the lectures go to the export's
/// destination), plus any Drive folder Murmur can already add to.
///
/// "Don't export" is not offered per folder. The server keeps one pairing per folder and decides
/// what to do with unpaired folders once per export (`unmapped`), so that choice lives on the
/// export sheet. See the W4 hand-over for the requested change.
struct DriveFolderMappingView: View {

    enum Presentation { case pushed, sheet }

    let folder: Folder
    var presentation: Presentation = .sheet

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    private let center = DriveExportCenter.shared

    @State private var requestId = UUID()
    @State private var error: String?
    @State private var isChoosingDefault = false

    var body: some View {
        Group {
            switch presentation {
            case .pushed:
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        PageHeading(
                            back: DriveExportText.foldersInDrive,
                            title: folder.name,
                            isTopLevel: false
                        ) { dismiss() }
                        mappingContent
                    }
                    .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
                .background(theme.palette.ground.ignoresSafeArea())
                .toolbar(.hidden, for: .navigationBar)
            case .sheet:
                DriveSheetBody(title: folder.name, subtitle: "Drive folder") {
                    mappingContent
                }
            }
        }
        .task {
            if center.availability != .ready { await center.refresh() }
            _ = await center.loadDriveFolders()
        }
        .sheet(isPresented: $isChoosingDefault) { DriveDefaultFolderSheet() }
    }

    @ViewBuilder
    private var mappingContent: some View {
        switch center.availability {
        case .notConfigured:
            DriveNotConfiguredNote()
        case .ready where center.connection?.status == .active:
            DriveFolderChoices(folder: folder, requestId: requestId, error: $error)
        case .ready where center.connection?.status == .needsReconnect:
            GroupSurface { DriveInfoRow(text: DriveExportText.message(for: .needsReconnect)) }
            connectButton(DriveExportText.connectAgain)
        case .unreachable(let sentence):
            GroupSurface { DriveInfoRow(text: sentence) }
        default:
            GroupSurface { DriveInfoRow(text: DriveExportText.message(for: .notConnected)) }
            connectButton(DriveExportText.connectButton)
        }

        if let error {
            DriveErrorNote(text: error)
        }
    }

    private func connectButton(_ title: String) -> some View {
        WideAccentButton(title: title, systemImage: "link", isDisabled: center.isBusy) {
            Task {
                error = await center.connect()
                if center.connection?.status == .active, center.connection?.defaultFolder == nil {
                    isChoosingDefault = true
                }
            }
        }
        .accessibilityHint(DriveExportText.opensGoogleHint)
        .padding(.horizontal, theme.metrics.gutter)
    }
}

/// The pairing choices for one folder, as rows. Shared by the pairing sheet; the export sheet
/// offers the same actions from a menu on each folder's row.
private struct DriveFolderChoices: View {

    let folder: Folder
    let requestId: UUID
    @Binding var error: String?

    @Environment(\.murmurTheme) private var theme

    private let center = DriveExportCenter.shared

    var body: some View {
        let pairing = center.mapping(for: folder.id)
        let defaultFolder = center.connection?.defaultFolder

        VStack(alignment: .leading, spacing: 10) {
            GroupSurface {
                DriveInfoRow(text: currentLine(pairing: pairing, defaultFolder: defaultFolder))
            }

            GroupSurface {
                DriveRow(title: DriveExportText.chooseDriveFolder, hint: DriveExportText.opensPickerHint) {
                    guard !center.isBusy else { return }
                    Task { error = await center.pairWithPicker(folderId: folder.id) }
                }
                DriveRowDivider()
                DriveRow(
                    title: DriveExportText.createFolderChoice(
                        folderName: folder.name, in: defaultFolder?.name ?? DriveExportText.myDrive
                    ),
                    showsChevron: false
                ) {
                    guard !center.isBusy else { return }
                    Task {
                        error = await center.createAndPair(folder: folder, in: defaultFolder, requestId: requestId)
                    }
                }
                if let defaultFolder {
                    DriveRowDivider()
                    DriveRow(
                        title: DriveExportText.putInChoice(defaultFolderName: defaultFolder.name),
                        showsChevron: false,
                        isSelected: pairing == nil
                    ) {
                        guard !center.isBusy, pairing != nil else { return }
                        Task { error = await center.unpair(folderId: folder.id) }
                    }
                }
            }
            .disabled(center.isBusy)

            if center.isBusy {
                ProgressView()
                    .tint(theme.palette.inkMuted)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .accessibilityLabel("Updating Google Drive folder")
            }

            let others = center.knownFolders.filter { $0.id != defaultFolder?.id }
            if !others.isEmpty {
                GroupLabel(DriveExportText.knownFoldersHeading)
                GroupSurface {
                    ForEach(Array(others.enumerated()), id: \.element.id) { index, driveFolder in
                        if index > 0 { DriveRowDivider() }
                        DriveRow(
                            title: driveFolder.name, showsChevron: false,
                            isSelected: pairing?.driveFolder.id == driveFolder.id
                        ) {
                            guard !center.isBusy else { return }
                            Task { error = await center.pair(folderId: folder.id, with: driveFolder) }
                        }
                    }
                }
                .disabled(center.isBusy)
            }
        }
    }

    private func currentLine(pairing: FolderMapping?, defaultFolder: DriveFolderRef?) -> String {
        if let pairing {
            return DriveExportText.pairedLine(driveFolderName: pairing.driveFolder.name)
        }
        guard let defaultFolder else { return DriveExportText.unpairedNoDefault }
        return DriveExportText.unpairedExplanation(defaultFolderName: defaultFolder.name)
    }
}

/// Settings' "Folders in Drive": every Murmur folder and where it goes.
struct DriveFolderPairingsSheet: View {

    enum Presentation { case pushed, sheet }

    var presentation: Presentation = .sheet

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    private let center = DriveExportCenter.shared

    @State private var folders: [Folder] = []
    @State private var loadState: DrivePairingsLoadState = .loading
    @State private var editing: Folder?
    @State private var pushedFolderId: String?
    @State private var error: String?

    var body: some View {
        Group {
            switch presentation {
            case .pushed:
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        PageHeading(
                            back: "Google Drive",
                            title: DriveExportText.foldersInDrive,
                            isTopLevel: false
                        ) { dismiss() }
                        pairingsContent
                    }
                    .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
                .background(theme.palette.ground.ignoresSafeArea())
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(item: $pushedFolderId) { folderId in
                    if let folder = folders.first(where: { $0.id == folderId }) {
                        DriveFolderMappingView(folder: folder, presentation: .pushed)
                    }
                }
            case .sheet:
                DriveSheetBody(title: DriveExportText.foldersInDrive) {
                    pairingsContent
                }
                .sheet(item: $editing) { folder in
                    DriveFolderMappingView(folder: folder, presentation: .sheet)
                }
            }
        }
        .task { await load() }
    }

    /// The pairings and the Murmur folders. A failure to read the folders is its own state with
    /// Retry: shown as "No folders yet" it hid the pairings that exist.
    private func load() async {
        loadState = .loading
        error = await center.loadDriveFolders()
        do {
            folders = try await center.loadLibrary().folders
            loadState = .after(folderCount: folders.count, failure: nil)
        } catch {
            loadState = .after(folderCount: nil, failure: DriveErrorText.describe(error))
        }
    }

    @ViewBuilder
    private var pairingsContent: some View {
        switch loadState {
        case .loading:
            GroupSurface {
                ProgressView()
                    .tint(theme.palette.inkMuted)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .padding(.vertical, 8)
                    .accessibilityLabel("Loading folders")
            }
        case .failed(let sentence):
            GroupSurface {
                DriveInfoRow(text: "Couldn’t load your folders. \(sentence)")
                DriveRowDivider()
                DriveRow(title: "Try again", showsChevron: false) {
                    Task { await load() }
                }
            }
        case .empty:
            GroupSurface {
                DriveInfoRow(text: "No folders yet. Make folders in Settings › Folders to pair them with Google Drive.")
            }
        case .loaded:
            GroupSurface {
                ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                    if index > 0 { DriveRowDivider() }
                    DriveFolderPairingRow(folder: folder) {
                        switch presentation {
                        case .pushed: pushedFolderId = folder.id
                        case .sheet: editing = folder
                        }
                    }
                }
            }
        }
        if let defaultFolder = center.connection?.defaultFolder {
            GroupFootnote(DriveExportText.unfiledLine(defaultFolderName: defaultFolder.name))
        }
        if let error {
            DriveErrorNote(text: error)
        }
    }
}

/// One Murmur folder and its Drive destination: the swatch, the name, the lecture count, and
/// "→ Maths (Drive)" or "→ Murmur Notes".
struct DriveFolderPairingRow: View {

    let folder: Folder
    /// Where an unpaired folder's lectures go. Nil means the default folder.
    var unpairedLine: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            DriveFolderPairingLabel(folder: folder, unpairedLine: unpairedLine)
        }
        .buttonStyle(RowPress())
        .accessibilityElement(children: .combine)
    }
}

/// The row's contents, on its own so the export sheet can put it inside a `Menu`.
struct DriveFolderPairingLabel: View {

    let folder: Folder
    var unpairedLine: String?

    @Environment(\.murmurTheme) private var theme

    private let center = DriveExportCenter.shared

    var body: some View {
        HStack(spacing: 14) {
            TintSwatch(tint: folder.displayTint, isSelected: false)
                .frame(width: theme.metrics.swatch)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(folder.name)
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(folder.captureCount)")
                        .murmurText(.captionMutedTabular)
                        .foregroundStyle(theme.palette.inkMuted)
                }
                Text(destinationLine)
                    .murmurText(.microMuted)
                    .foregroundStyle(theme.palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.palette.inkMuted)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var destinationLine: String {
        if let pairing = center.mapping(for: folder.id) {
            return DriveExportText.pairedLine(driveFolderName: pairing.driveFolder.name)
        }
        if let unpairedLine { return unpairedLine }
        guard let defaultFolder = center.connection?.defaultFolder else { return DriveExportText.unpairedNoDefault }
        return DriveExportText.unpairedLine(defaultFolderName: defaultFolder.name)
    }
}
