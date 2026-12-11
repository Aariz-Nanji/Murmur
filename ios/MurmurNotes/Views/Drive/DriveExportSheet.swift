import MurmurKit
import SwiftUI

/// "Export all lectures": mirror or map, a destination, the transcript toggle, and the start
/// button. Once started, the sheet turns into `DriveExportProgressView` for that run.
///
/// Opened from Settings. If a bulk run is already going it opens straight onto that run's progress,
/// and a `409 export_in_progress` from the start button does the same, because there can only be
/// one and the person wants to see it rather than be told about it.
struct DriveExportSheet: View {

    @Environment(\.murmurTheme) private var theme

    private let center = DriveExportCenter.shared

    @State private var runId: String?

    @State private var mode: ExportRequest.BulkMode

    /// `runId` opens straight onto that run's progress, finished or not.
    init(initialMode: ExportRequest.BulkMode = .mirror, runId: String? = nil) {
        _mode = State(initialValue: initialMode)
        _runId = State(initialValue: runId)
    }
    /// Nil means the default folder, which is what the server uses when none is sent.
    @State private var destination: DriveFolderRef?
    @State private var unmapped: ExportRequest.Unmapped = .default
    /// Off by default (the approved decision).
    @State private var includeTranscript = false

    @State private var library = DriveLibrarySnapshot(folders: [], lectureCount: nil)
    @State private var isStarting = false
    @State private var error: String?
    @State private var isChoosingDestination = false
    @State private var isChoosingDefault = false
    /// One per Murmur folder per sheet, so a repeated "Create" tap is one folder.
    @State private var createRequestIds: [String: UUID] = [:]

    var body: some View {
        Group {
            if let runId {
                DriveExportProgressView(runId: runId)
            } else {
                setup
            }
        }
        .onAppear {
            if runId == nil, let active = center.activeBulkRunId { runId = active }
        }
    }

    // MARK: - Setup

    private var setup: some View {
        DriveSheetBody(title: DriveExportText.exportAllLectures) {
            DriveConnectionGate {
                setupContent
            }
        }
        .task {
            if center.availability != .ready { await center.refresh() }
            if runId == nil, let active = center.activeBulkRunId { runId = active }
            async let folders: String? = center.loadDriveFolders()
            library = (try? await center.loadLibrary()) ?? library
            _ = await folders
        }
        .sheet(isPresented: $isChoosingDestination) {
            DriveDestinationSheet(selection: $destination)
        }
        .sheet(isPresented: $isChoosingDefault) { DriveDefaultFolderSheet() }
    }

    private var destinationFolder: DriveFolderRef? { destination ?? center.connection?.defaultFolder }
    private var hasUnpairedFolders: Bool {
        library.folders.contains { center.mapping(for: $0.id) == nil }
    }

    @ViewBuilder
    private var setupContent: some View {
        DriveModePicker(selection: $mode)

        if mode == .mirror || destinationFolder == nil || library.folders.isEmpty {
            GroupSurface {
                DriveRow(
                    title: DriveExportText.intoLine(destinationFolder?.name ?? DriveExportText.chooseDriveFolder)
                ) {
                    if center.connection?.defaultFolder == nil && destination == nil {
                        isChoosingDefault = true
                    } else {
                        isChoosingDestination = true
                    }
                }
            }
        }

        if mode == .map {
            mapList
        }

        GroupSurface {
            Toggle(isOn: $includeTranscript) {
                Text(DriveExportText.includeTranscripts)
                    .murmurText(.row)
                    .foregroundStyle(theme.palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .tint(theme.palette.accent)
            .frame(minHeight: 44)
            .padding(.vertical, 6)
            .padding(.horizontal, 16)
        }

        VStack(alignment: .leading, spacing: 10) {
            WideAccentButton(
                title: library.lectureCount.map(DriveExportText.exportButton(count:)) ?? DriveExportText.exportAction,
                systemImage: "square.and.arrow.up",
                isDisabled: isStarting || library.lectureCount == 0
            ) {
                Task { await start() }
            }
            .padding(.horizontal, theme.metrics.gutter)

            if let error {
                DriveErrorNote(text: error)
            }

            GroupFootnote("Existing Docs are updated in place. Exporting runs while Murmur is open and resumes next time you open it.")
        }
    }

    // MARK: - Map mode

    @ViewBuilder
    private var mapList: some View {
        let into = destinationFolder?.name ?? DriveExportText.myDrive

        VStack(alignment: .leading, spacing: 10) {
            if !library.folders.isEmpty {
                GroupSurface {
                    ForEach(Array(library.folders.enumerated()), id: \.element.id) { index, folder in
                        if index > 0 { DriveRowDivider() }
                        Menu {
                            folderMenu(folder, into: into)
                        } label: {
                            DriveFolderPairingLabel(folder: folder, unpairedLine: unpairedLine(for: folder, into: into))
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                    }
                    DriveRowDivider()
                    DriveRow(
                        title: DriveExportText.unfiledLine(defaultFolderName: into)
                    ) {
                        if center.connection?.defaultFolder == nil && destination == nil {
                            isChoosingDefault = true
                        } else {
                            isChoosingDestination = true
                        }
                    }
                }
            }

            if hasUnpairedFolders {
                GroupLabel(DriveExportText.unpairedFoldersHeading.uppercased())
                GroupSurface {
                    unmappedChoice(.default, title: DriveExportText.putInChoice(defaultFolderName: into))
                    DriveRowDivider()
                    unmappedChoice(.create, title: DriveExportText.createFolderForEach)
                    DriveRowDivider()
                    unmappedChoice(.skip, title: DriveExportText.dontExportChoice)
                }
            }
        }
    }

    @ViewBuilder
    private func folderMenu(_ folder: Folder, into: String) -> some View {
        Button {
            Task { error = await center.pairWithPicker(folderId: folder.id) }
        } label: {
            Label(DriveExportText.chooseDriveFolder, systemImage: "folder")
        }
        Button {
            let id = createRequestIds[folder.id] ?? UUID()
            createRequestIds[folder.id] = id
            Task { error = await center.createAndPair(folder: folder, in: destinationFolder, requestId: id) }
        } label: {
            Label(DriveExportText.createFolderChoice(folderName: folder.name, in: into), systemImage: "folder.badge.plus")
        }
        if center.mapping(for: folder.id) != nil {
            Button {
                Task { error = await center.unpair(folderId: folder.id) }
            } label: {
                Label(DriveExportText.putInChoice(defaultFolderName: into), systemImage: "tray.and.arrow.down")
            }
        }
    }

    /// What an unpaired folder will do in this export, under the run-wide choice below.
    private func unpairedLine(for folder: Folder, into: String) -> String {
        switch unmapped {
        case .default: return DriveExportText.unpairedLine(defaultFolderName: into)
        case .create: return DriveExportText.createFolderChoice(folderName: folder.name, in: into)
        case .skip: return DriveExportText.dontExportChoice
        }
    }

    private func unmappedChoice(_ value: ExportRequest.Unmapped, title: String) -> some View {
        DriveRow(title: title, showsChevron: false, isSelected: unmapped == value) {
            unmapped = value
        }
    }

    // MARK: - Starting

    private func start() async {
        guard !isStarting else { return }
        if destinationFolder == nil {
            isChoosingDefault = true
            return
        }
        isStarting = true
        defer { isStarting = false }
        error = nil

        let request = ExportRequest.bulk(
            mode: mode,
            // Sent only when the person changed it, so the server's own default applies otherwise.
            destination: destination?.id,
            unmapped: mode == .map ? unmapped : nil,
            includeTranscript: includeTranscript
        )
        switch await center.start(request) {
        case .success(let id):
            runId = id
        case .failure(.needsDefaultFolder):
            isChoosingDefault = true
        case .failure(.message(let sentence)):
            error = sentence
        }
    }
}

// MARK: - Shared by the export sheets

/// Shows `content` only for an active connection; otherwise the state that stands in its way, and
/// the button that clears it.
struct DriveConnectionGate<Content: View>: View {

    @ViewBuilder let content: () -> Content

    @Environment(\.murmurTheme) private var theme

    private let center = DriveExportCenter.shared

    @State private var error: String?
    @State private var isChoosingDefault = false

    var body: some View {
        Group {
            switch center.availability {
            case .unknown:
                ProgressView()
                    .tint(theme.palette.inkMuted)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityLabel(DriveExportText.checkingDrive)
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
                    if connection.status == .needsReconnect {
                        GroupSurface {
                            VStack(alignment: .leading, spacing: 10) {
                                DriveStateChip(text: DriveExportText.needsReconnectChip)
                                Text(DriveExportText.message(for: .needsReconnect))
                                    .murmurText(.row)
                                    .foregroundStyle(theme.palette.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 14)
                            .padding(.horizontal, 16)
                            .accessibilityElement(children: .combine)
                        }
                        connectButton(DriveExportText.connectAgain)
                    } else {
                        content()
                    }
                } else {
                    GroupSurface { DriveInfoRow(text: DriveExportText.message(for: .notConnected)) }
                    connectButton(DriveExportText.connectButton)
                    GroupFootnote(DriveExportText.privacyFootnote)
                }
            }
            if let error {
                DriveErrorNote(text: error)
            }
        }
        .sheet(isPresented: $isChoosingDefault) { DriveDefaultFolderSheet() }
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

/// Choosing where an export goes: Google's picker (`destination` target), or a Drive folder Murmur
/// can already add to. Writes the choice to `selection` and closes.
struct DriveDestinationSheet: View {

    @Binding var selection: DriveFolderRef?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    private let center = DriveExportCenter.shared

    @State private var error: String?

    var body: some View {
        DriveSheetBody(title: DriveExportText.changeEllipsis) {
            WideAccentButton(
                title: DriveExportText.chooseDriveFolder, systemImage: "folder",
                isDisabled: center.isBusy
            ) {
                Task {
                    let picked = await center.pick(.destination)
                    error = picked.error
                    if let first = picked.folders.first {
                        selection = first
                        _ = await center.loadDriveFolders()
                        dismiss()
                    }
                }
            }
            .accessibilityHint(DriveExportText.opensPickerHint)
            .padding(.horizontal, theme.metrics.gutter)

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
                                title: folder.name, showsChevron: false,
                                isSelected: folder.id == (selection ?? center.connection?.defaultFolder)?.id
                            ) {
                                selection = folder
                                dismiss()
                            }
                        }
                    }
                }
            }
        }
        .task { _ = await center.loadDriveFolders() }
    }
}

/// Bulk export mode selector in Google Sans Flex: a two-segment bar when both labels fit on one
/// line, falling back to two selectable rows at larger Dynamic Type sizes so neither label clips.
private struct DriveModePicker: View {

    @Binding var selection: ExportRequest.BulkMode

    @Environment(\.murmurTheme) private var theme

    private let modes: [(mode: ExportRequest.BulkMode, title: String)] = [
        (.mirror, DriveExportText.modeMirror),
        (.map, DriveExportText.modeMap),
    ]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            horizontalBar
            verticalRows
        }
    }

    private var horizontalBar: some View {
        HStack(spacing: 4) {
            ForEach(modes, id: \.mode) { item in
                let isSelected = selection == item.mode
                Button {
                    selection = item.mode
                } label: {
                    Text(item.title)
                        .murmurText(isSelected ? .segmentSelected : .segment)
                        .foregroundStyle(isSelected ? theme.palette.onAccent : theme.palette.ink)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(
                            isSelected ? theme.palette.accent : Color.clear,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(4)
        .background(
            theme.palette.groundRaised,
            in: RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        )
        .padding(.horizontal, theme.metrics.gutter)
    }

    private var verticalRows: some View {
        GroupSurface {
            ForEach(Array(modes.enumerated()), id: \.element.mode) { index, item in
                if index > 0 { DriveRowDivider() }
                DriveRow(title: item.title, showsChevron: false, isSelected: selection == item.mode) {
                    selection = item.mode
                }
            }
        }
    }
}
