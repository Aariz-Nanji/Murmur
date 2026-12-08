import MurmurKit
import SwiftUI

/// Home in Design D: what fills the window beside the sidebar while no lecture is open.
///
/// A title block, then the **in-progress strip** (one dashed card per lecture still being written
/// up, two to a row), then the **masonry grid** of every other lecture as a card in its folder's
/// pastel, newest first, with the newest readable note drawn two columns wide where the packing
/// puts it. Measures are the "Library: home" board's: 32 at the sides, 36 above the title, 22
/// between the blocks, 12 between cards.
///
/// The words are `HomePaneText`'s and `LibraryStateText`'s, in MurmurKit. A list that is loading
/// or failed is not an empty library: "No lectures yet." is said only when the list loaded empty,
/// and a failure draws a panel that names it.
struct HomeGrid: View {

    /// "Lectures", or the selected folder's name.
    let heading: ListHeading
    /// Nil while showing the whole library; the folder's name inside a folder (and "Unfiled").
    let folderTitle: String?
    let captures: Load<[CaptureSummary]>
    /// Recordings still on this Mac. Shown in the strip in every state, because they are local:
    /// a Mac that is offline or not connected still has them.
    let waiting: [QueuedCapture]
    let folderName: (String?) -> String?
    let folderTint: (String?) -> FolderTint
    let onOpen: (String) -> Void
    /// Opens the lecture with its transcript showing, from a strip card's "Read transcript".
    var onReadTranscript: (String) -> Void = { _ in }
    let onRetry: () -> Void
    let onConnect: () -> Void
    /// "Show all lectures", beside an empty folder.
    var onShowAll: () -> Void = {}

    /// Read once per rebuild, so every stamp in one pass is relative to the same instant.
    let now = Date()

    @FocusState private var focusedCard: String?

    /// 17/26 regular and 28/34: the empty states' lead and the panel titles. Sizes already on the
    /// ramp, at leadings the tokens do not name.
    private static let lead = PastelTextStyle(17, 26)
    private static let panelTitle = PastelTextStyle(28, 34)
    private static let failureTitle = PastelTextStyle(24, 30)
    private static let failureBody = PastelTextStyle(15, 23)

    var body: some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width - LibraryMetrics.homeMargin * 2)
            let columns = MasonryPacking.columnCount(
                width: width, minColumnWidth: LibraryMetrics.minGridColumn, spacing: LibraryMetrics.cardGap)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    titleBlock
                    content(columns: columns)
                }
                .padding(.horizontal, LibraryMetrics.homeMargin)
                .padding(.top, LibraryMetrics.homeTop)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .topLeading)
            }
        }
        .background(LibraryPalette.charcoal)
    }

    // MARK: - Title

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: LibraryStateText.homeTitle(folderName: folderTitle))
                .pastelText(PastelType.libraryTitle)
                .foregroundStyle(LibraryPalette.textPrimary)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(verbatim: subtitle)
                    .pastelText(PastelType.librarySubtitle)
                    .foregroundStyle(LibraryPalette.textTertiary)
            }
        }
    }

    /// The whole library says how much is still being written up; a folder says how many lectures
    /// it holds. "Loading lectures…" while the list is on its way, nothing when it failed.
    private var subtitle: String? {
        switch captures {
        case .idle, .loading: return LibraryStateText.loadingSubtitle
        case .failed: return nil
        case .loaded(let loaded):
            if folderTitle == nil {
                if loaded.isEmpty && waiting.isEmpty { return nil }
                // The headline counts what the server is writing up. With recordings also
                // waiting on this Mac it would name a smaller number than the strip beneath
                // shows, so the plain count stands in.
                if !waiting.isEmpty { return loaded.isEmpty ? nil : LibraryStateText.lectureCount(loaded.count) }
                return HomePaneText.headline(loaded)
            }
            return LibraryStateText.lectureCount(heading.count ?? loaded.count)
        }
    }

    // MARK: - Content by load state

    @ViewBuilder
    private func content(columns: Int) -> some View {
        switch captures {
        case .idle, .loading:
            strip(inProgress: waitingCards, columns: columns)
            skeleton(columns: columns).padding(.top, LibraryMetrics.homeSectionGap)

        case .failed(let failure):
            failed(failure, columns: columns)

        case .loaded(let items):
            let cards = items.map { card($0) }
            let inProgress = waitingCards + cards.filter { $0.treatment.isInProgress }
            let rest = items.filter { !CardTreatment.of($0).isInProgress }

            strip(inProgress: inProgress, columns: columns)
            if rest.isEmpty && inProgress.isEmpty {
                if folderTitle == nil {
                    firstRun.padding(.top, 28)
                } else {
                    emptyFolder.padding(.top, 28)
                }
            } else if !rest.isEmpty {
                grid(rest, columns: columns).padding(.top, LibraryMetrics.homeSectionGap)
            }
        }
    }

    // MARK: - In-progress strip

    private var waitingCards: [LectureCardContent] {
        waiting.map { LectureCardContent(waiting: $0, now: now) }
    }

    /// Two cards to a row at the board's width, each taking half; more rows when there are more.
    /// No label over it: the Home subtitle already says something is being written up.
    @ViewBuilder
    private func strip(inProgress: [LectureCardContent], columns: Int) -> some View {
        if let label = LibraryStateText.inProgressHeading(count: inProgress.count) {
            let perRow = max(1, columns / 2)
            let rows = stride(from: 0, to: inProgress.count, by: perRow).map {
                Array(inProgress[$0..<min($0 + perRow, inProgress.count)])
            }
            VStack(alignment: .leading, spacing: LibraryMetrics.cardGap) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: LibraryMetrics.cardGap) {
                        ForEach(row) { content in
                            InProgressStripCard(
                                content: content, focus: $focusedCard,
                                onOpen: onOpen, onReadTranscript: onReadTranscript
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                        // A short last row keeps the cards at their half width.
                        ForEach(0..<(perRow - row.count), id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity).frame(height: 1)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, LibraryMetrics.homeSectionGap)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
        }
    }

    // MARK: - Masonry grid

    private func grid(_ items: [CaptureSummary], columns: Int) -> some View {
        let featured = columns >= 3 ? CardTreatment.featuredIndex(in: items) : nil
        let order = items.map(\.id)
        return MasonryLayout(columns: columns, spacing: LibraryMetrics.cardGap) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, capture in
                let isWide = index == featured
                LectureCardButton(
                    content: card(capture), size: isWide ? .wide : .grid, isSelected: false,
                    focus: $focusedCard, onOpen: onOpen
                )
                .masonrySpan(isWide ? 2 : 1)
                .onKeyPress(keys: [.leftArrow, .upArrow]) { _ in moveFocus(in: order, from: capture.id, by: -1) }
                .onKeyPress(keys: [.rightArrow, .downArrow]) { _ in moveFocus(in: order, from: capture.id, by: 1) }
            }
        }
    }

    /// Arrow keys move through the cards in reading order, which is the order they were given.
    private func moveFocus(in order: [String], from id: String, by step: Int) -> KeyPress.Result {
        guard let index = order.firstIndex(of: id) else { return .ignored }
        let next = index + step
        guard order.indices.contains(next) else { return .handled }
        focusedCard = order[next]
        return .handled
    }

    private func card(_ capture: CaptureSummary) -> LectureCardContent {
        LectureCardContent(
            capture, folderName: folderName(capture.folderId),
            tint: folderTint(capture.folderId), now: now
        )
    }

    // MARK: - Loading

    /// The grid's own shape before it has its content: two columns of cards, a wide one, two
    /// more under it, at the board's heights. No shimmer.
    private func skeleton(columns: Int) -> some View {
        let cards: [(height: CGFloat, span: Int, bars: [CGFloat])] = [
            (124, 1, [0.7, 0.4]), (150, 1, [0.8, 0.55]), (172, 2, [0.6, 0.85, 0.5]),
            (204, 1, []), (150, 1, []), (150, 1, []), (176, 1, []), (124, 1, []), (136, 1, []),
        ]
        return MasonryLayout(columns: columns, spacing: LibraryMetrics.cardGap) {
            ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                SkeletonCard(height: card.height, bars: card.bars)
                    .masonrySpan(columns >= 3 ? card.span : 1)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading lectures")
    }

    // MARK: - Empty

    /// The dashed slot where the first card will go, with what to do beside it.
    private var emptyFolder: some View {
        HStack(alignment: .top, spacing: 16) {
            Text(verbatim: LibraryStateText.emptyTitle(folderName: folderTitle))
                .pastelText(PastelType.cardTitle)
                .foregroundStyle(LibraryPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(20)
                .frame(width: 240, alignment: .topLeading)
                .frame(minHeight: 150, alignment: .topLeading)
                .overlay(
                    RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                        .strokeBorder(
                            LibraryPalette.stagePending,
                            style: StrokeStyle(lineWidth: LibraryMetrics.outlineWidth, dash: LibraryMetrics.dash)
                        )
                )

            VStack(alignment: .leading, spacing: 14) {
                Text(verbatim: LibraryStateText.emptyBody)
                    .pastelText(Self.lead)
                    .foregroundStyle(LibraryPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: LibraryStateText.emptyFolderHint)
                    .pastelText(PastelType.bannerBody)
                    .foregroundStyle(LibraryPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                PastelButton(LibraryStateText.showAllLectures, action: onShowAll).pastelButton(.secondary)
            }
            .padding(.top, 6)
            .frame(maxWidth: 440, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    /// First run: a dashed panel the size of the page, three card shapes, the sentence, and the
    /// two ways a recording starts on this Mac.
    private var firstRun: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(spacing: 28) {
                HStack(alignment: .bottom, spacing: 10) {
                    RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                        .fill(LibraryPalette.fill(.slate))
                        .frame(width: 84, height: 104)
                        .rotationEffect(.degrees(-6))
                    RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                        .fill(LibraryPalette.fill(.tan))
                        .frame(width: 84, height: 128)
                    RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                        .strokeBorder(
                            LibraryPalette.fill(.none),
                            style: StrokeStyle(lineWidth: LibraryMetrics.outlineWidth, dash: LibraryMetrics.dash)
                        )
                        .frame(width: 84, height: 96)
                        .rotationEffect(.degrees(5))
                }
                .accessibilityHidden(true)

                VStack(spacing: 10) {
                    Text(verbatim: LibraryStateText.emptyTitle(folderName: nil))
                        .pastelText(Self.panelTitle)
                        .foregroundStyle(LibraryPalette.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: LibraryStateText.emptyBody)
                        .pastelText(Self.lead)
                        .foregroundStyle(LibraryPalette.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 520)

                HStack(alignment: .top, spacing: 12) {
                    firstRunTile(
                        LibraryStateText.firstRunOffer, systemImage: "video",
                        fill: LibraryPalette.fill(.slate), well: LibraryPalette.sidebar,
                        ink: LibraryPalette.inkOnCard)
                    // No red dot: red is only ever a recording that is running.
                    firstRunTile(
                        LibraryStateText.firstRunManual, systemImage: "record.circle",
                        fill: LibraryPalette.raised, well: LibraryPalette.control,
                        ink: LibraryPalette.textBody)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 620)
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: LibraryMetrics.radiusPanel, style: .continuous)
                    .strokeBorder(
                        LibraryPalette.control,
                        style: StrokeStyle(lineWidth: LibraryMetrics.outlineWidth, dash: LibraryMetrics.dash)
                    )
            )

            Text(verbatim: HomePaneText.footer)
                .pastelText(PastelType.statusLine)
                .foregroundStyle(LibraryPalette.textTertiary)
        }
        .frame(maxHeight: .infinity)
    }

    private func firstRunTile(
        _ text: String, systemImage: String, fill: Color, well: Color, ink: Color
    ) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(LibraryPalette.textPrimary)
                .frame(width: 40, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: LibraryMetrics.radiusSmallButton, style: .continuous).fill(well))
                .accessibilityHidden(true)
            Text(verbatim: text)
                .pastelText(PastelType.cardSummary)
                .foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous).fill(fill))
    }

    // MARK: - Failure

    /// Offline keeps the page's shape with a banner across it. A server that did not answer and a
    /// Mac that was never connected get the centred panel: there is nothing else to show.
    @ViewBuilder
    private func failed(_ failure: String, columns: Int) -> some View {
        let words = LibraryStateText.failure(
            message: failure, isNotConnected: LibraryModel.isNotConnected(failure))
        switch words.kind {
        case .offline:
            LibraryBanner(
                systemImage: "wifi.slash", title: words.title, message: words.body,
                primary: LibraryBanner.Action(title: words.action, perform: onRetry),
                actionsTrailing: true
            )
            .padding(.top, LibraryMetrics.homeSectionGap)
            strip(inProgress: waitingCards, columns: columns)
        case .notConnected, .unreachable:
            strip(inProgress: waitingCards, columns: columns)
            VStack {
                Spacer(minLength: 28)
                failurePanel(words)
                Spacer(minLength: 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func failurePanel(_ words: LibraryStateText.Failure) -> some View {
        let primary = words.kind == .notConnected ? onConnect : onRetry
        return VStack(alignment: .leading, spacing: 16) {
            Image(systemName: words.kind == .notConnected ? "link" : "icloud.slash")
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(LibraryPalette.textPrimary)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            Text(verbatim: words.title)
                .pastelText(Self.failureTitle)
                .foregroundStyle(LibraryPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: words.body)
                .pastelText(Self.failureBody)
                .foregroundStyle(LibraryPalette.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = words.detail {
                Text(verbatim: detail)
                    .pastelText(Self.failureBody)
                    .foregroundStyle(LibraryPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                PastelButton(words.action, action: primary).pastelButton(.primary)
                if let secondary = words.secondaryAction {
                    PastelButton(secondary, action: onConnect).pastelButton(.secondary)
                }
            }
            .padding(.top, 4)
        }
        .padding(28)
        .frame(width: 560, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusPanel, style: .continuous)
                .fill(LibraryPalette.raised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusPanel, style: .continuous)
                .strokeBorder(LibraryPalette.neutralRim, lineWidth: LibraryMetrics.outlineWidth)
        )
        .accessibilityElement(children: .contain)
    }
}

// MARK: - A strip card

/// One lecture still being written up, as the board draws it on Home: the title with its folder
/// and time at the trailing end, the four stage segments, then the step in words. Once the
/// transcript has reached the server, "Read transcript" opens it without waiting for the notes.
///
/// A recording that has not left this Mac takes a neutral outline: it has no folder yet, and it
/// has nothing to open.
struct InProgressStripCard: View {
    let content: LectureCardContent
    var focus: FocusState<String?>.Binding
    let onOpen: (String) -> Void
    let onReadTranscript: (String) -> Void

    /// 13/16 regular: the folder and time at the end of the title row.
    private static let trailing = PastelTextStyle(13, 16)

    private var strip: StageStrip? {
        if case .outline(let strip) = content.treatment { return strip }
        return nil
    }

    /// Uploaded is done, so the server has the transcript.
    private var transcriptReady: Bool {
        guard !content.isLocal, let strip, strip.stages.count > 2 else { return false }
        return strip.stages[2] == .done
    }

    var body: some View {
        if let captureId = content.captureId {
            Button { onOpen(captureId) } label: { face(isFocused: focus.wrappedValue == content.id) }
                .buttonStyle(.plain)
                .focusable()
                .focused(focus, equals: content.id)
                .focusEffectDisabled()
                .onKeyPress(.space) { onOpen(captureId); return .handled }
                .onKeyPress(.return) { onOpen(captureId); return .handled }
                .accessibilityLabel(content.accessibilityLabel)
                // Over the label rather than inside it: a button inside a button's label is
                // not a control of its own.
                .overlay(alignment: .bottomTrailing) {
                    if transcriptReady {
                        readButton { onReadTranscript(captureId) }
                            .padding(.trailing, 18)
                            .padding(.bottom, 16)
                    }
                }
        } else {
            face(isFocused: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(content.accessibilityLabel)
                .help("Saved on this Mac. It opens here once it has been uploaded.")
        }
    }

    private func face(isFocused: Bool) -> some View {
        let ink = content.isLocal ? LibraryPalette.textTertiary : LibraryPalette.fill(content.tint)
        let rim = content.isLocal ? LibraryPalette.neutralRim : LibraryPalette.fill(content.tint)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: content.title)
                    .pastelText(PastelType.progressTitle)
                    .foregroundStyle(LibraryPalette.textPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: "\(content.folder ?? LibraryStateText.unfiled) · \(content.stamp)")
                    .pastelText(Self.trailing)
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            if let strip {
                StageStripView(strip: strip, tint: content.tint)
                HStack(alignment: .bottom, spacing: 10) {
                    Text(verbatim: content.isLocal
                        ? LibraryStateText.localStripLine(words: strip.words)
                        : LibraryStateText.stripLine(words: strip.words, transcriptReady: transcriptReady))
                        .pastelText(PastelType.statusLine)
                        .foregroundStyle(LibraryPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if transcriptReady {
                        // Holds the place of the real button, which is laid over the card.
                        readButton {}.hidden().accessibilityHidden(true)
                    }
                }
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous).fill(LibraryPalette.charcoal))
        .overlay(
            RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard, style: .continuous)
                .strokeBorder(rim, style: StrokeStyle(lineWidth: LibraryMetrics.outlineWidth, dash: LibraryMetrics.dash))
        )
        .overlay { SelectionRing(radius: LibraryMetrics.radiusCard).opacity(isFocused ? 1 : 0) }
        .contentShape(RoundedRectangle(cornerRadius: LibraryMetrics.radiusCard))
    }

    private func readButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: LibraryStateText.readTranscriptShort)
                .pastelText(PastelType.buttonSmall)
                .foregroundStyle(LibraryPalette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: LibraryMetrics.radiusSmallButton, style: .continuous)
                        .fill(LibraryPalette.control)
                )
                .contentShape(RoundedRectangle(cornerRadius: LibraryMetrics.radiusSmallButton))
        }
        .buttonStyle(.plain)
        .help("Read the transcript while the notes are written")
    }
}
