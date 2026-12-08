import MurmurKit
import SwiftUI

/// Home in Design D: what fills the window beside the sidebar while no lecture is open.
///
/// A title block, then the **in-progress strip** (one dashed card per lecture still being written
/// up, side by side), then the **masonry grid** of every other lecture as a card in its folder's
/// pastel, newest first, with the newest readable note drawn wide.
///
/// The words are `HomePaneText`'s and `LibraryStateText`'s, in MurmurKit. A list that is loading
/// or failed is not an empty library: "No lectures yet." is said only when the list loaded empty,
/// and a failure draws a banner that names it.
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
    let onRetry: () -> Void
    let onConnect: () -> Void

    /// Read once per rebuild, so every stamp in one pass is relative to the same instant.
    let now = Date()

    @FocusState private var focusedCard: String?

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
                .padding(.top, 52)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(LibraryPalette.charcoal)
    }

    // MARK: - Title

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: LibraryStateText.homeTitle(folderName: folderTitle))
                .libraryText(LibraryType.libraryTitle)
                .foregroundStyle(LibraryPalette.textPrimary)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(verbatim: subtitle)
                    .libraryText(LibraryType.librarySubtitle)
                    .foregroundStyle(LibraryPalette.textTertiary)
            }
        }
        .padding(.bottom, 28)
    }

    /// The whole library says how much is still being written up; a folder says how many lectures
    /// it holds. Nothing until the list has loaded.
    private var subtitle: String? {
        guard let loaded = captures.value else { return nil }
        if folderTitle == nil {
            // The headline counts what the server is writing up. With recordings also waiting
            // on this Mac it would name a smaller number than the strip beneath shows, so the
            // plain count stands in.
            if !waiting.isEmpty { return loaded.isEmpty ? nil : LibraryStateText.lectureCount(loaded.count) }
            return HomePaneText.headline(loaded)
        }
        return LibraryStateText.lectureCount(heading.count ?? loaded.count)
    }

    // MARK: - Content by load state

    @ViewBuilder
    private func content(columns: Int) -> some View {
        switch captures {
        case .idle, .loading:
            strip(inProgress: waitingCards, columns: columns)
            skeleton(columns: columns)

        case .failed(let failure):
            failureBanner(failure)
            strip(inProgress: waitingCards, columns: columns)

        case .loaded(let items):
            let cards = items.map { card($0) }
            let inProgress = waitingCards + cards.filter { $0.treatment.isInProgress }
            let rest = items.filter { !CardTreatment.of($0).isInProgress }

            strip(inProgress: inProgress, columns: columns)
            if rest.isEmpty && inProgress.isEmpty {
                EmptyCardSlot(
                    title: LibraryStateText.emptyTitle(folderName: folderTitle),
                    message: LibraryStateText.emptyBody
                )
                .frame(maxWidth: 420)
            } else {
                grid(rest, columns: columns)
            }
        }
    }

    // MARK: - In-progress strip

    private var waitingCards: [LectureCardContent] {
        waiting.map { LectureCardContent(waiting: $0, now: now) }
    }

    @ViewBuilder
    private func strip(inProgress: [LectureCardContent], columns: Int) -> some View {
        if let label = LibraryStateText.inProgressHeading(count: inProgress.count) {
            VStack(alignment: .leading, spacing: 12) {
                sectionLabel(label)
                // The same columns as the grid below, so the strip's cards line up with it and
                // wrap rather than squeeze when there are more than fit side by side.
                MasonryLayout(columns: columns, spacing: LibraryMetrics.cardGap) {
                    ForEach(inProgress) { content in
                        LectureCardButton(
                            content: content, size: .grid, isSelected: false,
                            focus: $focusedCard, onOpen: onOpen
                        )
                    }
                }
            }
            .padding(.bottom, 32)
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

    /// Card-shaped blocks at mixed heights, so the page has the grid's shape before it has its
    /// content. No shimmer.
    private func skeleton(columns: Int) -> some View {
        MasonryLayout(columns: columns, spacing: LibraryMetrics.cardGap) {
            ForEach(Array([148, 176, 132, 160, 132, 176, 148, 160].enumerated()), id: \.offset) { _, height in
                SkeletonCard(height: CGFloat(height))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading lectures")
    }

    // MARK: - Failure

    private func failureBanner(_ failure: String) -> some View {
        let words = LibraryStateText.failure(
            message: failure, isNotConnected: LibraryModel.isNotConnected(failure))
        return LibraryBanner(
            systemImage: words.kind == .notConnected ? "link" : "wifi.slash",
            title: words.title,
            message: words.body,
            primary: LibraryBanner.Action(
                title: words.action,
                perform: words.kind == .notConnected ? onConnect : onRetry
            )
        )
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.bottom, 32)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(verbatim: text)
            .libraryText(LibraryType.sidebarHeading)
            .foregroundStyle(LibraryPalette.textQuiet)
            .accessibilityAddTraits(.isHeader)
    }
}
