import MurmurKit
import SwiftUI

/// The card column: what the Home grid narrows to while a lecture is open. 388pt wide, two masonry
/// columns of narrow cards under the folder's title, with a hairline on its right edge.
///
/// The same lectures in the same order as Home, in-progress ones included, so opening a lecture
/// never makes another one disappear. The open lecture carries the selection ring.
struct CardColumn: View {

    let heading: ListHeading
    let captures: Load<[CaptureSummary]>
    let selectedCaptureId: String?
    let folderName: (String?) -> String?
    let folderTint: (String?) -> FolderTint
    let onOpen: (String) -> Void
    let onRetry: () -> Void
    let onConnect: () -> Void

    /// Read once per rebuild, so every stamp in one pass is relative to the same instant.
    let now = Date()

    @FocusState private var focusedCard: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleBlock
            content
        }
        .frame(width: LibraryMetrics.cardColumnWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(LibraryPalette.charcoal)
        // Decoration only: nothing depends on the divider being seen.
        .overlay(alignment: .trailing) {
            Rectangle().fill(LibraryPalette.hairline).frame(width: 1).allowsHitTesting(false)
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: heading.title)
                .libraryText(LibraryType.columnTitle)
                .foregroundStyle(LibraryPalette.textPrimary)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            if let count = heading.count ?? captures.value?.count {
                Text(verbatim: LibraryStateText.lectureCount(count))
                    .libraryText(LibraryType.cardMeta)
                    .foregroundStyle(LibraryPalette.textTertiary)
            }
        }
        .padding(.top, 52)
        .padding(.bottom, 18)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var content: some View {
        switch captures {
        case .idle, .loading:
            scrolling {
                MasonryLayout(columns: 2, spacing: LibraryMetrics.cardGapNarrow) {
                    ForEach(Array([112, 136, 124, 112, 136, 112].enumerated()), id: \.offset) { _, height in
                        SkeletonCard(height: CGFloat(height))
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Loading lectures")
            }

        case .failed(let failure):
            let words = LibraryStateText.failure(
                message: failure, isNotConnected: LibraryModel.isNotConnected(failure))
            scrolling {
                LibraryBanner(
                    systemImage: words.kind == .notConnected ? "link" : "wifi.slash",
                    title: words.title,
                    message: words.body,
                    primary: LibraryBanner.Action(
                        title: words.action,
                        perform: words.kind == .notConnected ? onConnect : onRetry
                    )
                )
            }

        case .loaded(let items) where items.isEmpty:
            scrolling {
                EmptyCardSlot(
                    title: LibraryStateText.emptyTitle(folderName: nil),
                    message: LibraryStateText.emptyBody,
                    compact: true
                )
            }

        case .loaded(let items):
            let order = items.map(\.id)
            ScrollViewReader { reader in
                scrolling {
                    MasonryLayout(columns: 2, spacing: LibraryMetrics.cardGapNarrow) {
                        ForEach(items) { capture in
                            LectureCardButton(
                                content: LectureCardContent(
                                    capture, folderName: folderName(capture.folderId),
                                    tint: folderTint(capture.folderId), now: now
                                ),
                                size: .narrow,
                                isSelected: capture.id == selectedCaptureId,
                                focus: $focusedCard,
                                onOpen: onOpen
                            )
                            .id(capture.id)
                            .onKeyPress(keys: [.leftArrow, .upArrow]) { _ in
                                move(in: order, from: capture.id, by: -1)
                            }
                            .onKeyPress(keys: [.rightArrow, .downArrow]) { _ in
                                move(in: order, from: capture.id, by: 1)
                            }
                        }
                    }
                }
                // Opened from far down the Home grid, the card would otherwise be off screen.
                .onAppear {
                    if let selectedCaptureId { reader.scrollTo(selectedCaptureId, anchor: .center) }
                }
            }
        }
    }

    /// Arrow keys move through the cards in reading order and open as they go, so the note
    /// follows the selection the way a list's detail does.
    private func move(in order: [String], from id: String, by step: Int) -> KeyPress.Result {
        guard let index = order.firstIndex(of: id) else { return .ignored }
        let next = index + step
        guard order.indices.contains(next) else { return .handled }
        focusedCard = order[next]
        onOpen(order[next])
        return .handled
    }

    /// 16pt side padding, and 6 above so the first row's selection ring is not clipped.
    private func scrolling<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            content()
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 24)
        }
    }
}
