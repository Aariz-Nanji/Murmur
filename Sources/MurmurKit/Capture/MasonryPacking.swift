import Foundation

/// Where each card of a masonry grid goes. Pure arithmetic, so it can be tested without a view.
///
/// Cards are placed in the order given, each under the shortest column (leftmost on a tie), so
/// reading order stays newest-first: the columns decide where a card lands, never which comes
/// next. A card may span several columns; it sits below the tallest of the columns it covers, at
/// the leftmost position where that is lowest.
public enum MasonryPacking {

    public struct Item: Equatable, Sendable {
        public let height: Double
        /// How many columns the card covers. Clamped to the grid.
        public let span: Int

        public init(height: Double, span: Int = 1) {
            self.height = height
            self.span = span
        }
    }

    public struct Frame: Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double
    }

    public struct Result: Equatable, Sendable {
        /// One per item, in the order the items were given.
        public let frames: [Frame]
        public let height: Double
    }

    /// How many columns fit, each at least `minColumnWidth` wide.
    public static func columnCount(
        width: Double, minColumnWidth: Double, spacing: Double, minimum: Int = 2, maximum: Int = 6
    ) -> Int {
        guard minColumnWidth > 0 else { return max(1, minimum) }
        let fit = Int(((width + spacing) / (minColumnWidth + spacing)).rounded(.down))
        return min(max(fit, max(1, minimum)), max(maximum, max(1, minimum)))
    }

    public static func columnWidth(columns: Int, width: Double, spacing: Double) -> Double {
        let count = max(1, columns)
        return max(0, (width - Double(count - 1) * spacing) / Double(count))
    }

    public static func itemWidth(span: Int, columnWidth: Double, spacing: Double) -> Double {
        let covered = max(1, span)
        return Double(covered) * columnWidth + Double(covered - 1) * spacing
    }

    public static func place(
        _ items: [Item], columns: Int, width: Double, spacing: Double
    ) -> Result {
        let count = max(1, columns)
        let column = columnWidth(columns: count, width: width, spacing: spacing)
        var heights = Array(repeating: 0.0, count: count)
        var frames: [Frame] = []
        frames.reserveCapacity(items.count)

        for item in items {
            let span = min(max(1, item.span), count)
            // The leftmost start whose covered columns top out lowest.
            var best = 0
            var bestTop = Double.infinity
            for start in 0...(count - span) {
                let top = heights[start..<(start + span)].max() ?? 0
                if top < bestTop {
                    bestTop = top
                    best = start
                }
            }
            let y = bestTop == 0 ? 0 : bestTop + spacing
            frames.append(Frame(
                x: Double(best) * (column + spacing),
                y: y,
                width: itemWidth(span: span, columnWidth: column, spacing: spacing),
                height: item.height
            ))
            for covered in best..<(best + span) {
                heights[covered] = y + item.height
            }
        }

        return Result(frames: frames, height: heights.max() ?? 0)
    }
}
