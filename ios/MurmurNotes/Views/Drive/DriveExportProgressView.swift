import MurmurKit
import SwiftUI

/// A run's progress: "Exporting to Google Drive", "37 of 214", and the four-part count line.
///
/// Words carry the state and there is no percentage, matching the notes pipeline's "named stages,
/// no percentage" ruling. When the run ends it says "Finished", offers "Open in Drive", lists
/// what couldn't be exported (title, a dark chip, the sentence) with "Try these again", and keeps
/// what was skipped in a collapsed list. A run paused on a lost connection says so and offers
/// "Connect again"; the server carries on from where it stopped once the same account is back.
///
/// The summary comes from `DriveExportCenter`, which follows the run through the shared
/// `ExportProgressDriver`, so this sheet can be closed and reopened without losing its place.
struct DriveExportProgressView: View {

    let runId: String

    @Environment(\.murmurTheme) private var theme
    @Environment(\.openURL) private var openURL

    private let center = DriveExportCenter.shared

    @State private var failed: [ExportItemSummary] = []
    @State private var skipped: [ExportItemSummary] = []
    @State private var showsSkipped = false
    @State private var error: String?
    @State private var isRetrying = false

    /// One source for every screen: the center publishes the cancel and its reconciled end.
    private var run: ExportRunSummary? { center.runs[runId] }
    /// True from Stop until the server has nothing left being written for this run.
    private var isStopping: Bool { center.stopping.contains(runId) }
    private var stopOutcome: DriveStopLogic.Settlement? { center.stopOutcomes[runId] }

    private var headingTitle: String {
        guard !isStopping else { return DriveExportText.progressHeading }
        switch run?.status {
        case .finished: return "Export finished"
        case .cancelled: return "Export stopped"
        case .failed: return "Export failed"
        default: return DriveExportText.progressHeading
        }
    }

    var body: some View {
        DriveSheetBody(
            title: headingTitle,
            subtitle: isStopping ? DriveStopLogic.stopping : run.map { DriveExportText.statusLabel(for: $0.status) }
        ) {
            if let run {
                counts(run)
                if isStopping {
                    stoppingState
                } else {
                    state(run)
                }
                if !failed.isEmpty { failures(run) }
                if run.counts.skipped > 0 { skippedList(run) }
                if let error { DriveErrorNote(text: error) }
                if run.isActive && !isStopping { GroupFootnote(DriveExportText.progressFootnote) }
            } else if let error {
                DriveErrorNote(text: error)
            } else {
                ProgressView()
                    .tint(theme.palette.inkMuted)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityLabel(DriveExportText.progressHeading)
            }
        }
        .task {
            center.follow(runId: runId)
            await loadFailures()
        }
        // New failures arrive while the run is going; the list is re-read when the count moves,
        // and once more when the run stops.
        .task(id: run?.counts.failed) { await loadFailures() }
        .task(id: run?.isActive) { if run?.isActive == false { await loadFailures() } }
    }

    // MARK: - Counts

    private func counts(_ run: ExportRunSummary) -> some View {
        GroupSurface {
            VStack(alignment: .leading, spacing: 8) {
                Text(DriveExportText.progressTitle(for: run.counts))
                    .murmurText(.title)
                    .foregroundStyle(theme.palette.ink)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                if let summaryLine = nonZeroCountsLine(run.counts) {
                    Text(summaryLine)
                        .murmurText(.captionMutedTabular)
                        .foregroundStyle(theme.palette.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
        }
    }

    // MARK: - What the run is doing

    @ViewBuilder
    private func state(_ run: ExportRunSummary) -> some View {
        switch run.status {
        case .pausedReconnect:
            GroupSurface {
                VStack(alignment: .leading, spacing: 10) {
                    DriveStateChip(text: DriveExportText.needsReconnectChip)
                    Text(run.error.map(DriveExportText.display) ?? DriveExportText.message(for: .needsReconnect))
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
                .accessibilityElement(children: .combine)
            }
            WideAccentButton(
                title: DriveExportText.connectAgain, systemImage: "arrow.clockwise",
                isDisabled: center.isBusy
            ) {
                Task {
                    error = await center.connect()
                    // Reconnecting the same account moves the run back to running on the server.
                    center.follow(runId: runId)
                }
            }
            .accessibilityHint(DriveExportText.opensGoogleHint)
            .padding(.horizontal, theme.metrics.gutter)
            // A paused run still holds the one bulk export; it can be let go without reconnecting.
            stopButton(run)

        case .failed:
            // A run-level stop: the destination is gone, not writable, or Drive is full.
            GroupSurface {
                VStack(alignment: .leading, spacing: 10) {
                    if let code = run.error?.code {
                        DriveStateChip(text: DriveExportText.shortLabel(for: code))
                    }
                    Text(run.error.map(DriveExportText.display) ?? DriveExportText.message(for: .unknown))
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
                .accessibilityElement(children: .combine)
            }
            WideAccentButton(
                title: DriveExportText.tryAgain, systemImage: "arrow.clockwise", isDisabled: isRetrying
            ) {
                Task { await retry() }
            }
            .padding(.horizontal, theme.metrics.gutter)

        case .finished, .cancelled:
            if let outcome = stopOutcome {
                stoppedNote(outcome)
            } else if run.status == .cancelled {
                // Stopped elsewhere (the Mac, or an earlier visit): the same promise about Drive.
                GroupFootnote(DriveStopLogic.keptInDrive)
            }
            if let url = run.destination?.url {
                WideQuietButton(title: DriveExportText.openInDrive, systemImage: "arrow.up.right.square") {
                    openURL(url)
                }
                .padding(.horizontal, theme.metrics.gutter)
            }

        case .pending, .preparing, .running, .unknownValue:
            stopButton(run)
        }
    }

    /// Offered for every status that holds the run open on the server.
    @ViewBuilder
    private func stopButton(_ run: ExportRunSummary) -> some View {
        if DriveStopLogic.isCancellable(status: run.status.rawValue, isActive: run.isActive) {
            // A Stop that didn't take: the run is still going, and says so above the button.
            if stopOutcome == .notStopped, let line = DriveStopLogic.line(for: .notStopped) {
                GroupFootnote(line)
            }
            WideQuietButton(
                title: DriveExportText.stopExport, systemImage: "stop.fill", isDisabled: isStopping
            ) {
                Task { error = await center.cancel(runId: runId) }
            }
            .accessibilityHint(DriveStopLogic.keptInDrive)
            .padding(.horizontal, theme.metrics.gutter)
        }
    }

    /// Between Stop and the server's final word: no result yet, because the counts can still move.
    private var stoppingState: some View {
        GroupSurface {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ProgressView()
                    .tint(theme.palette.inkMuted)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(DriveStopLogic.stopping)
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.ink)
                    Text(DriveStopLogic.keptInDrive)
                        .murmurText(.captionMuted)
                        .foregroundStyle(theme.palette.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .accessibilityElement(children: .combine)
        }
    }

    /// How a stop from this phone ended, from the server's reconciled state.
    private func stoppedNote(_ outcome: DriveStopLogic.Settlement) -> some View {
        GroupSurface {
            VStack(alignment: .leading, spacing: 6) {
                if let line = DriveStopLogic.line(for: outcome) {
                    Text(line)
                        .murmurText(.row)
                        .foregroundStyle(theme.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(DriveStopLogic.keptInDrive)
                    .murmurText(.captionMuted)
                    .foregroundStyle(theme.palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Couldn't export

    private func failures(_ run: ExportRunSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupLabel(DriveExportText.couldntExportHeading)
            GroupSurface {
                ForEach(Array(failed.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { DriveRowDivider() }
                    DriveItemRow(item: item)
                }
            }
            // Offered once the run has stopped. While it is going, a failed item that can be
            // retried is already being retried by the server with backoff.
            if !run.isActive {
                WideAccentButton(
                    title: DriveExportText.tryTheseAgain, systemImage: "arrow.clockwise",
                    isDisabled: isRetrying
                ) {
                    Task { await retry() }
                }
                .padding(.horizontal, theme.metrics.gutter)
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Skipped

    private func skippedList(_ run: ExportRunSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupSurface {
                Button {
                    showsSkipped.toggle()
                    if showsSkipped && skipped.isEmpty { Task { await loadSkipped() } }
                } label: {
                    HStack(spacing: 12) {
                        Text(DriveExportText.skippedHeading(count: run.counts.skipped))
                            .murmurText(.row)
                            .foregroundStyle(theme.palette.ink)
                        Spacer(minLength: 8)
                        Image(systemName: showsSkipped ? "chevron.up" : "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.palette.inkMuted)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsSkipped ? DriveExportText.expanded : DriveExportText.collapsed)

                if showsSkipped {
                    ForEach(skipped) { item in
                        DriveRowDivider()
                        DriveItemRow(item: item)
                    }
                }
            }
        }
    }

    // MARK: - Loading and retrying

    private func loadFailures() async {
        guard (run?.counts.failed ?? 1) > 0 else {
            failed = []
            return
        }
        do {
            failed = try await center.detail(runId: runId, items: .failed)?.items.filter { $0.status == .failed } ?? []
        } catch {
            self.error = DriveErrorText.describe(error)
        }
    }

    private func loadSkipped() async {
        do {
            skipped = try await center.detail(runId: runId, items: .skipped)?.items ?? []
        } catch {
            self.error = DriveErrorText.describe(error)
        }
    }

    private func retry() async {
        isRetrying = true
        defer { isRetrying = false }
        error = await center.retry(runId: runId)
        if error == nil { failed = [] }
    }

    /// Only categories with non-zero counts, so a run that just started doesn't print four zeros.
    private func nonZeroCountsLine(_ counts: ExportRunSummary.Counts) -> String? {
        let written = max(0, counts.done - counts.unchanged)
        var parts: [String] = []
        if written > 0 { parts.append("Done \(written)") }
        if counts.unchanged > 0 { parts.append("Unchanged \(counts.unchanged)") }
        if counts.skipped > 0 { parts.append("Skipped \(counts.skipped)") }
        if counts.failed > 0 { parts.append("Failed \(counts.failed)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// One lecture that failed or was skipped: its title, a dark chip with the short label, and the
/// sentence.
struct DriveItemRow: View {

    let item: ExportItemSummary

    @Environment(\.murmurTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(item.title)
                    .murmurText(.row)
                    .foregroundStyle(theme.palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let code = item.error?.code {
                    DriveStateChip(text: DriveExportText.shortLabel(for: code))
                }
            }
            if let error = item.error {
                Text(DriveExportText.display(error))
                    .murmurText(.microMuted)
                    .foregroundStyle(theme.palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
