import SwiftUI

/// Cards in columns, each placed in the shortest column, in date order.
///
/// Reading order stays newest-first because placement follows the order the cards are given; the
/// columns only decide *where*, never *which comes next*. A card marked with `.masonrySpansAllColumns()`
/// (the featured wide card) starts below the tallest column and takes the full width.
///
/// The packing rule is the plan's `MasonryPacking` (Phase 0, Task 5). It belongs in MurmurKit as pure
/// arithmetic once that file exists; this is the SwiftUI half that would call it.
struct MasonryLayout: Layout {

    var columns: Int = 2
    var spacing: CGFloat = PastelMetrics.cardGap

    struct Cache {
        var frames: [CGRect] = []
        var width: CGFloat = -1
        var height: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.width = -1
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        place(in: width, subviews: subviews, cache: &cache)
        return CGSize(width: width, height: cache.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        place(in: bounds.width, subviews: subviews, cache: &cache)
        for (index, subview) in subviews.enumerated() {
            let frame = cache.frames[index]
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func place(in width: CGFloat, subviews: Subviews, cache: inout Cache) {
        // Recomputed on every pass rather than cached by width: a card's height also changes with
        // Dynamic Type and with its state, and a stale frame is a card drawn over its neighbour.
        let count = max(1, columns)
        let columnWidth = max(0, (width - CGFloat(count - 1) * spacing) / CGFloat(count))
        var heights = Array(repeating: CGFloat(0), count: count)
        var frames: [CGRect] = []

        for subview in subviews {
            if subview[SpansAllColumns.self] || count == 1 {
                let top = heights.max() ?? 0
                let y = top == 0 ? 0 : top + spacing
                let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
                frames.append(CGRect(x: 0, y: y, width: width, height: size.height))
                heights = Array(repeating: y + size.height, count: count)
            } else {
                // Shortest column, leftmost on ties.
                let column = heights.indices.min { heights[$0] < heights[$1] } ?? 0
                let y = heights[column] == 0 ? 0 : heights[column] + spacing
                let size = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
                let x = CGFloat(column) * (columnWidth + spacing)
                frames.append(CGRect(x: x, y: y, width: columnWidth, height: size.height))
                heights[column] = y + size.height
            }
        }

        cache.frames = frames
        cache.width = width
        cache.height = heights.max() ?? 0
    }
}

private struct SpansAllColumns: LayoutValueKey {
    static let defaultValue = false
}

extension View {
    /// Take the full width of a `MasonryLayout`, below everything placed before it.
    func masonrySpansAllColumns(_ spans: Bool = true) -> some View {
        layoutValue(key: SpansAllColumns.self, value: spans)
    }
}
