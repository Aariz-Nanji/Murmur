import MurmurKit
import SwiftUI

/// An export's progress: named stages and counts, never a percentage, as notes are shown.
///
/// The same text as the iPhone's progress screen: "Exporting to Google Drive", "37 of 214" and
/// the four-part counts line, then, once finished, "Open in Drive", the "Couldn't export" list with
/// "Try these again", and a collapsed "Skipped (n)" list. A run paused because Google refused the
/// key says so and offers "Connect again".
struct ExportProgressSheet: View {
    @Bindable var model: DriveSettingsModel
    let onClose: () -> Void

    @State private var showsSkipped = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let progress = model.progress {
                content(progress)
            } else {
                Text(verbatim: DriveExportText.finished)
                    .font(.headline)
            }

            if let notice = model.notice {
                Label { Text(verbatim: notice) } icon: { Image(systemName: "exclamationmark.triangle") }
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                if model.progress?.isActive == true {
                    Button(DriveExportText.stopExport) { Task { await model.cancelExport() } }
                        .disabled(model.isWorking)
                }
                Spacer()
                Button(DriveExportText.close, action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 480)
        .frame(minHeight: 260, alignment: .top)
    }

    @ViewBuilder
    private func content(_ progress: DriveSettingsModel.Progress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: heading(progress))
                .font(.headline)
            Text(verbatim: DriveExportText.statusLabel(for: progress.status))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)

        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: progress.progressTitle)
                .font(.system(size: 28, weight: .semibold))
                .monospacedDigit()
            Text(verbatim: progress.countsLine)
                .font(.callout)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)

        if progress.isPausedForReconnect {
            Text(verbatim: DriveExportText.message(for: .needsReconnect))
                .fixedSize(horizontal: false, vertical: true)
            Button(DriveExportText.connectAgain) { Task { await model.connect() } }
                .buttonStyle(.borderedProminent)
                .disabled(model.isWorking)
        } else if let error = progress.error {
            Text(verbatim: DriveExportText.display(error))
                .fixedSize(horizontal: false, vertical: true)
        }

        if progress.isActive {
            Text(verbatim: DriveExportText.progressFootnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if let destination = progress.destination {
            Link(DriveExportText.openInDrive, destination: destination.url)
        }

        if !progress.failed.isEmpty {
            failedList(progress)
        }
        if !progress.skipped.isEmpty {
            DisclosureGroup(isExpanded: $showsSkipped) {
                itemRows(progress.skipped)
            } label: {
                Text(verbatim: DriveExportText.skippedHeading(count: progress.skipped.count))
            }
        }
    }

    private func heading(_ progress: DriveSettingsModel.Progress) -> String {
        switch progress.scope {
        case .all: return DriveExportText.progressHeading
        case .folder(let name): return DriveExportText.folderProgressHeading(name)
        }
    }

    @ViewBuilder
    private func failedList(_ progress: DriveSettingsModel.Progress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: DriveExportText.couldntExportHeading)
                .font(.subheadline.weight(.semibold))
            itemRows(progress.failed)
            if !progress.isActive {
                Button(DriveExportText.tryTheseAgain) { Task { await model.retryFailed() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isWorking)
            }
        }
    }

    /// A short list as it is; a long one scrolls, so the buttons below stay on screen.
    @ViewBuilder
    private func itemRows(_ items: [ExportItemSummary]) -> some View {
        let rows = VStack(alignment: .leading, spacing: 10) {
            ForEach(items) { item in
                ExportItemRow(item: item)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if items.count <= 4 {
            rows
        } else {
            ScrollView { rows }.frame(height: 180)
        }
    }
}

/// One failed or skipped lecture: its title, a dark chip with the short label, and the sentence.
struct ExportItemRow: View {
    let item: ExportItemSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(verbatim: item.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                if let code = item.error?.code {
                    DriveChip(text: DriveExportText.shortLabel(for: code))
                }
            }
            if let error = item.error {
                Text(verbatim: DriveExportText.display(error))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The state chip: failure is said in words on a dark chip, as for notes. No new hue; the chip is
/// the primary ink, so it reads in both appearances.
struct DriveChip: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(Color(nsColor: .textBackgroundColor))
            .background(Capsule().fill(Color.primary.opacity(0.85)))
    }
}
