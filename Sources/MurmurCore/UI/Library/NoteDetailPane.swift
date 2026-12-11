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
    var folderSubject: FolderSubject? = nil
    let tint: FolderTint
    let isShowingTranscript: Bool
    let transcript: TranscriptAvailability
    let canRegenerate: Bool
    /// A version is on its way: the Regenerate button says so instead of firing twice.
    let isWritingNotes: Bool
    /// What the last Regenerate press had to say, if anything.
    let regenerationNote: String?
    /// The open lecture's title from its card, for the page that says it could not be opened.
    var fallbackTitle: String? = nil
    /// Label for the leading pane toggle, naming the panes it actually hides or restores.
    var paneToggleLabel = "Hide sidebar and lectures"
    /// Tightens toolbar spacing slightly when the reading pane is narrower than the full toolbar.
    var usesCompactToolbar = false
    /// True when the reading pane sits at the window's leading edge, under the traffic lights.
    var clearsTrafficLights = false
    var onToggleReadingExpanded: (() -> Void)? = nil

    let onShowTranscript: (Bool) -> Void
    let onRegenerate: () -> Void
    let onRetry: () -> Void
    let onConnect: () -> Void
    let onClose: () -> Void
    @ViewBuilder let exportControl: () -> ExportControl

    let now = Date()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingScroll: PendingTranscriptScroll?
    @State private var highlightedScroll: PendingTranscriptScroll?
    @FocusState private var focusedMark: Int?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if case .failed(let failure) = detail {
                couldNotOpen(failure)
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        page(scrollProxy: scrollProxy)
                            .frame(maxWidth: LibraryMetrics.readingMeasure, alignment: .leading)
                            .padding(.horizontal, LibraryMetrics.readingMargin)
                            .padding(.top, 20)
                            .padding(.bottom, 56)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: isShowingTranscript) { _, showing in
                        if !showing {
                            highlightedScroll = nil
                        }
                    }
                    .onChange(of: detail.value?.id) { _, newId in
                        if pendingScroll?.captureId != newId { pendingScroll = nil }
                        if highlightedScroll?.captureId != newId { highlightedScroll = nil }
                    }
                }
            }
        }
        .background(LibraryPalette.charcoal)
    }

    private func applyPendingScroll(
        for captureId: String, segmentCount: Int, using scrollProxy: ScrollViewProxy
    ) {
        guard let target = pendingScroll,
              target.captureId == captureId,
              (0..<segmentCount).contains(target.segmentIndex) else { return }
        pendingScroll = nil
        highlightedScroll = target
        if reduceMotion {
            scrollProxy.scrollTo(TranscriptScrollID.segment(target.segmentIndex), anchor: .center)
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                scrollProxy.scrollTo(TranscriptScrollID.segment(target.segmentIndex), anchor: .center)
            }
        }
    }

    // MARK: - Toolbar

    /// Stays put whichever of the note and the transcript is showing. A quiet pane toggle sits at
    /// the leading edge (`⌘\`), and the note controls sit together at the trailing end: Note |
    /// Transcript, Export, Regenerate, then Close.
    private var toolbar: some View {
        let edgePadding: CGFloat = usesCompactToolbar ? 16 : 20
        return HStack(spacing: usesCompactToolbar ? 8 : 10) {
            if let onToggleReadingExpanded {
                RoundedControl(
                    systemImage: "sidebar.left",
                    label: paneToggleLabel,
                    action: onToggleReadingExpanded
                )
                .keyboardShortcut("\\", modifiers: .command)
            }

            Spacer(minLength: 0)

            LibrarySegmentedControl(
                segments: [
                    .init(id: 0, title: LibraryStateText.noteTab, isEnabled: !isFailed),
                    // Disabled with a reason, never hidden: "still syncing" and "there isn't
                    // one" are different answers to the same click.
                    .init(
                        id: 1, title: LibraryStateText.transcriptTab,
                        isEnabled: transcript.isAvailable && !isFailed,
                        help: transcript.reason ?? "Read the transcript instead of the note"
                    ),
                ],
                selection: isFailed ? -1 : (isShowingTranscript ? 1 : 0),
                onSelect: { onShowTranscript($0 == 1) }
            )
            .fixedSize()

            exportControl().fixedSize()

            LibraryToolbarButton(
                title: LibraryStateText.regenerateTitle(
                    isRunning: isWritingNotes, hasNotes: detail.value?.hasNotes ?? true),
                action: onRegenerate
            )
            .disabled(!canRegenerate || isWritingNotes)
            .fixedSize()
            .help(regenerationNote ?? (isWritingNotes
                ? "A set of notes is already being written for this lecture"
                : "Ask for a new set of notes"))

            RoundedControl(systemImage: "xmark", label: "Close this lecture", action: onClose)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.leading, clearsTrafficLights ? 84 : edgePadding)
        .padding(.trailing, edgePadding)
        .frame(height: LibraryMetrics.toolbarHeight)
    }

    private var isFailed: Bool {
        if case .failed = detail { return true }
        return false
    }

    // MARK: - Page by load state

    @ViewBuilder
    private func page(scrollProxy: ScrollViewProxy) -> some View {
        switch detail {
        case .idle, .loading:
            loading
        case .failed:
            // Drawn by `couldNotOpen`, centred in the pane rather than in the reading column.
            EmptyView()
        case .loaded(let detail):
            VStack(alignment: .leading, spacing: 0) {
                header(detail)
                noteOrTranscript(for: detail, scrollProxy: scrollProxy).padding(.top, 28)
            }
        }
    }

    /// One lecture did not open: its name, why, and a way to try again, centred in the pane. The
    /// sidebar and the cards keep what they have.
    private func couldNotOpen(_ failure: String) -> some View {
        let words = LibraryStateText.lectureFailure(
            message: failure, isNotConnected: LibraryModel.isNotConnected(failure), title: fallbackTitle)
        return VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: words.title)
                .pastelText(ReadingType.failureTitle)
                .foregroundStyle(LibraryPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: words.body)
                .pastelText(ReadingType.failureBody)
                .foregroundStyle(LibraryPalette.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            // Retries the one pane that failed.
            PastelButton(words.action, action: words.kind == .notConnected ? onConnect : onRetry)
                .pastelButton(.primary)
                .padding(.top, 6)
        }
        .frame(width: 460, alignment: .leading)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                .pastelText(PastelType.readingTitle)
                .foregroundStyle(LibraryPalette.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            HStack(alignment: .center, spacing: 10) {
                // The folder is printed as well as coloured: colour is never the only carrier.
                Text(verbatim: folderName ?? LibraryStateText.unfiled)
                    .pastelText(ReadingType.folderTag)
                    .foregroundStyle(LibraryPalette.inkOnCard)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: LibraryMetrics.radiusChip, style: .continuous)
                            .fill(LibraryPalette.fill(tint))
                    )
                // No "recorded on this Mac": `CaptureDetail` has a `type` and no `source`, and
                // the clause is dropped rather than guessed.
                Text(verbatim: ReadingPaneMetadata.line(
                    startedAt: detail.startedAt,
                    durationSeconds: detail.durationSeconds,
                    subject: folderSubject,
                    now: now
                ))
                    .pastelText(PastelType.readingMeta)
                    .foregroundStyle(LibraryPalette.textFaint)
                    .lineLimit(1)
            }

            if ReadingPaneMetadata.showsRegenerationNote(
                detail: detail,
                isShowingTranscript: isShowingTranscript,
                regenerationNote: regenerationNote
            ), let line = regenerationNote {
                Text(verbatim: line)
                    .pastelText(PastelType.statusLine)
                    .foregroundStyle(LibraryPalette.fill(tint))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Body

    @ViewBuilder
    private func noteOrTranscript(for detail: CaptureDetail, scrollProxy: ScrollViewProxy) -> some View {
        if isShowingTranscript {
            // Same column, same header, same toolbar. The toggle is the model's, so the control
            // and this view cannot disagree about which is showing.
            transcriptText(detail, scrollProxy: scrollProxy)
        } else if let sections = detail.latestNotes?.sections, !sections.isEmpty {
            VStack(alignment: .leading, spacing: 28) {
                if let failure = detail.noteFailure, !failure.isEmpty {
                    failureBanner(failure, detail: detail, hasNotes: true)
                } else if detail.status == "generating" {
                    newVersionComing(detail)
                }
                // `inReadingOrder` is `SectionCatalogue`'s order, shared with the phone and
                // pinned by `NoteSectionOrderTests`. It is not this view's business.
                ForEach(Array(sections.inReadingOrder.enumerated()), id: \.offset) { _, section in
                    NoteSectionView(section, tint: tint)
                }
                marks(detail.bookmarks, in: detail)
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
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeading(LibraryStateText.transcriptHeading)
                        transcriptText(detail, scrollProxy: scrollProxy)
                    }
                }
                marks(detail.bookmarks, in: detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The transcript as the board sets it: each timed passage beside when it was said, 20
    /// apart. One that arrived without timings is a single block.
    @ViewBuilder
    private func transcriptText(_ detail: CaptureDetail, scrollProxy: ScrollViewProxy) -> some View {
        let segments = TranscriptMarkMatcher.nonEmptySegments(in: detail.transcript)
        if segments.isEmpty {
            Text(verbatim: detail.transcript?.fullText ?? "")
                .pastelText(PastelType.body)
                .foregroundStyle(LibraryPalette.textBody)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    let isHighlighted = highlightedScroll == PendingTranscriptScroll(
                        captureId: detail.id, segmentIndex: index
                    )
                    HStack(alignment: .firstTextBaseline, spacing: 20) {
                        Text(verbatim: MarkListText.timestamp(atMs: segment.startMs))
                            .pastelText(PastelType.outlineTime)
                            .foregroundStyle(isHighlighted ? LibraryPalette.fill(tint) : LibraryPalette.textQuiet)
                            .frame(width: 48, alignment: .leading)
                            .accessibilityHidden(true)
                        Text(verbatim: segment.text.trimmingCharacters(in: .whitespacesAndNewlines))
                            .pastelText(PastelType.body)
                            .foregroundStyle(LibraryPalette.textBody)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, isHighlighted ? 10 : 0)
                    .padding(.horizontal, isHighlighted ? 12 : 0)
                    .background(
                        RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                            .fill(isHighlighted ? LibraryPalette.raised : .clear)
                    )
                    .id(TranscriptScrollID.segment(index))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onAppear {
                applyPendingScroll(for: detail.id, segmentCount: segments.count, using: scrollProxy)
            }
            .onChange(of: pendingScroll) { _, _ in
                applyPendingScroll(for: detail.id, segmentCount: segments.count, using: scrollProxy)
            }
        }
    }

    /// The card language, at page width: a dashed outline in the folder's pastel with a bold
    /// title, the step in words at the trailing end, the four stage segments under their names,
    /// and a sentence saying what to expect. A lecture that is not on its way gets the plain
    /// sentence.
    @ViewBuilder
    private func notesPending(_ detail: CaptureDetail) -> some View {
        if let strip = StageStrip.of(summary(of: detail)), strip.activeStage != nil,
           !strip.stages.contains(.failed) {
            pendingCard(
                LibraryStateText.notesPending(transcriptReady: detail.transcript != nil),
                strip: strip, showsLabels: true)
        } else {
            // Also what a note whose every section was malformed falls into: "nothing to show"
            // and "nothing yet" are the same screen.
            Text(verbatim: LibraryStateText.notesNotWritten)
                .pastelText(PastelType.body)
                .foregroundStyle(LibraryPalette.textSecondary)
        }
    }

    /// Above notes that are being replaced: the earlier version stays on the page meanwhile.
    @ViewBuilder
    private func newVersionComing(_ detail: CaptureDetail) -> some View {
        let strip = StageStrip.of(summary(of: detail, hasNotes: false))
            ?? StageStrip(
                stages: [.done, .done, .done, .current],
                words: CaptureBadge.of(summary(of: detail))?.label ?? "", needsAttention: false)
        pendingCard(
            LibraryStateText.newVersionComing(
                keptNoteStamp: detail.latestNotes.map { stampInSentence($0.generatedAt) }),
            strip: strip, showsLabels: false)
    }

    /// "today, 09:05", "11 Nov": a card stamp as it reads in the middle of a sentence.
    private func stampInSentence(_ date: Date) -> String {
        let stamp = CardMetaText.stamp(for: date, now: now)
        for day in ["Today", "Yesterday"] where stamp.hasPrefix(day) {
            return day.lowercased() + stamp.dropFirst(day.count)
        }
        return stamp
    }

    private func pendingCard(
        _ words: LibraryStateText.Pending, strip: StageStrip, showsLabels: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: words.title)
                    .pastelText(PastelType.bannerTitle)
                    .foregroundStyle(LibraryPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text(verbatim: strip.words)
                    .pastelText(PastelType.statusLine)
                    .foregroundStyle(LibraryPalette.fill(tint))
                    .lineLimit(1)
            }
            StageStripView(strip: strip, tint: tint, showsLabels: showsLabels)
            Text(verbatim: words.body)
                .pastelText(showsLabels ? ReadingType.pendingBody : PastelType.bannerBody)
                .foregroundStyle(LibraryPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 18)
        .padding(.horizontal, showsLabels ? 22 : 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                .strokeBorder(
                    LibraryPalette.fill(tint),
                    style: StrokeStyle(lineWidth: LibraryMetrics.outlineWidth, dash: LibraryMetrics.dash)
                )
        )
        .accessibilityElement(children: .combine)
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

    /// The moments marked while recording: a heading with their number beside it, then one
    /// `#2F2F2F` row per mark with its time in the folder's pastel, the spoken quote from the
    /// transcript when available, and a `Transcript ›` (or `Open transcript ›` when untimed) action.
    @ViewBuilder
    private func marks(_ bookmarks: [CaptureBookmark], in detail: CaptureDetail) -> some View {
        if !bookmarks.isEmpty {
            let segments = TranscriptMarkMatcher.nonEmptySegments(in: detail.transcript)
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    sectionHeading(LibraryStateText.marksHeading)
                    Text(verbatim: LibraryStateText.markCount(bookmarks.count))
                        .pastelText(PastelType.cardMeta)
                        .foregroundStyle(LibraryPalette.textFaint)
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(bookmarks.enumerated()), id: \.offset) { index, bookmark in
                        let quote = TranscriptMarkMatcher.spokenQuote(atMs: bookmark.atMs, in: segments)
                        let rowAction = TranscriptMarkMatcher.rowAction(
                            atMs: bookmark.atMs,
                            transcriptAvailable: transcript.isAvailable,
                            segments: segments
                        )
                        let perform = {
                            switch rowAction {
                            case .jumpToSegment(let segmentIndex):
                                pendingScroll = PendingTranscriptScroll(
                                    captureId: detail.id, segmentIndex: segmentIndex
                                )
                                onShowTranscript(true)
                            case .openTranscript:
                                pendingScroll = nil
                                onShowTranscript(true)
                            case .none:
                                break
                            }
                        }
                        MarkRowView(
                            bookmark: bookmark,
                            quote: quote,
                            tint: tint,
                            action: rowAction,
                            isFocused: focusedMark == index,
                            onActivate: perform
                        )
                        .focusable(rowAction != .none)
                        .focused($focusedMark, equals: index)
                        .focusEffectDisabled()
                        .onKeyPress(.space) {
                            guard rowAction != .none else { return .ignored }
                            perform()
                            return .handled
                        }
                        .onKeyPress(.return) {
                            guard rowAction != .none else { return .ignored }
                            perform()
                            return .handled
                        }
                    }
                }
            }
        }
    }

    private func sectionHeading(_ text: String) -> some View {
        Text(verbatim: text)
            .pastelText(PastelType.sectionHeading)
            .foregroundStyle(LibraryPalette.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Helpers

    private func hasReadableNotes(_ detail: CaptureDetail) -> Bool {
        !(detail.latestNotes?.sections.isEmpty ?? true)
    }

    /// The detail's own facts in the shape the shared state vocabulary reads.
    private func summary(of detail: CaptureDetail, hasNotes: Bool? = nil) -> CaptureSummary {
        CaptureSummary(
            id: detail.id, type: detail.type, title: detail.title, startedAt: detail.startedAt,
            durationSeconds: detail.durationSeconds, status: detail.status,
            hasNotes: hasNotes ?? hasReadableNotes(detail), noteFailure: detail.noteFailure,
            folderId: detail.folderId
        )
    }
}

/// 15/23, 16/25 and 28/34: the pending card's body and the "couldn't open" page; the marks and
/// the folder tag. Sizes on the ramp at leadings the tokens do not name. Outside `ReadingPane`
/// because a generic type cannot hold stored statics.
private enum ReadingType {
    static let pendingBody = PastelTextStyle(15, 23)
    static let failureBody = PastelTextStyle(16, 25)
    static let failureTitle = PastelTextStyle(28, 34)
    static let markTime = PastelTextStyle(14, 22, weight: 600, monospacedDigits: true)
    static let markText = PastelTextStyle(15, 22)
    static let folderTag = PastelTextStyle(13, 20)
}

private enum TranscriptScrollID: Hashable {
    case segment(Int)
}

private struct PendingTranscriptScroll: Equatable {
    let captureId: String
    let segmentIndex: Int
}

/// What activating a mark row does, depending on whether a transcript and timed segments exist.
enum MarkRowAction: Equatable, Sendable {
    case jumpToSegment(Int)
    case openTranscript
    case none

    var trailingTitle: String? {
        switch self {
        case .jumpToSegment: return LibraryStateText.transcriptTab
        case .openTranscript: return "Open transcript"
        case .none: return nil
        }
    }

    var accessibilityHint: String? {
        switch self {
        case .jumpToSegment: return "Opens the transcript at this mark"
        case .openTranscript: return "Opens the transcript"
        case .none: return nil
        }
    }

    func helpText(atMs: Int) -> String? {
        switch self {
        case .jumpToSegment: return "Open the transcript at \(MarkListText.timestamp(atMs: atMs))"
        case .openTranscript: return "Open the transcript"
        case .none: return nil
        }
    }
}

/// One mark row: timestamp in the folder's pastel, optional label, surrounding spoken quote when
/// available, and a trailing `Transcript ›` (or `Open transcript ›` when untimed) affordance.
private struct MarkRowView: View {
    let bookmark: CaptureBookmark
    let quote: String?
    let tint: FolderTint
    let action: MarkRowAction
    let isFocused: Bool
    let onActivate: () -> Void

    @State private var isHovering = false

    private var labelText: String? {
        guard let label = bookmark.label?.trimmingCharacters(in: .whitespacesAndNewlines),
              !label.isEmpty else { return nil }
        return label
    }

    var body: some View {
        if action != .none {
            Button(action: onActivate) { face }
                .buttonStyle(.plain)
                .onHover { isHovering = $0 }
                .help(action.helpText(atMs: bookmark.atMs) ?? "")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityHint(action.accessibilityHint ?? "")
                .accessibilityAddTraits(.isButton)
        } else {
            face
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabel)
        }
    }

    private var face: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(verbatim: MarkListText.timestamp(atMs: bookmark.atMs))
                .pastelText(ReadingType.markTime)
                .foregroundStyle(LibraryPalette.fill(tint))
                .frame(width: 52, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                if let labelText {
                    Text(verbatim: labelText)
                        .pastelText(ReadingType.markText)
                        .foregroundStyle(LibraryPalette.textBody)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let quote {
                    Text(verbatim: "\u{201C}\(quote)\u{201D}")
                        .pastelText(ReadingType.markText)
                        .foregroundStyle(labelText == nil ? LibraryPalette.textBody : LibraryPalette.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else if labelText == nil {
                    Text(verbatim: "Marked")
                        .pastelText(ReadingType.markText)
                        .foregroundStyle(LibraryPalette.textBody)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let trailingTitle = action.trailingTitle {
                HStack(spacing: 4) {
                    Text(verbatim: trailingTitle)
                        .pastelText(PastelType.cardMeta)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(LibraryPalette.textTertiary)
                .fixedSize()
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                .fill(action != .none && isHovering ? LibraryPalette.control : LibraryPalette.raised)
        )
        .overlay {
            SelectionRing(radius: LibraryMetrics.radiusCard).opacity(isFocused ? 1 : 0)
        }
        .contentShape(RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard))
    }

    private var accessibilityLabel: String {
        let base = "\(labelText ?? "Mark") at \(MarkListText.spokenTimestamp(atMs: bookmark.atMs))"
        guard let quote else { return base }
        return "\(base). \(quote)"
    }
}

/// Pure helpers for matching bookmarks to transcript segments.
enum TranscriptMarkMatcher {
    static func nonEmptySegments(in transcript: CaptureDetail.TranscriptBody?) -> [TranscriptSegment] {
        (transcript?.segments ?? []).filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Returns the index in `segments` containing `atMs`, or the nearest segment by time distance
    /// (breaking ties toward the earlier segment).
    static func nearestSegmentIndex(atMs: Int, in segments: [TranscriptSegment]) -> Int? {
        guard !segments.isEmpty else { return nil }
        var bestIndex = 0
        var bestDistance = Int.max
        for (index, segment) in segments.enumerated() {
            let distance: Int
            if atMs < segment.startMs {
                distance = segment.startMs - atMs
            } else if atMs > segment.endMs {
                distance = atMs - segment.endMs
            } else {
                return index
            }
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// The spoken quote from the transcript segment nearest to `atMs`, trimmed.
    static func spokenQuote(atMs: Int, in segments: [TranscriptSegment]) -> String? {
        guard let index = nearestSegmentIndex(atMs: atMs, in: segments) else { return nil }
        let trimmed = segments[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Decides whether a mark jumps to a timed segment, opens an untimed transcript, or stays inert.
    static func rowAction(
        atMs: Int, transcriptAvailable: Bool, segments: [TranscriptSegment]
    ) -> MarkRowAction {
        guard transcriptAvailable else { return .none }
        if let index = nearestSegmentIndex(atMs: atMs, in: segments) {
            return .jumpToSegment(index)
        }
        return .openTranscript
    }
}

/// Pure formatting helpers for the reading pane header, kept outside `ReadingPane` so tests can
/// pin them directly.
enum ReadingPaneMetadata {
    /// Preserves proper nouns ("English") while lowercasing common subject names ("maths").
    static func inlineSubjectName(_ subject: FolderSubject) -> String {
        switch subject {
        case .english: return "English"
        default: return subject.displayName.lowercased()
        }
    }

    /// "Today, 09:05 · 52 min · maths notes" when the folder has a subject, or without the suffix.
    static func line(
        startedAt: Date, durationSeconds: Int, subject: FolderSubject?, now: Date
    ) -> String {
        let base = "\(CardMetaText.stamp(for: startedAt, now: now)) · \(CaptureCardText.duration(seconds: durationSeconds))"
        guard let subject else { return base }
        return "\(base) · \(inlineSubjectName(subject)) notes"
    }

    /// Suppress the inline `regenerationNote` under the header when the dashed
    /// "A new version is coming." card is already rendered directly beneath it.
    static func showsRegenerationNote(
        detail: CaptureDetail,
        isShowingTranscript: Bool,
        regenerationNote: String?
    ) -> Bool {
        guard let regenerationNote, !regenerationNote.isEmpty else { return false }
        let hasNotes = !(detail.latestNotes?.sections.isEmpty ?? true)
        let hasFailure = !(detail.noteFailure?.isEmpty ?? true)
        let dashedBannerVisible = !isShowingTranscript && hasNotes && !hasFailure && detail.status == "generating"
        return !dashedBannerVisible
    }
}
