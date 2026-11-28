import MurmurKit
import SwiftUI

/// The Library toolbar's "Export": one lecture, as a popover anchored to the button.
///
/// "Into: Maths (Drive)" defaults to the folder's pairing, then the default folder, and "Change…"
/// offers the Picker or any folder Murmur knows. The "In Drive" line says where the lecture
/// already is; exporting it again to the same folder updates that Doc in place, and the popover
/// says so. It stays open on completion with the result and the refreshed "In Drive" line, rather
/// than closing as the iPhone's sheet does: the Mac has no line under the title to land on.
struct SingleExportPopover: View {
    @Bindable var drive: DriveSettingsModel
    let library: LibraryModel
    let captureId: String
    let title: String

    /// Nil means the lecture's own default.
    @State private var destination: DriveFolderRef?
    @State private var includeTranscript = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: title)
                .font(.headline)
                .lineLimit(2)

            inDriveLine

            if drive.canExport {
                DestinationRow(
                    model: drive, destination: $destination,
                    fallback: drive.defaultDestination(forFolderId: library.selectedFolderId)
                )
                Toggle(DriveExportText.includeTranscripts, isOn: $includeTranscript)
                Text(DriveExportText.reExportReplacesEdits)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                result
                HStack {
                    Spacer()
                    Button(exportTitle) { start() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunning || drive.isWorking)
                }
            } else {
                DriveNotReadyNotice(model: drive)
            }
        }
        .padding(16)
        .frame(width: 340)
        .task {
            drive.resetSingleExport()
            await drive.refresh()
            await library.refreshExportLocations()
        }
        .onChange(of: drive.singleExport) { _, new in
            if case .finished = new { Task { await library.refreshExportLocations() } }
        }
    }

    @ViewBuilder
    private var inDriveLine: some View {
        if let locations = library.exportLocations.value,
           let line = DriveExportText.inDriveLine(folderNames: locations.map(\.folderName)) {
            HStack(spacing: 6) {
                Text(verbatim: line)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let first = locations.first {
                    Link(DriveExportText.open, destination: first.docUrl)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var result: some View {
        switch drive.singleExport {
        case .idle:
            EmptyView()
        case .running(let run):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(verbatim: DriveExportText.statusLabel(for: run.status))
            }
            .accessibilityElement(children: .combine)
        case .finished(let item):
            HStack(spacing: 6) {
                Text(verbatim: item?.outcome.map(DriveExportText.outcomeLabel) ?? DriveExportText.finished)
                if let url = item?.docUrl {
                    Link(DriveExportText.open, destination: url)
                }
            }
            .accessibilityElement(children: .combine)
        case .failed(let sentence):
            Text(verbatim: sentence)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var isRunning: Bool {
        if case .running = drive.singleExport { return true }
        return false
    }

    private var exportTitle: String {
        if case .failed = drive.singleExport { return DriveExportText.tryAgain }
        return DriveExportText.exportAction
    }

    private func start() {
        Task {
            await drive.startSingleExport(
                captureId: captureId, destination: destination, includeTranscript: includeTranscript
            )
        }
    }
}
