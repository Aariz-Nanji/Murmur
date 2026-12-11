import SwiftUI
import MurmurKit

/// One capture: its notes, the transcript they came from, and the moments marked while recording.
///
/// Keeping the transcript visible is deliberate. Generated notes are a lossy summary of a lecture
/// that happened once, and the only way to check one is against what was actually said — so the
/// transcript is never hidden behind the notes, and the notes never silently replace it.
///
/// D · Pastel Cards, dark only (boards 06 Processing, 07 Lecture note, 08 Error + offline, U5 and
/// F4): the 52pt rounded-square controls instead of a system bar, a 30pt bold title with the
/// folder's swatch, Notes | Transcript | Marks as three rounded segments, and the lecture's folder
/// pastel for section swatches, records and marks. While the lecture is on its way the four stage
/// squares and a step panel say where it is — named stages, never a percentage — and a failure is
/// a rimmed block with the server's sentence and "Try again".
struct CaptureDetailView: View {
    let summary: CaptureSummary

    /// Deleting a recording leaves this screen with nothing to show, so it takes itself off.
    @Environment(\.dismiss) private var dismiss
    @Environment(\.murmurTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var palette: MurmurPalette { theme.palette }

    @State private var detail: CaptureDetail?
    @State private var isLoading = false
    @State private var error: String?
    @State private var section: Section = .notes

    /// The folders this recording could be moved into. Fetched here rather than handed down from
    /// the library, so the menu is right even if the library's copy is a minute old. Also where
    /// this lecture's colour, folder name and subject come from.
    @State private var folders: [Folder] = []
    @State private var isRenaming = false
    @State private var renamedTitle = ""
    @State private var isConfirmingDelete = false
    /// The enrolment this screen was made in. Once it is no longer the current one this screen
    /// writes no state, posts nothing and sends nothing: asked after every `await`. See
    /// `AccountFence`.
    @State private var fence = AccountFence()

    /// True only while the regeneration request is being *queued* — a couple of seconds. The
    /// generation itself takes minutes and happens on the server, so nothing on this screen waits
    /// for it and the button comes back almost immediately.
    @State private var isRegenerating = false
    /// Set once a regeneration has been accepted, so the screen can explain what will happen
    /// rather than looking as though the button did nothing.
    @State private var regenerationNotice: String?

    /// Where this lecture already is in Google Drive, for "Open in Drive" in the share/more menus.
    /// Empty when it has never been exported, or when Drive export is not available at all.
    @State private var driveLocations: [CaptureExportLocation] = []
    @State private var isExportingToDrive = false

    /// Pastel MoveToFolderSheet and optional follow-up new-folder creation.
    @State private var isMovingToFolder = false
    @State private var wantsNewFolder = false
    @State private var isCreatingFolder = false

    /// When opened from Search, highlights and navigates matches across the note and transcript.
    @State private var activeSearchQuery: String?
    /// The current match: one occurrence in one text, so two hits in a row are two places.
    @State private var currentHit: DetailSearch.Hit?
    @State private var currentMatchIndex = 0
    /// Done once there is a match to jump to, not when the lecture first loads.
    @State private var initialJump = InitialMatchJump()

    /// The row a jump is taking the reader to. A new request replaces (and cancels) the last.
    @State private var scrollRequest: ScrollRequest?
    /// Where the current match's own line is in the scroll view (not its row: a hit near the end
    /// of a long summary sits far below the row's middle), and the viewport's height. A jump is
    /// corrected until that line is on screen.
    @State private var currentOccurrenceFrame: CGRect?
    @State private var viewportHeight: CGFloat = 0
    @State private var scrollCorrections = 0
    @State private var isScrollSettled = true

    /// "This version": the model and date behind the notes, from More.
    @State private var isShowingVersion = false

    /// While processing, shows a 3-segment transcript preview until the reader taps "Read the whole transcript".
    @State private var showsFullTranscriptWhileProcessing = false

    /// Whether the phone has a network path. "Try again" waits for one.
    private let network = NetworkStatus.shared

    enum Section: String, CaseIterable {
        case notes = "Notes"
        case transcript = "Transcript"
        case marks = "Marks"
    }

    struct ScrollRequest: Equatable {
        let anchor: String
        /// A search hit: after its row, the occurrence's own line is scrolled to.
        var toOccurrence = false
        let token = UUID()
    }

    nonisolated static let scrollSpace = "capture-detail-scroll"
    /// The id of the marker on the current occurrence's line. Only one exists at a time.
    nonisolated static let occurrenceAnchor = "current-search-occurrence"

    #if DEBUG
    /// Sample contents for the debug gallery and the design screenshots. Nil in the app; when set,
    /// nothing on this screen touches the network or the Keychain.
    private let preview: DetailPreview?

    init(summary: CaptureSummary, searchQuery: String? = nil, preview: DetailPreview? = nil) {
        self.summary = summary
        self.preview = preview
        let trimmed = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        _activeSearchQuery = State(initialValue: (trimmed?.count ?? 0) >= 2 ? trimmed : nil)
        if let preview {
            _detail = State(initialValue: preview.detail)
            _folders = State(initialValue: preview.folders)
            _driveLocations = State(initialValue: preview.driveLocations)
            _section = State(initialValue: preview.section)
        }
    }

    private var isPreview: Bool { preview != nil }
    private var isOffline: Bool { preview?.isOffline ?? network.isOffline }
    #else
    init(summary: CaptureSummary, searchQuery: String? = nil) {
        self.summary = summary
        let trimmed = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        _activeSearchQuery = State(initialValue: (trimmed?.count ?? 0) >= 2 ? trimmed : nil)
    }

    private var isPreview: Bool { false }
    private var isOffline: Bool { network.isOffline }
    #endif

    var body: some View {
        screen
            .toolbar(.hidden, for: .navigationBar)
            .environment(\.noteTint, tint)
            .task { await load() }
            .task { await loadFolders() }
            .task { await loadDriveLocations() }
            // The signal half of the fix: without it this screen sat on "Notes are being generated
            // now… refresh to check" through a successful three-minute generation and afterwards.
            // `reload()` and not `regenerate()` — a screen must never re-enter the work that told
            // it something happened.
            .task {
                guard !isPreview else { return }
                for await event in await SyncActivity.shared.events() {
                    guard event == .notesChanged else { continue }
                    await reload()
                }
            }
            .modifier(presentations)
            .sheet(isPresented: $isShowingVersion) { versionSheet }
    }

    private var screen: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                controlRow
                    .padding(.bottom, 6)

                if let query = activeSearchQuery, detail != nil {
                    searchMatchBar(query: query)
                        .padding(.horizontal, PastelMetrics.screenMargin)
                        .padding(.bottom, 8)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if isOffline {
                            OfflineBar(message: "You’re offline. Uploads and new notes wait until you’re back.")
                                .padding(.horizontal, PastelMetrics.screenMargin)
                                .padding(.top, 12)
                        }

                        titleBlock

                        if let detail {
                            content(for: detail)
                        } else if isLoading {
                            ProgressView()
                                .tint(palette.inkMuted)
                                .frame(maxWidth: .infinity, minHeight: 120)
                                .accessibilityLabel("Loading")
                        } else if let error {
                            loadFailure(error)
                        }

                        Color.clear.frame(height: 48)
                    }
                }
                .scrollIndicators(.hidden)
                // Notes arrive minutes after they are asked for, so there has to be a way to look again.
                .refreshable { await reload() }
                .coordinateSpace(name: Self.scrollSpace)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
                // Jumps: the tab switch commits first, then one scroll; a newer request cancels
                // this one. No fixed delays, so two quick taps can't race each other.
                .task(id: scrollRequest) {
                    guard let request = scrollRequest else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    // The row first, so a lazy stack builds it; then the occurrence's own line.
                    proxy.scrollTo(request.anchor, anchor: .center)
                    guard request.toOccurrence else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(Self.occurrenceAnchor, anchor: .center)
                }
                // Layout-driven correction on the occurrence itself: whenever its line reports a
                // frame during the jump, scroll to it again until it is wholly on screen.
                .onChange(of: currentOccurrenceFrame) { _, frame in
                    guard let frame, let request = scrollRequest, request.toOccurrence, !isScrollSettled,
                          request.anchor == currentHit?.anchor, viewportHeight > 0 else { return }
                    if DetailSearch.isVisible(minY: frame.minY, maxY: frame.maxY, viewportHeight: viewportHeight) {
                        isScrollSettled = true
                    } else if scrollCorrections < 3 {
                        scrollCorrections += 1
                        proxy.scrollTo(Self.occurrenceAnchor, anchor: .center)
                    } else {
                        isScrollSettled = true
                    }
                }
            }
            .background(palette.ground.ignoresSafeArea())
            .environment(\.currentMatch, currentMatchContext)
            // Matches are recomputed whenever the lecture is (a refresh, a new version, a
            // transcript that arrived late): the current one is kept by place, and the first
            // jump happens as soon as there is a match.
            .onChange(of: searchHits, initial: true) { _, hits in reconcileHits(hits) }
        }
    }

    // MARK: - Header

    /// Back on the left; Share/Export (only when notes are ready) and More on the right. 52pt controls.
    private var controlRow: some View {
        HStack(spacing: 10) {
            RoundIconControl(systemImage: "chevron.left", accessibilityLabel: "Back") { dismiss() }
            Spacer(minLength: 8)
            if isLoading && detail != nil {
                ProgressView()
                    .tint(palette.inkMuted)
                    .accessibilityLabel("Refreshing lecture")
            }
            if let detail, detail.latestNotes != nil || canExport(detail) || !driveLocations.isEmpty {
                shareMenu(detail)
            }
            editMenu
        }
        .padding(.horizontal, PastelMetrics.screenMargin)
        .padding(.top, 6)
    }

    private func shareMenu(_ detail: CaptureDetail) -> some View {
        Menu {
            if detail.latestNotes != nil {
                ShareLink(item: shareableNotesText(detail)) {
                    Label("Share notes…", systemImage: "square.and.arrow.up")
                }
            }
            // A transcript-only lecture exports too (the server sends its transcript), but not while
            // it is transcribing, syncing or generating: the server skips it then.
            if canExport(detail) {
                Button {
                    isExportingToDrive = true
                } label: {
                    Label(DriveExportText.exportToDriveMenuItem, systemImage: "externaldrive")
                }
            }
            if !driveLocations.isEmpty {
                Divider()
                openInDriveMenuItems
            }
        } label: {
            Image(systemName: "square.and.arrow.up").pastelControl()
        }
        .accessibilityLabel("Share or export")
    }

    @ViewBuilder
    private var openInDriveMenuItems: some View {
        if driveLocations.count == 1, let only = driveLocations.first {
            Link(destination: only.docUrl) {
                Label(
                    only.folderName.map { "Open in Drive (\($0))" } ?? DriveExportText.openInDrive,
                    systemImage: "arrow.up.right.square"
                )
            }
        } else {
            Menu {
                ForEach(driveLocations.indices, id: \.self) { index in
                    let location = driveLocations[index]
                    Link(
                        location.folderName ?? DriveExportText.openInDrive,
                        destination: location.docUrl
                    )
                }
            } label: {
                Label(DriveExportText.openInDrive, systemImage: "arrow.up.right.square")
            }
        }
    }

    /// The fetched title, not the one the library was holding when this screen was pushed —
    /// otherwise renaming from here leaves the old name above the new one.
    private var title: String { detail?.title ?? summary.title }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let query = activeSearchQuery {
                    Text(SubjectSectionView.attributed(
                        title, query: query, style: .detailTitle,
                        typeSize: typeSize, emphasis: palette.fill(for: tint)
                    ))
                } else {
                    Text(title)
                }
            }
            .murmurText(.detailTitle)
            .foregroundStyle(palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(palette.fill(for: tint))
                    .frame(width: PastelMetrics.swatch, height: PastelMetrics.swatch)
                    .accessibilityHidden(true)
                // `faint` is for charcoal only, which is where this sits (4.93:1).
                Text(metaLine)
                    .murmurText(.subtitle)
                    .foregroundStyle(palette.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, PastelMetrics.titleMargin)
        .padding(.top, 18)
        .accessibilityElement(children: .combine)
    }

    /// "Linear Algebra · Today, 09:00 · 48 min".
    private var metaLine: String {
        let started = detail?.startedAt ?? summary.startedAt
        let seconds = detail?.durationSeconds ?? summary.durationSeconds
        return [
            folder?.name ?? "No folder",
            CardMetaText.stamp(for: started),
            CaptureCardText.duration(seconds: seconds),
        ]
        .filter { !$0.isEmpty }
        .joined(separator: " · ")
    }

    private var folderId: String? { detail?.folderId ?? summary.folderId }
    private var folder: Folder? { folderId.flatMap { id in folders.first { $0.id == id } } }
    private var tint: FolderTint { theme.tint(forFolder: folderId, in: folders) }

    // MARK: - Content

    @ViewBuilder
    private func content(for detail: CaptureDetail) -> some View {
        let state = DetailState(detail: detail, queueNote: NoteQueueStatus.shared.alert?.rowNote)

        switch state.phase {
        case .onItsWay(let strip):
            stagePanel(strip)
            processingPanel(strip, detail: detail)
            processingTranscriptSection(detail)
                .padding(.top, 24)
            // There are no tabs while the lecture is on its way, so every mark is listed here.
            if !detail.bookmarks.isEmpty {
                VStack(alignment: .leading, spacing: 18) {
                    NoteSectionHeader(title: "Marks (\(detail.bookmarks.count))")
                    markCards(detail)
                }
                .padding(.horizontal, PastelMetrics.screenMargin)
                .padding(.top, 28)
            }

        case .failed(let strip, let chip, let glyph):
            stagePanel(strip)
            failurePanel(detail: detail, chip: chip, showsAlertGlyph: glyph)

            segmentRow(marks: detail.bookmarks.count)
                .padding(.top, 18)

            VStack(alignment: .leading, spacing: 0) {
                switch section {
                case .notes: notesTab(detail, state: state)
                case .transcript: transcriptTab(detail, state: state)
                case .marks: marksTab(detail)
                }
            }
            .padding(.top, 22)

        case .ready:
            segmentRow(marks: detail.bookmarks.count)
                .padding(.top, 18)

            VStack(alignment: .leading, spacing: 0) {
                switch section {
                case .notes: notesTab(detail, state: state)
                case .transcript: transcriptTab(detail, state: state)
                case .marks: marksTab(detail)
                }
            }
            .padding(.top, 22)
        }
    }

    /// Paper 06 Processing: direct transcript preview with "Read the whole transcript" instead of
    /// hiding it behind tabs and an empty Notes paragraph.
    @ViewBuilder
    private func processingTranscriptSection(_ detail: CaptureDetail) -> some View {
        if let transcript = detail.transcript, !transcript.segments.isEmpty {
            let marked = markedSegments(in: detail)
            let visibleCount = showsFullTranscriptWhileProcessing
                ? transcript.segments.count
                : min(3, transcript.segments.count)
            VStack(alignment: .leading, spacing: 18) {
                NoteSectionHeader(title: "Transcript")

                ForEach(0..<visibleCount, id: \.self) { index in
                    let segment = transcript.segments[index]
                    transcriptRowView(
                        time: CaptureCardText.timestamp(ms: segment.startMs),
                        text: segment.text,
                        isMarked: marked.contains(index),
                        anchor: Self.segmentAnchor(index)
                    )
                    .modifier(MatchAnchor(anchor: Self.segmentAnchor(index)))
                }

                if !showsFullTranscriptWhileProcessing && transcript.segments.count > visibleCount {
                    PastelButton(title: "Read the whole transcript", kind: .secondary, fullWidth: true) {
                        showsFullTranscriptWhileProcessing = true
                    }
                }
            }
            .padding(.horizontal, PastelMetrics.screenMargin)
        } else {
            Text("The transcript appears here as soon as it reaches Murmur’s server.")
                .murmurText(.captionMuted)
                .foregroundStyle(palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PastelMetrics.screenMargin)
        }
    }

    // MARK: - On its way: stage squares and the step panel

    /// Four 72pt squares while they fit; the bars and the words once Dynamic Type would crush them.
    @ViewBuilder
    private func stagePanel(_ strip: StageStrip) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                StageStripRow(strip: strip, tint: tint)
            } else {
                StageSquares(strip: strip, tint: tint)
            }
        }
        .padding(.horizontal, PastelMetrics.screenMargin)
        .padding(.top, 18)
    }

    /// The dashed panel under the squares: which step, in words, and what it is doing.
    private func processingPanel(_ strip: StageStrip, detail: CaptureDetail) -> some View {
        let shape = RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        let stage = strip.activeStage

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                if let stage {
                    Text("Step \(stage.rawValue + 1) of \(PipelineStage.allCases.count) · \(stage.label)")
                        .murmurText(.statusLine)
                        .foregroundStyle(palette.fill(for: tint))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(stepHeadline(strip, detail: detail))
                    .murmurText(.stepHeadline)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let explanation = stepExplanation(stage, detail: detail) {
                    Text(explanation)
                        .murmurText(.captionMuted)
                        .foregroundStyle(palette.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                shape.strokeBorder(
                    palette.fill(for: tint),
                    style: StrokeStyle(lineWidth: PastelMetrics.outlineWidth, dash: PastelMetrics.dash)
                )
            )
            .accessibilityElement(children: .combine)

            if stage == .notes {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "lock")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                        .accessibilityHidden(true)
                    Text("You can lock your phone or leave. The transcript is already on Murmur’s server.")
                        .murmurText(.captionMuted)
                        .foregroundStyle(palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, PastelMetrics.screenMargin)
        .padding(.top, 12)
    }

    /// "Writing science notes…" for a folder with a subject; otherwise the card's own words, so
    /// the card and this screen never describe one state two ways.
    private func stepHeadline(_ strip: StageStrip, detail: CaptureDetail) -> String {
        if let blocked = blockedNote(for: detail) { return blocked }
        guard strip.activeStage == .notes, isGenerating(detail) else { return strip.words }
        guard let subject = folder?.subject else { return "Writing notes…" }
        return "Writing \(subject.displayName.lowercased()) notes…"
    }

    private func stepExplanation(_ stage: PipelineStage?, detail: CaptureDetail) -> String? {
        switch stage {
        case .notes:
            let phrase = LectureNoteShape.subjectPhrase(for: folder?.subject)
            return "Summary, outline, \(phrase.lowercased()), written from the transcript."
        case .transcribed:
            return "This iPhone is turning the recording into text."
        case .uploaded:
            return "The transcript goes to Murmur’s server, which writes the notes."
        default:
            return nil
        }
    }

    // MARK: - Failed: the rimmed block and Try again

    private func failurePanel(detail: CaptureDetail, chip: String, showsAlertGlyph: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                DarkChip(text: chip, showsAlertGlyph: showsAlertGlyph)
                Text(regenerationNotice ?? detail.noteFailure ?? emptyStateDescription(for: detail))
                    .murmurText(.row)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(palette.groundRaised))
            .overlay(shape.strokeBorder(palette.fill(for: tint), lineWidth: PastelMetrics.rimWidth))
            .accessibilityElement(children: .combine)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { failureButtons(detail) }
                VStack(alignment: .leading, spacing: 10) { failureButtons(detail) }
            }

            if isOffline {
                Text("Try again is available when you’re back online.")
                    .murmurText(.footnote)
                    .foregroundStyle(palette.inkQuiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, PastelMetrics.screenMargin)
        .padding(.top, 12)
    }

    @ViewBuilder
    private func failureButtons(_ detail: CaptureDetail) -> some View {
        PastelButton(
            title: isRegenerating ? "Requesting…" : "Try again",
            systemImage: "arrow.clockwise", kind: .secondary, fullWidth: true
        ) {
            Task { await regenerate() }
        }
        .disabled(isRegenerating || isOffline || isGenerating(detail))
        .accessibilityHint("Asks the server to write the notes again on a stronger model")

        if detail.transcript != nil {
            PastelButton(title: "Read the transcript", fullWidth: true) { section = .transcript }
        }
    }

    // MARK: - Notes | Transcript | Marks

    private func segmentRow(marks: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { segments(marks: marks) }
            VStack(spacing: 8) { segments(marks: marks) }
        }
        .padding(.horizontal, PastelMetrics.screenMargin)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func segments(marks: Int) -> some View {
        ForEach(Section.allCases, id: \.self) { item in
            let isSelected = section == item
            let label = item == .marks && marks > 0 ? "Marks (\(marks))" : item.rawValue
            Button {
                section = item
            } label: {
                Text(label)
                    .murmurText(isSelected ? .segmentSelected : .segment)
                    .foregroundStyle(isSelected ? palette.onAccent : palette.ink)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(
                        isSelected ? palette.accent : palette.control,
                        in: RoundedRectangle(cornerRadius: PastelMetrics.filterChipRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressedFill(dims: isSelected))
            .accessibilityLabel(item == .marks ? "Marks, \(marks)" : item.rawValue)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        }
    }

    // MARK: - Notes

    // A note on the `ForEach` identities below: every one of them keys on position rather than on
    // content. Keying on the text itself looks tidier and is wrong — a model repeating a key point
    // verbatim, or emitting two sections both headed "Introduction", is entirely ordinary output,
    // and SwiftUI's documented behaviour for duplicate `ForEach` ids is undefined results: dropped
    // rows and misapplied animations. These lists are rebuilt wholesale when a new version
    // arrives, so position is a perfectly good identity for them.
    @ViewBuilder
    private func notesTab(_ detail: CaptureDetail, state: DetailState) -> some View {
        if let note = detail.latestNotes, !note.sections.isEmpty {
            // One ordered list of every section, typed and generic together, because the reading
            // order cuts across that split. `inReadingOrder` is MurmurKit's — see
            // `NoteSectionOrder`.
            let sections = note.sections.inReadingOrder
            VStack(alignment: .leading, spacing: 28) {
                newVersionBanner(detail)

                ForEach(sections.indices, id: \.self) { index in
                    noteSection(sections[index], sectionIndex: index)
                    // The marks come back right under the summary (board U5): what you marked is
                    // the part you said mattered. Anchored to `.summary` and capped at 2.
                    if case .summary = sections[index], !detail.bookmarks.isEmpty {
                        inlineMarkCards(detail)
                    }
                }

                versionFooter(note: note, detail: detail)
            }
            .padding(.horizontal, PastelMetrics.screenMargin)
        } else {
            notesNotYet(detail, state: state)
        }
    }

    /// The Notes tab with no notes. The panel above already says why; this says what to do.
    @ViewBuilder
    private func notesNotYet(_ detail: CaptureDetail, state: DetailState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            switch state.phase {
            case .onItsWay:
                Text("The notes appear here once they are written. The transcript is on the Transcript tab as soon as it reaches Murmur’s server.")
                    .murmurText(.captionMuted)
                    .foregroundStyle(palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            case .failed:
                Text("No notes for this lecture yet. The transcript is complete.")
                    .murmurText(.captionMuted)
                    .foregroundStyle(palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            case .ready:
                // No notes and nothing in flight: the queue's own blockage first, then whatever
                // the screen knows.
                Text(
                    blockedNote(for: detail)
                        ?? regenerationNotice
                        ?? detail.noteFailure
                        ?? emptyStateDescription(for: detail)
                )
                .murmurText(.body)
                .foregroundStyle(palette.inkBody)
                .fixedSize(horizontal: false, vertical: true)

                if !isGenerating(detail) {
                    PastelButton(title: isRegenerating ? "Requesting…" : "Generate on a better model", systemImage: "sparkles") {
                        Task { await regenerate() }
                    }
                    .disabled(isRegenerating || isOffline)
                }
            }
        }
        .padding(.horizontal, PastelMetrics.screenMargin)
    }

    /// "New version coming" over notes that stay, or "New version failed" over notes that stood.
    /// Uses `#252525` (`palette.ground`) inside the dashed banner like Paper F4.
    @ViewBuilder
    private func newVersionBanner(_ detail: CaptureDetail) -> some View {
        if let blocked = blockedNote(for: detail) {
            dashedBanner(systemImage: "exclamationmark.circle", title: "New version waiting", message: blocked)
        } else if isGenerating(detail) {
            dashedBanner(
                systemImage: "arrow.clockwise",
                title: "New version coming",
                message: "Your current notes stay until it arrives. The transcript stays as it is."
            )
        } else if let failure = detail.noteFailure, !failure.isEmpty {
            let shape = RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    DarkChip(text: "New version failed", showsAlertGlyph: true)
                    Text("\(failure) These notes are the earlier version.")
                        .murmurText(.captionMuted)
                        .foregroundStyle(palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)

                PastelButton(
                    title: isRegenerating ? "Requesting…" : "Try again",
                    systemImage: "arrow.clockwise", kind: .secondary
                ) {
                    Task { await regenerate() }
                }
                .disabled(isRegenerating || isOffline || isGenerating(detail))
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(palette.groundRaised))
            .overlay(shape.strokeBorder(palette.fill(for: tint), lineWidth: PastelMetrics.rimWidth))
        }
    }

    private func dashedBanner(systemImage: String, title: String, message: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.fill(for: tint))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .murmurText(.rowSelected)
                    .foregroundStyle(palette.ink)
                Text(message)
                    .murmurText(.captionMuted)
                    .foregroundStyle(palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .background(shape.fill(palette.ground))
        .overlay(
            shape.strokeBorder(
                palette.fill(for: tint),
                style: StrokeStyle(lineWidth: PastelMetrics.outlineWidth, dash: PastelMetrics.dash)
            )
        )
        .accessibilityElement(children: .combine)
    }

    /// One section of a note, drawn by whichever view fits its shape.
    ///
    /// Exhaustive over `NoteSections.Section` and with no `default`, so adding a seventh typed
    /// section is a compile error here rather than a section that silently never appears.
    ///
    /// Every row's anchor and every text's key here match `searchFields(in:)` exactly: that is
    /// what lets the match bar's "2 of 5" scroll to, and mark, the right occurrence.
    @ViewBuilder
    private func noteSection(_ section: NoteSections.Section, sectionIndex: Int) -> some View {
        let prefix = Self.sectionAnchor(sectionIndex)
        switch section {
        case .summary(let text):
            NoteSection("Summary") {
                bodyTextView(text, key: Self.key(prefix, 0))
                    .modifier(MatchAnchor(anchor: prefix))
            }

        case .keyPoints(let points):
            NoteSection("Key points") {
                ForEach(points.indices, id: \.self) { index in
                    let anchor = Self.itemAnchor(prefix, index)
                    bulletView(points[index], key: Self.key(anchor, 0))
                        .modifier(MatchAnchor(anchor: anchor))
                }
            }

        case .outline(let outline):
            NoteSection("Outline") {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(outline.indices, id: \.self) { index in
                        let anchor = Self.itemAnchor(prefix, index)
                        outlineRow(outline[index], anchor: anchor)
                            .modifier(MatchAnchor(anchor: anchor))
                    }
                }
            }

        case .actionItems(let actions):
            NoteSection("Action items") {
                ForEach(actions.indices, id: \.self) { index in
                    let item = actions[index]
                    let anchor = Self.itemAnchor(prefix, index)
                    VStack(alignment: .leading, spacing: 2) {
                        bulletView(item.text, key: Self.key(anchor, 0))
                        if let owner = item.owner {
                            Text(owner)
                                .murmurText(.captionMuted)
                                .foregroundStyle(palette.inkQuiet)
                                .padding(.leading, 18)
                        }
                    }
                    .modifier(MatchAnchor(anchor: anchor))
                }
            }

        case .definitions(let definitions):
            NoteSection("Definitions") {
                if !typeSize.isAccessibilitySize && definitions.count >= 2 {
                    MasonryLayout(columns: 2, spacing: PastelMetrics.cardGap) {
                        ForEach(definitions.indices, id: \.self) { index in
                            let def = definitions[index]
                            let anchor = Self.itemAnchor(prefix, index)
                            recordCardView(fields: [
                                .init(value: def.term, isTitle: true),
                                .init(value: def.definition),
                            ], anchor: anchor)
                            .modifier(MatchAnchor(anchor: anchor))
                            .masonrySpansAllColumns(def.term.count + def.definition.count > 140 || def.definition.contains("\n"))
                        }
                    }
                } else {
                    ForEach(definitions.indices, id: \.self) { index in
                        let def = definitions[index]
                        let anchor = Self.itemAnchor(prefix, index)
                        recordCardView(fields: [
                            .init(value: def.term, isTitle: true),
                            .init(value: def.definition),
                        ], anchor: anchor)
                        .modifier(MatchAnchor(anchor: anchor))
                    }
                }
            }

        case .examQuestions(let questions):
            NoteSection("Practice questions") {
                ForEach(questions.indices, id: \.self) { index in
                    let anchor = Self.itemAnchor(prefix, index)
                    recordCardView(fields: [
                        .init(value: questions[index].question, isTitle: true),
                        .init(label: "Answer", value: questions[index].answer),
                    ], anchor: anchor)
                    .modifier(MatchAnchor(anchor: anchor))
                }
            }

        case .subject(let subject):
            SubjectSectionView(
                section: subject,
                highlightQuery: activeSearchQuery,
                sectionScrollPrefix: prefix
            )
        }
    }

    /// Text on charcoal with every occurrence emphasised in the pastel, and the current one
    /// filled; on a pastel card the emphasis is ink and the current one is a charcoal fill.
    private func searchText(_ text: String, query: String, key: String, style: MurmurTextStyle, onCard: Bool) -> AttributedString {
        SubjectSectionView.attributed(
            text, query: query, style: style, typeSize: typeSize,
            emphasis: onCard ? palette.inkOnCard : palette.fill(for: tint),
            underline: onCard,
            current: SubjectSectionView.currentOccurrence(for: key, in: currentMatchContext),
            currentFill: onCard ? palette.ground : palette.fill(for: tint),
            currentInk: onCard ? palette.ink : palette.inkOnCard
        )
    }

    /// The text up to the current occurrence, styled the same, when `key` holds the current match:
    /// laid out invisibly behind the text, its last line is where the occurrence is.
    private func occurrencePrefix(_ text: String, query: String, key: String, style: MurmurTextStyle, onCard: Bool) -> AttributedString? {
        guard let match = currentMatchContext, match.hit.key == key,
              let prefix = DetailSearch.prefix(through: match.hit, in: text) else { return nil }
        return searchText(prefix, query: query, key: key, style: style, onCard: onCard)
    }

    @ViewBuilder
    private func bodyTextView(_ text: String, key: String) -> some View {
        if let query = activeSearchQuery {
            Text(searchText(text, query: query, key: key, style: .body, onCard: false))
            .murmurText(.body)
            .modifier(OccurrenceMarker(prefix: occurrencePrefix(text, query: query, key: key, style: .body, onCard: false), style: .body))
            .foregroundStyle(palette.inkBody)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            NoteBodyText(text)
        }
    }

    @ViewBuilder
    private func bulletView(_ text: String, key: String) -> some View {
        if activeSearchQuery != nil {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(palette.fill(for: tint))
                    .frame(width: 6, height: 6)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                    .accessibilityHidden(true)
                bodyTextView(text, key: key)
            }
        } else {
            NoteBullet(text)
        }
    }

    @ViewBuilder
    private func recordCardView(fields: [NoteRecordCard.Field], anchor: String) -> some View {
        if let query = activeSearchQuery {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(fields.indices, id: \.self) { index in
                    let field = fields[index]
                    let style: MurmurTextStyle = field.isTitle ? .noteRecordTitle : .noteRecordBody
                    VStack(alignment: .leading, spacing: 2) {
                        if let label = field.label {
                            Text(label)
                                .murmurText(.micro)
                                .foregroundStyle(palette.mutedInk(on: tint))
                        }
                        Text(searchText(field.value, query: query, key: Self.key(anchor, index), style: style, onCard: true))
                        .murmurText(style)
                        .modifier(OccurrenceMarker(
                            prefix: occurrencePrefix(field.value, query: query, key: Self.key(anchor, index), style: style, onCard: true),
                            style: style
                        ))
                        .foregroundStyle(field.isQuiet ? palette.mutedInk(on: tint) : palette.inkOnCard)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                palette.fill(for: tint),
                in: RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
            )
            .accessibilityElement(children: .combine)
        } else {
            NoteRecordCard(fields: fields)
        }
    }

    /// An outline heading with its time in the pastel — the one thing in the notes that can be
    /// checked against the transcript without reading both end to end. A heading timed at 00:00
    /// is a visible sign the outline is not grounded.
    private func outlineRow(_ item: NoteSections.OutlineItem, anchor: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Group {
                    if let query = activeSearchQuery {
                        Text(searchText(item.heading, query: query, key: Self.key(anchor, 0), style: .rowSelected, onCard: false))
                            .murmurText(.rowSelected)
                            .modifier(OccurrenceMarker(
                                prefix: occurrencePrefix(item.heading, query: query, key: Self.key(anchor, 0), style: .rowSelected, onCard: false),
                                style: .rowSelected
                            ))
                    } else {
                        Text(item.heading)
                    }
                }
                .murmurText(.rowSelected)
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let startMs = item.startMs {
                    Text(CaptureCardText.timestamp(ms: startMs))
                        .murmurText(.cardMeta)
                        .foregroundStyle(palette.fill(for: tint))
                }
            }
            ForEach(item.points.indices, id: \.self) { index in
                bulletView(item.points[index], key: Self.key(anchor, index + 1))
            }
        }
    }

    /// Quiet one-line timestamp footer at the end of the note; Regenerate moved into `⋯`.
    private func versionFooter(note: NoteVersion, detail: CaptureDetail) -> some View {
        let timestamp = note.generatedAt.formatted(date: .abbreviated, time: .shortened)
        let summaryText = detail.notes.count > 1
            ? "Updated \(timestamp) · \(detail.notes.count) versions"
            : "Updated \(timestamp)"
        return VStack(alignment: .leading, spacing: 6) {
            Text(summaryText)
                .murmurText(.footnote)
                .foregroundStyle(palette.inkFaint)
                .accessibilityHint("Which model wrote it is under More, This version")
            if let regenerationNotice {
                Text(regenerationNotice)
                    .murmurText(.footnote)
                    .foregroundStyle(palette.inkQuiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 4)
    }

    /// What to say when a capture has no notes.
    ///
    /// `status` is a plain string because the server owns the vocabulary and a value this build
    /// has never seen must not break anything — hence the default, which is true of every
    /// possible status rather than a guess about which one this is.
    private func emptyStateDescription(for detail: CaptureDetail) -> String {
        switch detail.status {
        case "transcript_only":
            return "Note generation did not succeed for this lecture. The transcript is complete, and you can try again on a stronger model."
        case "failed":
            return "This lecture did not finish processing. The transcript has whatever arrived; you can still ask for notes."
        case "generating":
            return "Notes are being written now. This takes a few minutes for a long lecture."
        case "transcribing", "syncing":
            return "This lecture is still on its way. Notes are written once its transcript reaches Murmur’s server."
        default:
            return "No notes have been written for this lecture yet."
        }
    }

    /// Whether the server currently owes this capture a set of notes.
    ///
    /// Only the exact string `generating` means work is in flight; anything unrecognised means
    /// "not in flight", which leaves the regenerate button available. That is the safe direction
    /// to be wrong in — the server refuses to clobber an unfinished job anyway.
    private func isGenerating(_ detail: CaptureDetail) -> Bool {
        detail.status == "generating"
    }

    /// Why the note queue is not moving, when this capture is one of the things waiting on it.
    /// Nil unless the failure is permanent *and* actionable; gated on `isGenerating` because a
    /// capture that already has its notes is not waiting for anything.
    private func blockedNote(for detail: CaptureDetail) -> String? {
        guard isGenerating(detail) else { return nil }
        return NoteQueueStatus.shared.alert?.message
    }

    // MARK: - Marks

    /// Inline marks under Summary: capped at 2 with a quiet link to the Marks tab when there are more.
    @ViewBuilder
    private func inlineMarkCards(_ detail: CaptureDetail) -> some View {
        let visible = Array(detail.bookmarks.prefix(2))
        VStack(alignment: .leading, spacing: 12) {
            ForEach(visible.indices, id: \.self) { index in
                markCardRow(visible[index], in: detail)
            }
            if detail.bookmarks.count > 2 {
                Button {
                    section = .marks
                } label: {
                    Text("See all \(detail.bookmarks.count) marks →")
                        .murmurText(.statusLine)
                        .foregroundStyle(palette.fill(for: tint))
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func markCards(_ detail: CaptureDetail) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(detail.bookmarks.indices, id: \.self) { index in
                markCardRow(detail.bookmarks[index], in: detail)
            }
        }
    }

    @ViewBuilder
    private func markCardRow(_ mark: CaptureBookmark, in detail: CaptureDetail) -> some View {
        let card = MarkQuoteCard(
            time: CaptureCardText.timestamp(ms: mark.atMs),
            word: mark.label,
            quote: passage(at: mark.atMs, in: detail)?.text
        )
        if let segIndex = segmentIndex(at: mark.atMs, in: detail) {
            Button {
                jumpToSegment(segIndex)
            } label: {
                card
            }
            .buttonStyle(PressedFill())
            .accessibilityHint("Jumps to this moment in the transcript")
        } else {
            card
        }
    }

    @ViewBuilder
    private func marksTab(_ detail: CaptureDetail) -> some View {
        Group {
            if detail.bookmarks.isEmpty {
                Text("No marks in this lecture. Tap Mark while recording to note a moment you want to come back to.")
                    .murmurText(.captionMuted)
                    .foregroundStyle(palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                markCards(detail)
            }
        }
        .padding(.horizontal, PastelMetrics.screenMargin)
    }

    /// The passage being spoken at a moment: the last segment that started at or before it.
    private func passage(at ms: Int, in detail: CaptureDetail) -> TranscriptSegment? {
        detail.transcript?.segments.last { $0.startMs <= ms }
    }

    private func segmentIndex(at ms: Int, in detail: CaptureDetail) -> Int? {
        detail.transcript?.segments.lastIndex { $0.startMs <= ms }
    }

    // MARK: - Transcript

    @ViewBuilder
    private func transcriptTab(_ detail: CaptureDetail, state: DetailState) -> some View {
        if let transcript = detail.transcript {
            let marked = markedSegments(in: detail)
            LazyVStack(alignment: .leading, spacing: 18) {
                if detail.latestNotes != nil {
                    newVersionBanner(detail)
                }
                // Segment by segment rather than one wall of text, so a 90-minute lecture stays
                // navigable and the timeline is visible.
                ForEach(transcript.segments.indices, id: \.self) { index in
                    let segment = transcript.segments[index]
                    transcriptRowView(
                        time: CaptureCardText.timestamp(ms: segment.startMs),
                        text: segment.text,
                        isMarked: marked.contains(index),
                        anchor: Self.segmentAnchor(index)
                    )
                    .modifier(MatchAnchor(anchor: Self.segmentAnchor(index)))
                }
            }
            .padding(.horizontal, PastelMetrics.screenMargin)
        } else {
            Text("No transcript yet. This lecture has not finished syncing.")
                .murmurText(.captionMuted)
                .foregroundStyle(palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PastelMetrics.screenMargin)
        }
    }

    @ViewBuilder
    private func transcriptRowView(time: String, text: String, isMarked: Bool, anchor: String) -> some View {
        if let query = activeSearchQuery {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
            layout {
                VStack(alignment: .leading, spacing: 6) {
                    Text(time)
                        .murmurText(isMarked ? .markTimeMarked : .cardMeta)
                        .foregroundStyle(isMarked ? palette.fill(for: tint) : palette.inkQuiet)
                    if isMarked && !typeSize.isAccessibilitySize {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.fill(for: tint))
                            .accessibilityHidden(true)
                    }
                }
                .frame(minWidth: typeSize.isAccessibilitySize ? nil : 48, alignment: .leading)

                Text(searchText(text, query: query, key: Self.key(anchor, 0), style: .body, onCard: false))
                .murmurText(.body)
                .modifier(OccurrenceMarker(
                    prefix: occurrencePrefix(text, query: query, key: Self.key(anchor, 0), style: .body, onCard: false),
                    style: .body
                ))
                .foregroundStyle(palette.inkBody)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, isMarked ? 14 : 0)
                .overlay(alignment: .leading) {
                    if isMarked {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(palette.fill(for: tint))
                            .frame(width: 3)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(isMarked ? "Marked, \(time). \(text)" : "\(time). \(text)")
        } else {
            TranscriptRow(time: time, text: text, isMarked: isMarked)
        }
    }

    /// The indices of the segments a mark falls in.
    private func markedSegments(in detail: CaptureDetail) -> Set<Int> {
        guard let segments = detail.transcript?.segments, !segments.isEmpty else { return [] }
        var result = Set<Int>()
        for mark in detail.bookmarks {
            if let index = segments.lastIndex(where: { $0.startMs <= mark.atMs }) {
                result.insert(index)
            }
        }
        return result
    }

    // MARK: - Loading failed

    private func loadFailure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Could not load this lecture")
                .murmurText(.noteHeading)
                .foregroundStyle(palette.ink)
            Text(message)
                .murmurText(.captionMuted)
                .foregroundStyle(palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
            PastelButton(title: "Try again", systemImage: "arrow.clockwise", kind: .secondary) {
                Task { await reload() }
            }
        }
        .padding(.horizontal, PastelMetrics.screenMargin)
        .padding(.top, 24)
    }

    // MARK: - Google Drive

    /// Quiet on failure: a server without Drive export, or a lecture never exported, has no line.
    private func loadDriveLocations() async {
        guard !isPreview, fence.holds, let api = DriveExportCenter.shared.api else { return }
        let found = (try? await api.captureExports(captureId: summary.id)) ?? []
        guard fence.holds else { return }
        driveLocations = found
    }

    // MARK: - Search match bar (Paper S3)

    /// "2 of 5 matches for “eigen”", previous, next and Done. At accessibility sizes the words get
    /// their own line above the controls instead of being cut off, and the controls sit 8pt apart.
    private func searchMatchBar(query: String) -> some View {
        let hits = searchHits
        let titleMatched = title.range(of: query, options: DetailSearch.options) != nil
        let index = hits.isEmpty ? nil : min(currentMatchIndex, hits.count - 1)
        let status = DetailSearch.status(query: query, index: index, count: hits.count, titleMatched: titleMatched)
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))

        return layout {
            Text(status)
                .murmurText(.captionMutedTabular)
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 14)
                .padding(.top, stacked ? 12 : 0)
                .accessibilityAddTraits(.updatesFrequently)

            HStack(spacing: 8) {
                if hits.count > 1 {
                    matchStepButton(systemImage: "chevron.up", label: "Previous match") {
                        go(to: DetailSearch.previous(before: currentMatchIndex, count: hits.count), in: hits, announce: true)
                    }
                    matchStepButton(systemImage: "chevron.down", label: "Next match") {
                        go(to: DetailSearch.next(after: currentMatchIndex, count: hits.count), in: hits, announce: true)
                    }
                }
                if stacked { Spacer(minLength: 0) }
                Button {
                    activeSearchQuery = nil
                } label: {
                    // The hit frame is the label's, so the whole 44pt area answers the tap.
                    Text("Done")
                        .murmurText(.button)
                        .foregroundStyle(palette.fill(for: tint))
                        .padding(.horizontal, 12)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Stops highlighting matches")
            }
            .padding(.leading, stacked ? 6 : 0)
        }
        .background(
            palette.control,
            in: RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        )
        .accessibilityElement(children: .contain)
    }

    private func matchStepButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Make `hits[index]` current: switch to its tab, open the full transcript if it is there,
    /// ask for one scroll, and tell VoiceOver where it landed.
    private func go(to index: Int, in hits: [DetailSearch.Hit], announce: Bool) {
        guard hits.indices.contains(index) else { return }
        let hit = hits[index]
        currentMatchIndex = index
        currentHit = hit
        let tab: Section = hit.tab == .notes ? .notes : .transcript
        if section != tab { section = tab }
        if hit.tab == .transcript { showsFullTranscriptWhileProcessing = true }
        requestScroll(to: hit.anchor, toOccurrence: true)
        if announce {
            AccessibilityNotification.Announcement(
                DetailSearch.announcement(index: index, count: hits.count, tab: hit.tab)
            ).post()
        }
    }

    /// A mark's moment in the transcript.
    private func jumpToSegment(_ index: Int) {
        section = .transcript
        showsFullTranscriptWhileProcessing = true
        requestScroll(to: Self.segmentAnchor(index))
    }

    private func requestScroll(to anchor: String, toOccurrence: Bool = false) {
        currentOccurrenceFrame = nil
        scrollCorrections = 0
        isScrollSettled = false
        scrollRequest = ScrollRequest(anchor: anchor, toOccurrence: toOccurrence)
        // The correction window closes on its own, so a reader scrolling away later is not pulled
        // back. Replaced (and so cancelled) by the next request.
        let token = scrollRequest?.token
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            if scrollRequest?.token == token { isScrollSettled = true }
        }
    }

    /// The hits were recomputed: keep the current one by place, and make the first jump as soon
    /// as there is something to jump to.
    private func reconcileHits(_ hits: [DetailSearch.Hit]) {
        guard let result = DetailSearch.reconciled(current: currentHit, previousIndex: currentMatchIndex, in: hits) else {
            currentHit = nil
            currentMatchIndex = 0
            return
        }
        let index = result.index
        if initialJump.shouldJump(hitCount: hits.count) {
            go(to: index, in: hits, announce: false)
        } else if result.replaced {
            // The selected hit is gone or moved: follow its replacement, to its tab if that is
            // another one, and say where it is now.
            go(to: index, in: hits, announce: true)
        } else {
            currentMatchIndex = index
            currentHit = hits[index]
        }
    }

    private var currentMatchContext: CurrentMatch? {
        guard activeSearchQuery != nil, let currentHit else { return nil }
        return CurrentMatch(hit: currentHit, frame: $currentOccurrenceFrame)
    }

    private var searchHits: [DetailSearch.Hit] {
        guard let query = activeSearchQuery, let detail else { return [] }
        return DetailSearch.hits(for: query, in: searchFields(in: detail))
    }

    // Anchors and keys, shared by the rows and `searchFields(in:)`.
    static func sectionAnchor(_ index: Int) -> String { "note-section-\(index)" }
    static func itemAnchor(_ prefix: String, _ index: Int) -> String { "\(prefix)-item-\(index)" }
    static func segmentAnchor(_ index: Int) -> String { "transcript-segment-\(index)" }
    static func key(_ anchor: String, _ part: Int) -> String { "\(anchor)#\(part)" }

    /// Every searchable text, in reading order, with the same anchor and key its row draws with.
    private func searchFields(in detail: CaptureDetail) -> [DetailSearch.Field] {
        var fields: [DetailSearch.Field] = []
        func add(_ text: String, _ anchor: String, _ part: Int, tab: DetailSearch.Tab = .notes) {
            fields.append(DetailSearch.Field(tab: tab, anchor: anchor, key: Self.key(anchor, part), text: text))
        }

        if let note = detail.latestNotes {
            for (sectionIndex, noteSec) in note.sections.inReadingOrder.enumerated() {
                let prefix = Self.sectionAnchor(sectionIndex)
                switch noteSec {
                case .summary(let text):
                    add(text, prefix, 0)
                case .keyPoints(let points):
                    for (idx, point) in points.enumerated() { add(point, Self.itemAnchor(prefix, idx), 0) }
                case .outline(let items):
                    for (idx, item) in items.enumerated() {
                        let anchor = Self.itemAnchor(prefix, idx)
                        add(item.heading, anchor, 0)
                        for (p, point) in item.points.enumerated() { add(point, anchor, p + 1) }
                    }
                case .actionItems(let actions):
                    for (idx, action) in actions.enumerated() { add(action.text, Self.itemAnchor(prefix, idx), 0) }
                case .definitions(let defs):
                    for (idx, def) in defs.enumerated() {
                        let anchor = Self.itemAnchor(prefix, idx)
                        add(def.term, anchor, 0)
                        add(def.definition, anchor, 1)
                    }
                case .examQuestions(let questions):
                    for (idx, q) in questions.enumerated() {
                        let anchor = Self.itemAnchor(prefix, idx)
                        add(q.question, anchor, 0)
                        add(q.answer, anchor, 1)
                    }
                case .subject(let subject):
                    for (idx, item) in subject.items.enumerated() {
                        let anchor = Self.itemAnchor(prefix, idx)
                        switch item {
                        case .text(let line):
                            add(line, anchor, 0)
                        case .record(let values):
                            for (f, field) in values.enumerated() { add(field.value, anchor, f) }
                        }
                    }
                }
            }
        }

        if let transcript = detail.transcript {
            for (idx, segment) in transcript.segments.enumerated() {
                add(segment.text, Self.segmentAnchor(idx), 0, tab: .transcript)
            }
        }
        return fields
    }

    private func hasTranscript(_ detail: CaptureDetail) -> Bool {
        !(detail.transcript?.segments.isEmpty ?? true)
    }

    private func canExport(_ detail: CaptureDetail) -> Bool {
        LectureExportRule.canExport(
            hasNotes: detail.latestNotes != nil, hasTranscript: hasTranscript(detail), status: detail.status
        )
    }

    // MARK: - This version

    /// Which model wrote these notes, and how to ask for a better set.
    ///
    /// The model name is not trivia. Automatic generation and an explicit regeneration run on
    /// different providers, and the backend records whichever model actually answered — so this is
    /// the only way a reader can tell which of the two produced what they are looking at.
    @ViewBuilder
    private var versionSheet: some View {
        if let detail, let note = detail.latestNotes {
            DriveSheetBody(title: "This version") {
                VStack(alignment: .leading, spacing: 12) {
                    versionRow("Generated by", Self.friendlyModelName(note.model))
                    versionRow("Generated", note.generatedAt.formatted(date: .abbreviated, time: .shortened))
                    if detail.notes.count > 1 {
                        Text("\(detail.notes.count) versions kept. This is the newest.")
                            .murmurText(.footnote)
                            .foregroundStyle(palette.inkQuiet)
                    }

                    PastelButton(
                        title: isRegenerating ? "Requesting…" : "Regenerate on a better model",
                        systemImage: "sparkles", kind: .secondary, fullWidth: true
                    ) {
                        Task { await regenerate() }
                    }
                    // The server leaves an unfinished job alone, so the button's only possible
                    // effect while one is in flight would be to say "already running".
                    .disabled(isRegenerating || isGenerating(detail) || isOffline)

                    // Said plainly because otherwise the button reads as destructive. It is not:
                    // the regeneration is stored as an additional version.
                    Text(regenerationNotice ?? regenerateCaption(for: detail))
                        .murmurText(.footnote)
                        .foregroundStyle(palette.inkQuiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    palette.groundRaised,
                    in: RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
                )
                .padding(.horizontal, PastelMetrics.screenMargin)
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(palette.ground)
        }
    }

    /// A label and value on `raised`: `tertiary` and white, both ≥ 4.5:1 there.
    private func versionRow(_ label: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).murmurText(.row).foregroundStyle(palette.ink)
                Spacer(minLength: 8)
                Text(value).murmurText(.row).foregroundStyle(palette.inkMuted)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label).murmurText(.row).foregroundStyle(palette.ink)
                Text(value).murmurText(.row).foregroundStyle(palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func regenerateCaption(for detail: CaptureDetail) -> String {
        isGenerating(detail)
            ? "Available again once the version in progress finishes."
            : "Adds a new version on a different, stronger model. This one is kept either way."
    }

    // MARK: - Shareable plain-text notes

    private func shareableNotesText(_ detail: CaptureDetail) -> String {
        var lines: [String] = [title, metaLine]
        guard let note = detail.latestNotes else { return lines.joined(separator: "\n") }
        for noteSec in note.sections.inReadingOrder {
            lines.append("")
            switch noteSec {
            case .summary(let text):
                lines.append("Summary")
                lines.append(text)
            case .keyPoints(let points):
                lines.append("Key points")
                lines.append(contentsOf: points.map { "• \($0)" })
            case .outline(let items):
                lines.append("Outline")
                for item in items {
                    lines.append(item.heading)
                    lines.append(contentsOf: item.points.map { "  • \($0)" })
                }
            case .actionItems(let actions):
                lines.append("Action items")
                for action in actions {
                    let suffix = action.owner.map { " (\($0))" } ?? ""
                    lines.append("• \(action.text)\(suffix)")
                }
            case .definitions(let defs):
                lines.append("Definitions")
                for def in defs { lines.append("• \(def.term): \(def.definition)") }
            case .examQuestions(let qs):
                lines.append("Practice questions")
                for q in qs {
                    lines.append("Q: \(q.question)")
                    lines.append("A: \(q.answer)")
                }
            case .subject(let subj):
                lines.append(SectionCatalogue.heading(for: subj.key))
                for item in subj.items {
                    switch item {
                    case .text(let line):
                        lines.append("• \(line)")
                    case .record(let fields):
                        lines.append(fields.map(\.value).joined(separator: " — "))
                    }
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Renaming, filing and deleting

    /// Everything that changes or destroys this recording, behind one control.
    ///
    /// Behind a menu rather than on the bar, and that placement is the point for the last item: a
    /// destructive action with no undo should take two deliberate taps and a confirmation.
    private var editMenu: some View {
        Menu {
            Button {
                Task { await reload() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }

            Button {
                renamedTitle = title
                isRenaming = true
            } label: {
                Label("Rename", systemImage: "pencil")
            }

            Button {
                isMovingToFolder = true
            } label: {
                Label("Move to folder…", systemImage: "folder")
            }

            if let detail, detail.latestNotes != nil || detail.transcript != nil {
                Button {
                    Task { await regenerate() }
                } label: {
                    Label(isRegenerating ? "Requesting…" : "Regenerate notes", systemImage: "sparkles")
                }
                .disabled(isRegenerating || isGenerating(detail) || isOffline)
            }

            if detail?.latestNotes != nil {
                Button {
                    isShowingVersion = true
                } label: {
                    Label("This version…", systemImage: "info.circle")
                }
            }

            if !driveLocations.isEmpty {
                Divider()
                openInDriveMenuItems
            }

            Divider()

            Button(role: .destructive) {
                isConfirmingDelete = true
            } label: {
                Label("Delete lecture", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis").pastelControl()
        }
        .accessibilityLabel("More")
    }

    /// What is lost, named, before anything is lost. The same promise the library's dialog makes,
    /// because it is the same delete.
    private var deletionWarning: String {
        let versions = detail?.notes.count ?? 0
        let notes: String
        switch versions {
        case 0: notes = "any notes it would have had"
        case 1: notes = "its notes"
        default: notes = "all \(versions) versions of its notes"
        }
        return """
        Its transcript, its marks and \(notes) are deleted with it, \
        on the server and on this phone. Nothing brings this one back.
        """
    }

    private var presentations: DetailPresentations {
        DetailPresentations(
            summary: summary,
            title: title,
            folderId: folderId,
            folders: folders,
            driveLocations: driveLocations,
            exportsTranscriptOnly: detail.map { $0.latestNotes == nil && hasTranscript($0) } ?? false,
            deletionWarning: deletionWarning,
            isExportingToDrive: $isExportingToDrive,
            isMovingToFolder: $isMovingToFolder,
            wantsNewFolder: $wantsNewFolder,
            isCreatingFolder: $isCreatingFolder,
            isRenaming: $isRenaming,
            renamedTitle: $renamedTitle,
            isConfirmingDelete: $isConfirmingDelete,
            error: Binding(get: { detail != nil ? error : nil }, set: { error = $0 }),
            onExportFinished: { Task { await loadDriveLocations() } },
            onFile: { targetId in Task { await file(into: targetId) } },
            onCreateFolderAndMove: { intent in Task { await createFolderAndMove(intent) } },
            onRename: { Task { await commitRename() } },
            onDelete: { Task { await delete() } }
        )
    }

    private func makeClient() -> MurmurAPIClient? {
        // Never the next enrolment's key for a screen of the last one.
        guard !isPreview, fence.holds, let key = DeviceEnrolment.deviceKey else { return nil }
        return MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
    }

    /// Folders are cheap to list and there are tens of them, so this is its own small fetch rather
    /// than something bolted onto `reload()` — a failure to load folders must not be able to stop
    /// the notes and the transcript from appearing.
    private func loadFolders() async {
        guard let client = makeClient() else { return }
        // A failed read keeps the folders already loaded; an empty list would say there are none.
        guard let loaded = try? await client.listFolders(), fence.holds else { return }
        folders = loaded
    }

    private func commitRename() async {
        guard let client = makeClient() else { return }
        do {
            // `.rename(to:)` and nothing hand-built: it is what guarantees the request carries no
            // `folderId` key at all, and a rename that sent `folderId: null` would take this
            // recording out of its folder with nothing on screen to say so.
            let update = try CaptureUpdate.rename(to: renamedTitle)
            try await client.updateCapture(id: summary.id, update)
            guard fence.holds else { return }
            if let title = update.title {
                fence.post(.renamed(captureId: summary.id, title: title))
            }
            await SyncActivity.shared.publish(.capturesChanged)
            await reload()
        } catch {
            guard fence.holds else { return }
            self.error = Self.plainError(for: error)
        }
    }

    private func file(into folderId: String?, turn: CaptureMoveFence.Turn? = nil) async {
        // The app's one move fence: a later move of this lecture, from here or the Library, wins.
        let turn = turn ?? CaptureMoveFence.shared.begin(summary.id)
        guard let client = makeClient(), CaptureMoveFence.shared.isCurrent(turn) else { return }
        do {
            try await client.updateCapture(id: summary.id, .file(into: folderId))
            guard fence.holds else { return }
            fence.post(.moved(captureId: summary.id, toFolderId: folderId))
            await SyncActivity.shared.publish(.capturesChanged)
            await reload()
        } catch {
            guard fence.holds else { return }
            self.error = Self.plainError(for: error)
        }
    }

    private func createFolderAndMove(_ intent: FolderEditIntent) async {
        let turn = CaptureMoveFence.shared.begin(summary.id)
        guard let client = makeClient() else { return }
        do {
            let created = try await client.createFolder(
                name: intent.name, tint: intent.tint.tint, subject: intent.subject
            )
            guard fence.holds else { return }
            // The folder exists whether or not the move below succeeds.
            await SyncActivity.shared.publish(.capturesChanged)
            await loadFolders()
            await file(into: created.id, turn: turn)
        } catch {
            guard fence.holds else { return }
            self.error = Self.plainError(for: error)
        }
    }

    /// Delete the recording and leave, in that order — dismissed only after the server confirms,
    /// so a failed delete cannot leave the user in a library that says it is gone.
    private func delete() async {
        guard let client = makeClient() else { return }
        do {
            try await client.deleteCapture(id: summary.id)
            guard fence.holds else { return }
            fence.post(.removed(captureId: summary.id))
            await SyncActivity.shared.publish(.capturesChanged)
            guard fence.holds else { return }
            dismiss()
        } catch {
            guard fence.holds else { return }
            self.error = Self.plainError(for: error)
        }
    }

    // MARK: - Loading

    private func load() async {
        guard detail == nil else { return }
        await reload()
    }

    /// Fetch the capture again, whatever is already on screen. Does not clear `detail` on failure:
    /// a refresh that could not reach the server leaves the notes where they were.
    private func reload() async {
        guard !isPreview, !isLoading, fence.holds, let key = DeviceEnrolment.deviceKey else { return }
        isLoading = true
        defer { isLoading = false }

        let client = MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        do {
            let fetched = try await client.fetchCapture(id: summary.id)
            guard fence.holds else { return }
            detail = fetched

            if isGenerating(fetched) {
                // Refreshing is the moment to push the queue, exactly as the library does. Safe
                // against the event subscription, which also calls this: a nudge publishes only
                // when a job *finishes*, and a finished capture is no longer `generating`.
                NoteQueueNudger.shared.nudge()
            } else {
                // The work this notice was describing has landed (or been abandoned).
                regenerationNotice = nil
            }
        } catch {
            guard fence.holds else { return }
            self.error = Self.plainError(for: error)
        }
    }

    /// Ask the server for a fresh attempt on the premium model. Queues rather than generates — the
    /// endpoint answers 202 and the notes appear minutes later — so this pushes the queue and
    /// returns.
    private func regenerate() async {
        guard !isPreview, !isRegenerating, fence.holds, let key = DeviceEnrolment.deviceKey else { return }
        isRegenerating = true
        defer { isRegenerating = false }

        let client = MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        do {
            let queued = try await client.regenerateNotes(captureId: summary.id)
            guard fence.holds else { return }
            regenerationNotice = queued.alreadyRunning
                ? "A version was already being written, so that one was left to finish rather than restarted. It appears here when it is ready."
                : "Queued on a different, stronger model. This takes a few minutes; anything already here is kept."
            NoteQueueNudger.shared.nudge()
            await reload()
        } catch {
            guard fence.holds else { return }
            self.error = Self.plainError(for: error)
        }
    }

    private static func plainError(for error: Error) -> String {
        if case .transport(let detail)? = error as? APIError,
           OfflineErrors.isOffline(transportDetail: detail) {
            return "You’re offline. Check your connection and try again."
        }
        if OfflineErrors.isOffline(error) {
            return "You’re offline. Check your connection and try again."
        }
        if let apiError = error as? APIError {
            switch apiError {
            case .unauthorized:
                return "This iPhone isn’t authorised with Murmur. Connect it again in Settings."
            case .forbidden:
                return "Murmur didn’t accept that request. Check your connection in Settings."
            case .transport:
                return "Can’t reach Murmur. Check your connection and try again."
            case .server:
                return "Murmur is having trouble right now. Try again in a moment."
            case .notConfigured:
                return "Murmur isn’t set up for that yet."
            case .rejected:
                return "Murmur couldn’t complete that request. Try again in a moment."
            }
        }
        if error is URLError {
            return "Can’t reach Murmur. Check your connection and try again."
        }
        return "Try again in a moment."
    }

    /// Turn a raw backend model ID (such as `gemini-2.5-flash-001` or `claude-sonnet-4-5-20250929`)
    /// into a readable name without exposing internal version stamps.
    private static func friendlyModelName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Standard" }
        // Strip provider prefix like "google/" or "anthropic/".
        let bare = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        let parts = bare.split(separator: "-").map(String.init)
        // Drop trailing date or build stamps (e.g. 20250929, 001, preview, latest).
        let cleaned = parts.filter { part in
            if part.count == 8 && part.allSatisfy(\.isNumber) { return false }
            if part.count == 3 && part.allSatisfy(\.isNumber) { return false }
            let lower = part.lowercased()
            return lower != "preview" && lower != "latest" && lower != "exp"
        }
        let formatted = cleaned.map { token -> String in
            let lower = token.lowercased()
            if lower == "gpt" { return "GPT" }
            if lower == "o1" || lower == "o3" || lower == "o4" { return lower }
            return lower.prefix(1).uppercased() + lower.dropFirst()
        }
        return formatted.isEmpty ? trimmed : formatted.joined(separator: " ")
    }
}

// MARK: - What the screen is showing

/// Where a lecture is, decided once from the same `CardTreatment` the library's card uses, so the
/// card and this screen cannot disagree.
struct DetailState {

    enum Phase {
        /// Notes to read (or nothing in flight and nothing failed).
        case ready
        /// Still on its way: the stage squares and the step panel.
        case onItsWay(StageStrip)
        /// No notes, and nothing will move without a person.
        case failed(StageStrip, chip: String, showsAlertGlyph: Bool)
    }

    let phase: Phase

    init(detail: CaptureDetail, queueNote: String?) {
        let summary = CaptureSummary(
            id: detail.id, type: detail.type, title: detail.title, startedAt: detail.startedAt,
            durationSeconds: detail.durationSeconds, status: detail.status,
            hasNotes: detail.latestNotes != nil, noteFailure: detail.noteFailure,
            folderId: detail.folderId
        )
        switch CardTreatment.of(summary, queueNote: queueNote) {
        case .filled:
            phase = .ready
        case .outline(let strip):
            phase = .onItsWay(strip)
        case .rimmed(let chip, let glyph):
            let strip = StageStrip.of(summary, queueNote: queueNote)
                ?? StageStrip(stages: [.done, .done, .done, .failed], words: chip, needsAttention: true)
            phase = .failed(strip, chip: chip, showsAlertGlyph: glyph)
        }
    }
}

// MARK: - Sheets, alerts and dialogs

/// Every presentation the note screen owns, in one modifier so the screen's `body` stays small
/// enough for the type checker.
private struct DetailPresentations: ViewModifier {
    let summary: CaptureSummary
    let title: String
    let folderId: String?
    let folders: [Folder]
    let driveLocations: [CaptureExportLocation]
    let exportsTranscriptOnly: Bool
    let deletionWarning: String
    @Binding var isExportingToDrive: Bool
    @Binding var isMovingToFolder: Bool
    @Binding var wantsNewFolder: Bool
    @Binding var isCreatingFolder: Bool
    @Binding var isRenaming: Bool
    @Binding var renamedTitle: String
    @Binding var isConfirmingDelete: Bool
    @Binding var error: String?
    let onExportFinished: () -> Void
    let onFile: (String?) -> Void
    let onCreateFolderAndMove: (FolderEditIntent) -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @Environment(\.murmurTheme) private var theme

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isExportingToDrive) {
                SingleExportSheet(
                    captureId: summary.id,
                    folderId: folderId,
                    existing: driveLocations,
                    onFinished: onExportFinished,
                    transcriptOnly: exportsTranscriptOnly
                )
            }
            .sheet(isPresented: $isMovingToFolder, onDismiss: {
                if wantsNewFolder {
                    wantsNewFolder = false
                    isCreatingFolder = true
                }
            }) {
                MoveToFolderSheet(
                    captureTitle: title,
                    currentFolderId: folderId,
                    folders: folders,
                    onPick: { filing in
                        switch filing {
                        case .folder(let id): onFile(id)
                        case .unfiled: onFile(nil)
                        case .unchanged: break
                        }
                    },
                    onNewFolder: { wantsNewFolder = true }
                )
            }
            .sheet(isPresented: $isCreatingFolder) {
                FolderEditSheet(folder: nil) { intent in
                    onCreateFolderAndMove(intent)
                }
            }
            .alert("Rename lecture", isPresented: $isRenaming) {
                TextField("Name", text: $renamedTitle)
                Button("Cancel", role: .cancel) { }
                Button("Save", action: onRename)
                    // A courtesy. `CaptureUpdate.rename(to:)` is the check that actually holds.
                    .disabled(renamedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .confirmationDialog(
                "Delete “\(title)”?",
                isPresented: $isConfirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Delete lecture", role: .destructive, action: onDelete)
                Button("Keep it", role: .cancel) { }
            } message: {
                Text(deletionWarning)
            }
            // Once the lecture is on screen a failure from a refresh or a regeneration needs
            // somewhere to go. A real binding, not `.constant`, so a dismissal clears it.
            .alert(
                "Couldn’t finish that",
                isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
            ) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
            // Last, after every alert and dialog: `tint` only reaches what is declared above it.
            .tint(theme.palette.accent)
    }
}

#if DEBUG
/// Sample contents for `CaptureDetailView(summary:preview:)`.
struct DetailPreview {
    var detail: CaptureDetail
    var folders: [Folder] = []
    var driveLocations: [CaptureExportLocation] = []
    var isOffline = false
    var section: CaptureDetailView.Section = .notes
}
#endif

// MARK: - The current search match

/// The match the bar is on, for the rows that draw it: which occurrence to fill, and where to
/// report the row's frame so a jump can check it landed.
struct CurrentMatch {
    let hit: DetailSearch.Hit
    let frame: Binding<CGRect?>
}

extension EnvironmentValues {
    @Entry var currentMatch: CurrentMatch? = nil
}

/// A row a search jump can scroll to. The current match's row says so to VoiceOver ("Current
/// match"); the occurrence's own line is marked by `OccurrenceMarker`.
struct MatchAnchor: ViewModifier {
    let anchor: String

    @Environment(\.currentMatch) private var current

    func body(content: Content) -> some View {
        let isCurrent = current?.hit.anchor == anchor
        content
            .id(anchor)
            .accessibilityValue(isCurrent ? Text("Current match") : Text(""))
    }
}

/// Marks the line of the current occurrence inside a text, so a jump can scroll to the word
/// itself rather than the middle of its row.
///
/// The text up to and including the occurrence (`prefix`, styled the same) is laid out invisibly
/// behind the real text at the same width, so it wraps the same way: its last line is the
/// occurrence's line. A marker one line tall sits on that line, carries the scroll id, and
/// reports its frame for the jump's visibility check.
struct OccurrenceMarker: ViewModifier {
    let prefix: AttributedString?
    let style: MurmurTextStyle

    @Environment(\.currentMatch) private var current
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.background(alignment: .topLeading) {
            if let prefix {
                let line = style.scaledSize(for: typeSize) * 1.4
                Text(prefix)
                    .murmurText(style)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(0)
                    .overlay(alignment: .bottomLeading) {
                        Color.clear
                            .frame(width: 1, height: line)
                            .id(CaptureDetailView.occurrenceAnchor)
                            .onGeometryChange(for: CGRect.self) { proxy in
                                proxy.frame(in: .named(CaptureDetailView.scrollSpace))
                            } action: { frame in
                                current?.frame.wrappedValue = frame
                            }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
