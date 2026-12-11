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
    @State private var currentMatchIndex = 0
    @State private var didInitialSearchScroll = false

    /// Set when tapping a `MarkQuoteCard` to jump to that moment in the transcript.
    @State private var scrollToTranscriptSegment: Int?

    /// While processing, shows a 3-segment transcript preview until the reader taps "Read the whole transcript".
    @State private var showsFullTranscriptWhileProcessing = false

    /// Whether the phone has a network path. "Try again" waits for one.
    private let network = NetworkStatus.shared

    enum Section: String, CaseIterable {
        case notes = "Notes"
        case transcript = "Transcript"
        case marks = "Marks"
    }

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
    }

    private var screen: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                controlRow
                    .padding(.bottom, 6)

                if let query = activeSearchQuery, let detail {
                    searchMatchBar(query: query, detail: detail, proxy: proxy)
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
            }
            .background(palette.ground.ignoresSafeArea())
            .onChange(of: detail != nil) { _, hasDetail in
                guard hasDetail, !didInitialSearchScroll, let query = activeSearchQuery, let detail else { return }
                didInitialSearchScroll = true
                let matches = searchMatches(for: query, in: detail)
                if let first = matches.first {
                    currentMatchIndex = 0
                    jump(to: first, proxy: proxy)
                }
            }
            .onAppear {
                if !didInitialSearchScroll, let query = activeSearchQuery, let detail {
                    didInitialSearchScroll = true
                    let matches = searchMatches(for: query, in: detail)
                    if let first = matches.first {
                        currentMatchIndex = 0
                        jump(to: first, proxy: proxy)
                    }
                }
            }
            .onChange(of: scrollToTranscriptSegment) { _, target in
                guard let target else { return }
                section = .transcript
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(60))
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("transcript-segment-\(target)", anchor: .center)
                    }
                    scrollToTranscriptSegment = nil
                }
            }
        }
    }

    // MARK: - Header

    /// Back on the left; Share/Export (only when notes are ready) and More on the right. 52pt controls.
    private var controlRow: some View {
        HStack(spacing: 10) {
            RoundIconControl(systemImage: "chevron.left", accessibilityLabel: "Back") { dismiss() }
            Spacer(minLength: 8)
            if isLoading && detail != nil {
                ProgressView().tint(palette.inkMuted)
            }
            if let detail, detail.latestNotes != nil {
                shareMenu(detail)
            }
            editMenu
        }
        .padding(.horizontal, PastelMetrics.screenMargin)
        .padding(.top, 6)
    }

    private func shareMenu(_ detail: CaptureDetail) -> some View {
        Menu {
            ShareLink(item: shareableNotesText(detail)) {
                Label("Share notes…", systemImage: "square.and.arrow.up")
            }
            Button {
                isExportingToDrive = true
            } label: {
                Label(DriveExportText.exportToDriveMenuItem, systemImage: "externaldrive")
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
                        isMarked: marked.contains(index)
                    )
                    .id("transcript-segment-\(index)")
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
            .background(shape.fill(palette.ground))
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
            VStack(alignment: .leading, spacing: 10) {
                DarkChip(text: "New version failed", showsAlertGlyph: true)
                Text("\(failure) These notes are the earlier version.")
                    .murmurText(.captionMuted)
                    .foregroundStyle(palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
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
    @ViewBuilder
    private func noteSection(_ section: NoteSections.Section, sectionIndex: Int) -> some View {
        let prefix = "note-section-\(sectionIndex)"
        switch section {
        case .summary(let text):
            NoteSection("Summary") {
                bodyTextView(text)
                    .id(prefix)
            }

        case .keyPoints(let points):
            NoteSection("Key points") {
                ForEach(points.indices, id: \.self) { index in
                    bulletView(points[index])
                        .id("\(prefix)-item-\(index)")
                }
            }

        case .outline(let outline):
            NoteSection("Outline") {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(outline.indices, id: \.self) { index in
                        outlineRow(outline[index])
                            .id("\(prefix)-item-\(index)")
                    }
                }
            }

        case .actionItems(let actions):
            NoteSection("Action items") {
                ForEach(actions.indices, id: \.self) { index in
                    let item = actions[index]
                    VStack(alignment: .leading, spacing: 2) {
                        bulletView(item.text)
                        if let owner = item.owner {
                            Text(owner)
                                .murmurText(.captionMuted)
                                .foregroundStyle(palette.inkQuiet)
                                .padding(.leading, 18)
                        }
                    }
                    .id("\(prefix)-item-\(index)")
                }
            }

        case .definitions(let definitions):
            NoteSection("Definitions") {
                if !typeSize.isAccessibilitySize && definitions.count >= 2 {
                    MasonryLayout(columns: 2, spacing: PastelMetrics.cardGap) {
                        ForEach(definitions.indices, id: \.self) { index in
                            let def = definitions[index]
                            recordCardView(fields: [
                                .init(value: def.term, isTitle: true),
                                .init(value: def.definition),
                            ])
                            .id("\(prefix)-item-\(index)")
                            .masonrySpansAllColumns(def.term.count + def.definition.count > 140 || def.definition.contains("\n"))
                        }
                    }
                } else {
                    ForEach(definitions.indices, id: \.self) { index in
                        let def = definitions[index]
                        recordCardView(fields: [
                            .init(value: def.term, isTitle: true),
                            .init(value: def.definition),
                        ])
                        .id("\(prefix)-item-\(index)")
                    }
                }
            }

        case .examQuestions(let questions):
            NoteSection("Practice questions") {
                ForEach(questions.indices, id: \.self) { index in
                    recordCardView(fields: [
                        .init(value: questions[index].question, isTitle: true),
                        .init(label: "Answer", value: questions[index].answer),
                    ])
                    .id("\(prefix)-item-\(index)")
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

    @ViewBuilder
    private func bodyTextView(_ text: String) -> some View {
        if let query = activeSearchQuery {
            Text(SubjectSectionView.attributed(
                text, query: query, style: .body, typeSize: typeSize,
                emphasis: palette.fill(for: tint)
            ))
            .murmurText(.body)
            .foregroundStyle(palette.inkBody)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            NoteBodyText(text)
        }
    }

    @ViewBuilder
    private func bulletView(_ text: String) -> some View {
        if activeSearchQuery != nil {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(palette.fill(for: tint))
                    .frame(width: 6, height: 6)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                    .accessibilityHidden(true)
                bodyTextView(text)
            }
        } else {
            NoteBullet(text)
        }
    }

    @ViewBuilder
    private func recordCardView(fields: [NoteRecordCard.Field]) -> some View {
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
                        Text(SubjectSectionView.attributed(
                            field.value, query: query, style: style, typeSize: typeSize,
                            emphasis: palette.inkOnCard, underline: true
                        ))
                        .murmurText(style)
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
    private func outlineRow(_ item: NoteSections.OutlineItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Group {
                    if let query = activeSearchQuery {
                        Text(SubjectSectionView.attributed(
                            item.heading, query: query, style: .rowSelected,
                            typeSize: typeSize, emphasis: palette.fill(for: tint)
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
                bulletView(item.points[index])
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
            return "Note generation did not succeed for this recording. The transcript is complete, and you can try again on a stronger model."
        case "failed":
            return "This recording did not finish processing. The transcript has whatever arrived; you can still ask for notes."
        case "generating":
            return "Notes are being written now. This takes a few minutes for a long lecture."
        case "transcribing", "syncing":
            return "This recording is still on its way. Notes are written once its transcript reaches Murmur’s server."
        default:
            return "No notes have been written for this recording yet."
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
                scrollToTranscriptSegment = segIndex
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
                        isMarked: marked.contains(index)
                    )
                    .id("transcript-segment-\(index)")
                }
            }
            .padding(.horizontal, PastelMetrics.screenMargin)
        } else {
            Text("No transcript yet. This recording has not finished syncing.")
                .murmurText(.captionMuted)
                .foregroundStyle(palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PastelMetrics.screenMargin)
        }
    }

    @ViewBuilder
    private func transcriptRowView(time: String, text: String, isMarked: Bool) -> some View {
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

                Text(SubjectSectionView.attributed(
                    text, query: query, style: .body, typeSize: typeSize,
                    emphasis: palette.fill(for: tint)
                ))
                .murmurText(.body)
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
        guard !isPreview, let api = DriveExportCenter.shared.api else { return }
        driveLocations = (try? await api.captureExports(captureId: summary.id)) ?? []
    }

    // MARK: - Search match bar (Paper S3)

    private struct DetailMatch: Equatable {
        let tab: Section
        let scrollID: String
    }

    private func searchMatchBar(query: String, detail: CaptureDetail, proxy: ScrollViewProxy) -> some View {
        let matches = searchMatches(for: query, in: detail)
        let titleMatched = title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        let safeIndex = matches.isEmpty ? 0 : min(currentMatchIndex, matches.count - 1)
        let labelText: String = {
            if !matches.isEmpty {
                let word = matches.count == 1 ? "match" : "matches"
                return "\(safeIndex + 1) of \(matches.count) \(word) for “\(query)”"
            }
            if titleMatched {
                return "Title matches “\(query)”"
            }
            return "No matches for “\(query)”"
        }()

        return HStack(spacing: 4) {
            Text(labelText)
                .murmurText(.captionMutedTabular)
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 14)

            if matches.count > 1 {
                Button {
                    let next = (safeIndex - 1 + matches.count) % matches.count
                    currentMatchIndex = next
                    jump(to: matches[next], proxy: proxy)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Previous match")

                Button {
                    let next = (safeIndex + 1) % matches.count
                    currentMatchIndex = next
                    jump(to: matches[next], proxy: proxy)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next match")
            }

            Button("Done") {
                activeSearchQuery = nil
            }
            .murmurText(.button)
            .foregroundStyle(palette.fill(for: tint))
            .padding(.horizontal, 12)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
        }
        .background(
            palette.control,
            in: RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        )
    }

    private func jump(to match: DetailMatch, proxy: ScrollViewProxy) {
        let needsTabSwitch = section != match.tab
        if needsTabSwitch {
            section = match.tab
        }
        if match.tab == .transcript {
            showsFullTranscriptWhileProcessing = true
        }
        Task { @MainActor in
            if needsTabSwitch {
                try? await Task.sleep(for: .milliseconds(60))
            }
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(match.scrollID, anchor: .center)
            }
        }
    }

    private func searchMatches(for query: String, in detail: CaptureDetail) -> [DetailMatch] {
        guard query.count >= 2 else { return [] }
        var found: [DetailMatch] = []

        func appendHits(in text: String, tab: Section, scrollID: String) {
            var start = text.startIndex
            while let range = text.range(
                of: query, options: [.caseInsensitive, .diacriticInsensitive],
                range: start..<text.endIndex
            ) {
                found.append(DetailMatch(tab: tab, scrollID: scrollID))
                start = range.upperBound
            }
        }

        if let note = detail.latestNotes {
            let sections = note.sections.inReadingOrder
            for (sectionIndex, noteSec) in sections.enumerated() {
                let prefix = "note-section-\(sectionIndex)"
                switch noteSec {
                case .summary(let text):
                    appendHits(in: text, tab: .notes, scrollID: prefix)
                case .keyPoints(let points):
                    for (idx, pt) in points.enumerated() {
                        appendHits(in: pt, tab: .notes, scrollID: "\(prefix)-item-\(idx)")
                    }
                case .outline(let items):
                    for (idx, item) in items.enumerated() {
                        let id = "\(prefix)-item-\(idx)"
                        appendHits(in: item.heading, tab: .notes, scrollID: id)
                        for pt in item.points { appendHits(in: pt, tab: .notes, scrollID: id) }
                    }
                case .actionItems(let actions):
                    for (idx, action) in actions.enumerated() {
                        appendHits(in: action.text, tab: .notes, scrollID: "\(prefix)-item-\(idx)")
                    }
                case .definitions(let defs):
                    for (idx, def) in defs.enumerated() {
                        let id = "\(prefix)-item-\(idx)"
                        appendHits(in: def.term, tab: .notes, scrollID: id)
                        appendHits(in: def.definition, tab: .notes, scrollID: id)
                    }
                case .examQuestions(let qs):
                    for (idx, q) in qs.enumerated() {
                        let id = "\(prefix)-item-\(idx)"
                        appendHits(in: q.question, tab: .notes, scrollID: id)
                        appendHits(in: q.answer, tab: .notes, scrollID: id)
                    }
                case .subject(let subj):
                    for (idx, item) in subj.items.enumerated() {
                        let id = "\(prefix)-item-\(idx)"
                        switch item {
                        case .text(let line):
                            appendHits(in: line, tab: .notes, scrollID: id)
                        case .record(let fields):
                            for field in fields { appendHits(in: field.value, tab: .notes, scrollID: id) }
                        }
                    }
                }
            }
        }

        if let transcript = detail.transcript {
            for (idx, segment) in transcript.segments.enumerated() {
                appendHits(in: segment.text, tab: .transcript, scrollID: "transcript-segment-\(idx)")
            }
        }

        return found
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

            if !driveLocations.isEmpty {
                Divider()
                openInDriveMenuItems
            }

            Divider()

            Button(role: .destructive) {
                isConfirmingDelete = true
            } label: {
                Label("Delete recording", systemImage: "trash")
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
        guard !isPreview, let key = DeviceEnrolment.deviceKey else { return nil }
        return MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
    }

    /// Folders are cheap to list and there are tens of them, so this is its own small fetch rather
    /// than something bolted onto `reload()` — a failure to load folders must not be able to stop
    /// the notes and the transcript from appearing.
    private func loadFolders() async {
        guard let client = makeClient() else { return }
        folders = (try? await client.listFolders()) ?? []
    }

    private func commitRename() async {
        guard let client = makeClient() else { return }
        do {
            // `.rename(to:)` and nothing hand-built: it is what guarantees the request carries no
            // `folderId` key at all, and a rename that sent `folderId: null` would take this
            // recording out of its folder with nothing on screen to say so.
            try await client.updateCapture(id: summary.id, CaptureUpdate.rename(to: renamedTitle))
            await SyncActivity.shared.publish(.capturesChanged)
            await reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func file(into folderId: String?) async {
        guard let client = makeClient() else { return }
        do {
            try await client.updateCapture(id: summary.id, .file(into: folderId))
            await SyncActivity.shared.publish(.capturesChanged)
            await reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func createFolderAndMove(_ intent: FolderEditIntent) async {
        guard let client = makeClient() else { return }
        do {
            let created = try await client.createFolder(
                name: intent.name, tint: intent.tint.tint, subject: intent.subject
            )
            await loadFolders()
            await file(into: created.id)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Delete the recording and leave, in that order — dismissed only after the server confirms,
    /// so a failed delete cannot leave the user in a library that says it is gone.
    private func delete() async {
        guard let client = makeClient() else { return }
        do {
            try await client.deleteCapture(id: summary.id)
            await SyncActivity.shared.publish(.capturesChanged)
            dismiss()
        } catch {
            self.error = error.localizedDescription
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
        guard !isPreview, !isLoading, let key = DeviceEnrolment.deviceKey else { return }
        isLoading = true
        defer { isLoading = false }

        let client = MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        do {
            let fetched = try await client.fetchCapture(id: summary.id)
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
            self.error = error.localizedDescription
        }
    }

    /// Ask the server for a fresh attempt on the premium model. Queues rather than generates — the
    /// endpoint answers 202 and the notes appear minutes later — so this pushes the queue and
    /// returns.
    private func regenerate() async {
        guard !isPreview, !isRegenerating, let key = DeviceEnrolment.deviceKey else { return }
        isRegenerating = true
        defer { isRegenerating = false }

        let client = MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        do {
            let queued = try await client.regenerateNotes(captureId: summary.id)
            regenerationNotice = queued.alreadyRunning
                ? "A version was already being written, so that one was left to finish rather than restarted. It appears here when it is ready."
                : "Queued on a different, stronger model. This takes a few minutes; anything already here is kept."
            NoteQueueNudger.shared.nudge()
            await reload()
        } catch {
            self.error = error.localizedDescription
        }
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
                    onFinished: onExportFinished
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
            .alert("Rename recording", isPresented: $isRenaming) {
                TextField("Name", text: $renamedTitle)
                Button("Cancel", role: .cancel) { }
                Button("Save", action: onRename)
                    // A courtesy. `CaptureUpdate.rename(to:)` is the check that actually holds.
                    .disabled(renamedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("A blank name makes a lecture you cannot tell from its neighbours.")
            }
            .confirmationDialog(
                "Delete “\(title)”?",
                isPresented: $isConfirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Delete recording", role: .destructive, action: onDelete)
                Button("Keep it", role: .cancel) { }
            } message: {
                Text(deletionWarning)
            }
            // Once the lecture is on screen a failure from a refresh or a regeneration needs
            // somewhere to go. A real binding, not `.constant`, so a dismissal clears it.
            .alert(
                "Something went wrong",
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
