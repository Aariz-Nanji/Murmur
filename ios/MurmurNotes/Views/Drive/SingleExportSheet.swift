import MurmurKit
import SwiftUI

/// Export one lecture: "Into: Maths (Drive) ›", the transcript toggle, and "Export".
///
/// The destination starts as the server would choose it (the folder's pairing, then the default
/// folder) and can be changed to any folder for this export alone. Exporting to a folder the
/// lecture is already in updates that same Doc, and the sheet says so before the tap.
///
/// It closes on success, and the lecture's screen re-reads its "In Drive" line. A failure stays
/// open with the sentence and "Try again".
struct SingleExportSheet: View {

    let captureId: String
    /// The lecture's Murmur folder, for its pairing.
    let folderId: String?
    /// Where the lecture already is, from `GET /api/captures/:id/exports`.
    let existing: [CaptureExportLocation]
    let onFinished: () -> Void
    /// The lecture has a transcript but no notes. The server exports such a lecture only with
    /// its transcript, so the transcript is always included and the switch is not offered.
    var transcriptOnly: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme

    private let center = DriveExportCenter.shared

    /// Nil until the person changes it: the server then picks pairing, then default.
    @State private var override: DriveFolderRef?
    @State private var includeTranscript = false
    @State private var isChoosingDestination = false
    @State private var runId: String?
    @State private var problem: ExportError?
    @State private var error: String?
    @State private var isStarting = false

    private var run: ExportRunSummary? { runId.flatMap { center.runs[$0] } }

    private var destination: DriveFolderRef? {
        override ?? center.mapping(for: folderId)?.driveFolder ?? center.connection?.defaultFolder
    }

    private var isAlreadyThere: Bool {
        guard let destination else { return false }
        return existing.contains { $0.driveFolderId == destination.driveFolderId }
    }

    var body: some View {
        DriveSheetBody(title: DriveExportText.exportToDriveMenuItem) {
            DriveConnectionGate {
                form
            }
        }
        .task {
            if center.availability != .ready { await center.refresh() }
            _ = await center.loadDriveFolders()
        }
        .task(id: run?.isActive) { await settle() }
        .sheet(isPresented: $isChoosingDestination) {
            DriveDestinationSheet(selection: $override)
        }
    }

    @ViewBuilder
    private var form: some View {
        GroupSurface {
            DriveRow(
                title: DriveExportText.intoLine(destination?.name ?? DriveExportText.chooseDriveFolder),
                value: DriveExportText.changeEllipsis,
                showsChevron: true
            ) { isChoosingDestination = true }
            if !transcriptOnly {
                DriveRowDivider()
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
        }
        .disabled(run?.isActive == true)

        if transcriptOnly {
            GroupFootnote("This lecture has no notes, so its transcript is exported.")
        }

        if isAlreadyThere {
            GroupFootnote(DriveExportText.singleUpdatesInPlace)
        }

        if let run, run.isActive {
            HStack(spacing: 10) {
                ProgressView().tint(theme.palette.inkMuted)
                Text(DriveExportText.statusLabel(for: run.status))
                    .murmurText(.row)
                    .foregroundStyle(theme.palette.ink)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityElement(children: .combine)
        } else if let problem {
            GroupSurface {
                VStack(alignment: .leading, spacing: 8) {
                    DriveStateChip(text: DriveExportText.shortLabel(for: problem.code))
                    Text(DriveExportText.display(problem))
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
                .accessibilityElement(children: .combine)
            }
            WideAccentButton(
                title: run?.status == .pausedReconnect ? DriveExportText.connectAgain : DriveExportText.tryAgain,
                systemImage: "arrow.clockwise", isDisabled: isStarting
            ) {
                Task { await retry() }
            }
            .padding(.horizontal, theme.metrics.gutter)
        } else {
            WideAccentButton(
                title: DriveExportText.exportAction, systemImage: "square.and.arrow.up",
                isDisabled: isStarting || destination == nil
            ) {
                Task { await start() }
            }
            .padding(.horizontal, theme.metrics.gutter)
        }

        if let error {
            DriveErrorNote(text: error)
        }
    }

    // MARK: - Actions

    private func start() async {
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        error = nil
        problem = nil
        let request = ExportRequest.single(
            captureId: captureId, destination: override?.id, includeTranscript: includeTranscript || transcriptOnly
        )
        switch await center.start(request) {
        case .success(let id): runId = id
        case .failure(.needsDefaultFolder): isChoosingDestination = true
        case .failure(.message(let sentence)): error = sentence
        }
    }

    /// A failed run or item is retried in the same run, so the Doc it may have made is reused.
    private func retry() async {
        guard let runId else { return await start() }
        isStarting = true
        defer { isStarting = false }
        if run?.status == .pausedReconnect {
            // Nothing to retry until the account is back; reconnecting resumes the run itself.
            error = await center.connect()
            if error == nil { problem = nil }
            center.follow(runId: runId)
            return
        }
        problem = nil
        error = await center.retry(runId: runId)
    }

    /// The run stopped: close on success, otherwise say why.
    private func settle() async {
        guard let runId, let run, !run.isActive else { return }
        if run.status == .pausedReconnect || run.status == .failed {
            problem = run.error ?? ExportError(code: .unknown, message: "")
            return
        }
        if run.counts.failed > 0 || run.counts.skipped > 0 {
            let filter: ExportItemFilter = run.counts.failed > 0 ? .failed : .skipped
            let item = try? await center.detail(runId: runId, items: filter)?.items.first
            problem = item?.error ?? ExportError(code: .unknown, message: "")
            return
        }
        onFinished()
        dismiss()
    }
}
