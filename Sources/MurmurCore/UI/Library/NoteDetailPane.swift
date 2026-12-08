import MurmurKit
import SwiftUI

/// The reading pane in Design D: a dark page beside the card column, with a 64pt toolbar row
/// (Note | Transcript, Regenerate, Export, Close) and the note at a 680pt measure.
///
/// Everything drawn here that came from the server uses `Text(verbatim:)`. The transcript
/// especially: it is the one string in this product that a stranger's voice can reach, and
/// `Text(_:)` would read it as markdown.
struct ReadingPane<ExportControl: View>: View {

    let detail: Load<CaptureDetail>
    /// Nil for an unfiled lecture, and while the folder list has not arrived.
    let folderName: String?
    let tint: FolderTint
    let isShowingTranscript: Bool
    let transcript: TranscriptAvailability
    let canRegenerate: Bool
    /// A version is on its way: the Regenerate button says so instead of firing twice.
    let isWritingNotes: Bool
    /// What the last Regenerate press had to say, if anything.
    let regenerationNote: String?

    let onShowTranscript: (Bool) -> Void
    let onRegenerate: () -> Void
    let onRetry: () -> Void
    let onConnect: () -> Void
    let onClose: () -> Void
    @ViewBuilder let exportControl: () -> ExportControl

    let now = Date()

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            ScrollView {
                page
                    .frame(maxWidth: LibraryMetrics.readingMeasure, alignment: .leading)
                    .padding(.horizontal, LibraryMetrics.readingMargin)
                    .padding(.top, 20)
                    .padding(.bottom, 56)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(LibraryPalette.charcoal)
    }

    // MARK: - Toolbar

    /// Stays put whichever of the note and the transcript is showing.
    ///
    /// Aligned to the reading column's 56pt margin when there is room, and to a 20pt one when the
    /// window is near its minimum, so no control is ever squeezed into wrapping its own title.
    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            toolbarRow.padding(.horizontal, LibraryMetrics.readingMargin)
            toolbarRow.padding(.horizontal, 20)
        }
        .frame(height: LibraryMetrics.toolbarHeight)
    }

    private var toolbarRow: some View {
        HStack(spacing: 8) {
            LibrarySegmentedControl(
                segments: [
                    .init(id: 0, title: LibraryStateText.noteTab),
                    // Disabled with a reason, never hidden: "still syncing" and "there isn't
                    // one" are different answers to the same click.
                    .init(
                        id: 1, title: LibraryStateText.transcriptTab,
                        isEnabled: transcript.isAvailable,
                        help: transcript.reason ?? "Read the transcript instead of the note"
                    ),
                ],
                selection: isShowingTranscript ? 1 : 0,
                onSelect: { onShowTranscript($0 == 1) }
            )
            .fixedSize()

            Spacer(minLength: 12)

            PastelButton(
                LibraryStateText.regenerateTitle(
                    isRunning: isWritingNotes, hasNotes: detail.value?.hasNotes ?? true),
                action: onRegenerate
            )
            .pastelButton(.secondary)
            .disabled(!canRegenerate || isWritingNotes)
            .fixedSize()
            .help(regenerationNote ?? (isWritingNotes
                ? "A set of notes is already being written for this lecture"
                : "Ask for a new set of notes"))

            exportControl().fixedSize()

            LibraryIconButton(systemImage: "xmark", help: "Close this lecture", action: onClose)
                .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - Page by load state

    @ViewBuilder
    private var page: some View {
        switch detail {
        case .idle, .loading:
            loading
        case .failed(let failure):
            let words = LibraryStateText.lectureFailure(
                message: failure, isNotConnected: LibraryModel.isNotConnected(failure))
            LibraryBanner(
                systemImage: words.kind == .notConnected ? "link" : "exclamationmark.triangle",
                title: words.title,
                message: words.body,
                primary: LibraryBanner.Action(
                    title: words.action,
                    // Retries the one pane that failed; the sidebar and the cards keep what
                    // they have.
                    perform: words.kind == .notConnected ? onConnect : onRetry
                )
            )
            .padding(.top, 12)
        case .loaded(let detail):
            VStack(alignment: .leading, spacing: 0) {
                header(detail)
                noteOrTranscript(for: detail).padding(.top, 28)
            }
        }
    }

    /// The page's shape while it loads: a title, a meta line, a few paragraphs. No shimmer.
    private var loading: some View {
        VStack(alignment: .leading, spacing: 14) {
            block(width: 420, height: 38)
            block(width: 220, height: 18)
            Spacer().frame(height: 14)
            ForEach(Array([1.0, 0.96, 0.88, 1.0, 0.72].enumerated()), id: \.offset) { _, fraction in
                GeometryReader { proxy in
                    block(width: proxy.size.width * fraction, height: 16)
                }
                .frame(height: 16)
            }
        }
        .padding(.top, 12)
        .accessibilityElement()
        .accessibilityLabel("Opening this lecture")
    }

    private func block(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(LibraryPalette.raised)
            .frame(width: width, height: height)
    }

    // MARK: - Header

    private func header(_ detail: CaptureDetail) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: detail.title)
                .libraryText(LibraryType.readingTitle)
                .foregroundStyle(LibraryPalette.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            HStack(alignment: .center, spacing: 10) {
                // The folder is printed as well as coloured: colour is never the only carrier.
                Text(verbatim: folderName ?? LibraryStateText.unfiled)
                    .libraryText(LibraryType.label)
                    .foregroundStyle(LibraryPalette.inkOnCard)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: LibraryMetrics.radiusChip, style: .continuous)
                            .fill(LibraryPalette.fill(tint))
                    )
                // No "recorded on this Mac": `CaptureDetail` has a `type` and no `source`, and
                // the clause is dropped rather than guessed.
                Text(verbatim: "\(CardMetaText.stamp(for: detail.startedAt, now: now)) · \(CaptureCardText.duration(seconds: detail.durationSeconds))")
                    .libraryText(LibraryType.readingMeta)
                    .foregroundStyle(LibraryPalette.textFaint)
                    .lineLimit(1)
            }

            if let line = statusLine(detail) {
                Text(verbatim: line)
                    .libraryText(LibraryType.statusLine)
                    .foregroundStyle(LibraryPalette.fill(tint))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// What Regenerate last said, or that a new version is on its way while the old notes stay.
    private func statusLine(_ detail: CaptureDetail) -> String? {
        if let regenerationNote { return regenerationNote }
        if detail.status == "generating", hasReadableNotes(detail) {
            return CaptureBadge.of(summary(of: detail))?.label
        }
        return nil
    }

    // MARK: - Body

    @ViewBuilder
    private func noteOrTranscript(for detail: CaptureDetail) -> some View {
        if isShowingTranscript {
            // Same column, same header, same toolbar. The toggle is the model's, so the control
            // and this view cannot disagree about which is showing.
            transcriptText(detail)
        } else if let sections = detail.latestNotes?.sections, !sections.isEmpty {
            VStack(alignment: .leading, spacing: 28) {
                if let failure = detail.noteFailure, !failure.isEmpty {
                    failureBanner(failure, detail: detail, hasNotes: true)
                }
                // `inReadingOrder` is `SectionCatalogue`'s order, shared with the phone and
                // pinned by `NoteSectionOrderTests`. It is not this view's business.
                ForEach(Array(sections.inReadingOrder.enumerated()), id: \.offset) { _, section in
                    NoteSectionView(section, tint: tint)
                }
                marks(detail.bookmarks)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // No notes: say why, then the transcript if it has arrived, so there is something
            // to read while the notes are written.
            VStack(alignment: .leading, spacing: 28) {
                if let failure = detail.noteFailure, !failure.isEmpty {
                    failureBanner(failure, detail: detail, hasNotes: false)
                } else {
                    notesPending(detail)
                }
                if detail.transcript != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeading(LibraryStateText.transcriptHeading)
                        transcriptText(detail)
                    }
                }
                marks(detail.bookmarks)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func transcriptText(_ detail: CaptureDetail) -> some View {
        Text(verbatim: detail.transcript?.fullText ?? "")
            .libraryText(LibraryType.body)
            .foregroundStyle(LibraryPalette.textBody)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The card language, at page width: a dashed outline in the folder's pastel naming the step,
    /// with the four stage segments. A lecture that is not on its way gets the plain sentence.
    @ViewBuilder
    private func notesPending(_ detail: CaptureDetail) -> some View {
        if let strip = StageStrip.of(summary(of: detail)), strip.activeStage != nil,
           !strip.stages.contains(.failed) {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: strip.words)
                    .libraryText(LibraryType.progressTitle)
                    .foregroundStyle(LibraryPalette.fill(tint))
                LectureStageStrip(strip: strip, tint: tint)
                HStack(spacing: LibraryMetrics.stageGap) {
                    ForEach(PipelineStage.allCases, id: \.rawValue) { stage in
                        Text(verbatim: stage.label)
                            .libraryText(LibraryType.cardMetaNarrow)
                            .foregroundStyle(
                                stage == strip.activeStage
                                    ? LibraryPalette.textPrimary : LibraryPalette.textQuiet)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .accessibilityHidden(true)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                    .strokeBorder(
                        LibraryPalette.fill(tint),
                        style: StrokeStyle(lineWidth: LibraryMetrics.outlineWidth, dash: LibraryMetrics.dash)
                    )
            )
        } else {
            // Also what a note whose every section was malformed falls into: "nothing to show"
            // and "nothing yet" are the same screen.
            Text(verbatim: LibraryStateText.notesNotWritten)
                .libraryText(LibraryType.body)
                .foregroundStyle(LibraryPalette.textSecondary)
        }
    }

    /// Why the last attempt to write notes gave up, above whatever notes were kept.
    ///
    /// The reason is safe to draw: the server derives it from a closed set and it is never the
    /// operator-facing job error.
    private func failureBanner(_ failure: String, detail: CaptureDetail, hasNotes: Bool) -> some View {
        let words = LibraryStateText.noteFailure(
            reason: failure, hasNotes: hasNotes,
            keptNoteDate: detail.latestNotes?.generatedAt,
            hasTranscript: detail.transcript != nil
        )
        return LibraryBanner(
            title: words.title,
            message: words.body,
            primary: LibraryBanner.Action(title: LibraryStateText.retryAction, perform: onRegenerate),
            secondary: (hasNotes && transcript.isAvailable)
                ? LibraryBanner.Action(title: LibraryStateText.readTranscriptAction) { onShowTranscript(true) }
                : nil
        )
    }

    /// The moments marked while recording, as times and their optional words.
    @ViewBuilder
    private func marks(_ bookmarks: [CaptureBookmark]) -> some View {
        if !bookmarks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeading(bookmarks.count == 1 ? "1 mark" : "\(bookmarks.count) marks")
                ForEach(Array(bookmarks.enumerated()), id: \.offset) { _, bookmark in
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(verbatim: MarkListText.timestamp(atMs: bookmark.atMs))
                            .libraryText(LibraryType.outlineTime)
                            .foregroundStyle(LibraryPalette.textFaint)
                            .frame(width: 48, alignment: .leading)
                        Text(verbatim: (bookmark.label?.isEmpty == false) ? bookmark.label! : "Marked")
                            .libraryText(LibraryType.body)
                            .foregroundStyle(LibraryPalette.textBody)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        "\(bookmark.label ?? "Mark") at \(MarkListText.spokenTimestamp(atMs: bookmark.atMs))")
                }
            }
        }
    }

    private func sectionHeading(_ text: String) -> some View {
        Text(verbatim: text)
            .libraryText(LibraryType.sectionHeading)
            .foregroundStyle(LibraryPalette.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Helpers

    private func hasReadableNotes(_ detail: CaptureDetail) -> Bool {
        !(detail.latestNotes?.sections.isEmpty ?? true)
    }

    /// The detail's own facts in the shape the shared state vocabulary reads.
    private func summary(of detail: CaptureDetail) -> CaptureSummary {
        CaptureSummary(
            id: detail.id, type: detail.type, title: detail.title, startedAt: detail.startedAt,
            durationSeconds: detail.durationSeconds, status: detail.status,
            hasNotes: hasReadableNotes(detail), noteFailure: detail.noteFailure,
            folderId: detail.folderId
        )
    }
}
