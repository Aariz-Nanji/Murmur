import MurmurKit
import SwiftUI

/// "Export all lectures": mirror or map, the destination, the transcript toggle, and the button.
/// The sheet turns into the progress sheet once the export has started, as on the iPhone.
///
/// Opened from Settings → Drive, from the menu command "Export All to Google Drive…" (on the
/// Library window), and reopened as progress from the sidebar footer.
struct DriveExportFlow: View {
    @Bindable var model: DriveSettingsModel
    /// The number of lectures, when the caller honestly knows it. Nil words the button without
    /// a count rather than inventing one.
    let lectureCount: Int?
    var startsWithProgress = false
    let onClose: () -> Void

    @State private var showsProgress = false

    var body: some View {
        Group {
            if showsProgress || startsWithProgress {
                ExportProgressSheet(model: model, onClose: close)
            } else {
                DriveExportSheet(model: model, lectureCount: lectureCount, onStarted: {
                    showsProgress = true
                }, onCancel: onClose)
            }
        }
        .task { await model.refresh() }
    }

    private func close() {
        model.dismissProgress()
        onClose()
    }
}

struct DriveExportSheet: View {
    @Bindable var model: DriveSettingsModel
    let lectureCount: Int?
    let onStarted: () -> Void
    let onCancel: () -> Void

    @State private var mode: ExportRequest.BulkMode
    /// Nil means the default folder.
    @State private var destination: DriveFolderRef?
    @State private var unmapped: ExportRequest.Unmapped = .default
    @State private var includeTranscript = false

    init(
        model: DriveSettingsModel, lectureCount: Int?, mode: ExportRequest.BulkMode = .mirror,
        onStarted: @escaping () -> Void, onCancel: @escaping () -> Void
    ) {
        self.model = model
        self.lectureCount = lectureCount
        self._mode = State(initialValue: mode)
        self.onStarted = onStarted
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                if model.canExport {
                    options
                } else {
                    Section { DriveNotReadyNotice(model: model) }
                }
                if let notice = model.notice {
                    Section {
                        Label { Text(verbatim: notice) } icon: { Image(systemName: "exclamationmark.triangle") }
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button(DriveExportText.cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(primaryTitle) { start() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canExport || model.isWorking)
            }
            .padding(16)
        }
        .frame(width: 520, height: mode == .map ? 620 : 320)
    }

    private var destinationName: String {
        (destination ?? model.defaultFolder)?.name ?? ""
    }

    private var primaryTitle: String {
        lectureCount.map { DriveExportText.exportButton(count: $0) } ?? DriveExportText.exportAllLectures
    }

    @ViewBuilder
    private var options: some View {
        Section {
            Picker(DriveExportText.modeLabel, selection: $mode) {
                Text(verbatim: DriveExportText.modeMirror).tag(ExportRequest.BulkMode.mirror)
                Text(verbatim: DriveExportText.modeMap).tag(ExportRequest.BulkMode.map)
            }
            .pickerStyle(.segmented)

            DestinationRow(model: model, destination: $destination)
        }

        if mode == .map {
            Section(DriveExportText.foldersInDrive) {
                FolderMappingTable(
                    model: model, destinationName: destinationName,
                    unpairedLine: { folder in unpairedLine(for: folder) }
                )
                Text(verbatim: DriveExportText.unfiledLine(defaultFolderName: destinationName))
                    .foregroundStyle(.secondary)
                Picker(DriveExportText.unpairedFoldersHeading, selection: $unmapped) {
                    Text(verbatim: DriveExportText.putInChoice(defaultFolderName: destinationName))
                        .tag(ExportRequest.Unmapped.default)
                    Text(DriveExportText.createFolderForEach).tag(ExportRequest.Unmapped.create)
                    Text(verbatim: DriveExportText.dontExportChoice).tag(ExportRequest.Unmapped.skip)
                }
            }
        }

        Section {
            Toggle(DriveExportText.includeTranscripts, isOn: $includeTranscript)
            Text(DriveExportText.reExportReplacesEdits)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func unpairedLine(for folder: Folder) -> String {
        switch unmapped {
        case .default: return DriveExportText.unpairedLine(defaultFolderName: destinationName)
        case .create:
            return DriveExportText.createFolderChoice(folderName: folder.name, in: destinationName)
        case .skip: return DriveExportText.dontExportChoice
        }
    }

    private func start() {
        Task {
            await model.startExportAll(
                mode: mode, destination: destination, unmapped: unmapped,
                includeTranscript: includeTranscript
            )
            if model.progress != nil { onStarted() }
        }
    }
}

/// "Into: Murmur Notes", with "Change…": the Picker, or any Drive folder Murmur already knows.
struct DestinationRow: View {
    @Bindable var model: DriveSettingsModel
    /// Nil means the default (or, for one lecture, the caller's own default).
    @Binding var destination: DriveFolderRef?
    var fallback: DriveFolderRef?

    var body: some View {
        LabeledContent {
            Menu(DriveExportText.changeEllipsis) {
                Button(DriveExportText.chooseDriveFolder) {
                    Task {
                        if let picked = await model.pickDestination() { destination = picked }
                    }
                }
                if !model.driveFolders.isEmpty {
                    Section(DriveExportText.knownFoldersHeading) {
                        ForEach(model.driveFolders) { folder in
                            Button { destination = folder } label: { Text(verbatim: folder.name) }
                        }
                    }
                }
            }
            .fixedSize()
            .disabled(model.isWorking)
            .accessibilityLabel(DriveExportText.changeEllipsis)
        } label: {
            Text(verbatim: DriveExportText.intoLine(name))
        }
        .accessibilityElement(children: .contain)
    }

    private var name: String {
        (destination ?? fallback ?? model.defaultFolder)?.name ?? ""
    }
}

/// "Export Folder to Google Drive…" from the Library sidebar: where it goes, the transcript
/// toggle, and the button. Each lecture goes where exporting it on its own would put it: the
/// folder's pairing, then the default folder.
struct FolderExportSheet: View {
    @Bindable var model: DriveSettingsModel
    let folder: Folder
    let onClose: () -> Void

    @State private var includeTranscript = false
    @State private var started = false

    var body: some View {
        if started {
            ExportProgressSheet(model: model) {
                model.dismissProgress()
                onClose()
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                Text(verbatim: folder.name)
                    .font(.headline)
                if model.canExport {
                    Text(verbatim: DriveExportText.intoLine(
                        model.defaultDestination(forFolderId: folder.id)?.name ?? ""
                    ))
                    Toggle(DriveExportText.includeTranscripts, isOn: $includeTranscript)
                    Text(DriveExportText.reExportReplacesEdits)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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
                    Button(DriveExportText.cancel, action: onClose)
                        .keyboardShortcut(.cancelAction)
                    Button(DriveExportText.exportButton(count: folder.captureCount)) {
                        Task {
                            await model.startExportFolder(folder, includeTranscript: includeTranscript)
                            if model.progress != nil { started = true }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canExport || model.isWorking)
                }
            }
            .padding(24)
            .frame(width: 460)
            .task { await model.refresh() }
        }
    }
}
