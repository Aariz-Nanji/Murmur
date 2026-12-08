import Foundation
import XCTest
@testable import MurmurKit

/// Cards go into the shortest column, in the order they are given. The order decides which card
/// comes next; the columns only decide where it lands.
final class MasonryPackingTests: XCTestCase {

    private func place(
        _ heights: [Double], spans: [Int]? = nil, columns: Int, width: Double, spacing: Double = 12
    ) -> MasonryPacking.Result {
        let items = heights.enumerated().map { index, height in
            MasonryPacking.Item(height: height, span: spans?[index] ?? 1)
        }
        return MasonryPacking.place(items, columns: columns, width: width, spacing: spacing)
    }

    // MARK: - Column arithmetic

    func testColumnWidthSharesTheWidthAfterTheGaps() {
        XCTAssertEqual(MasonryPacking.columnWidth(columns: 3, width: 324, spacing: 12), 100)
        XCTAssertEqual(MasonryPacking.columnWidth(columns: 2, width: 356, spacing: 10), 173)
        XCTAssertEqual(MasonryPacking.columnWidth(columns: 1, width: 200, spacing: 12), 200)
    }

    func testAWideItemSpansItsColumnsAndTheGapsBetweenThem() {
        XCTAssertEqual(MasonryPacking.itemWidth(span: 2, columnWidth: 100, spacing: 12), 212)
        XCTAssertEqual(MasonryPacking.itemWidth(span: 1, columnWidth: 100, spacing: 12), 100)
    }

    func testColumnCountGrowsWithTheWidthBetweenItsBounds() {
        // 984 is the Home pane at the first-run window: 1280 − 232 sidebar − 2 × 32 padding.
        XCTAssertEqual(MasonryPacking.columnCount(width: 984, minColumnWidth: 228, spacing: 12), 4)
        XCTAssertEqual(MasonryPacking.columnCount(width: 700, minColumnWidth: 228, spacing: 12), 2)
        XCTAssertEqual(MasonryPacking.columnCount(width: 100, minColumnWidth: 228, spacing: 12), 2)
        XCTAssertEqual(MasonryPacking.columnCount(width: 4000, minColumnWidth: 228, spacing: 12), 6)
        XCTAssertEqual(
            MasonryPacking.columnCount(width: 100, minColumnWidth: 228, spacing: 12, minimum: 1), 1)
    }

    // MARK: - Placement

    func testNothingToPlaceIsNoHeight() {
        let result = place([], columns: 3, width: 324)
        XCTAssertEqual(result.frames, [])
        XCTAssertEqual(result.height, 0)
    }

    func testTheFirstRowFillsLeftToRight() {
        let result = place([50, 80, 30], columns: 3, width: 324)
        XCTAssertEqual(result.frames.map(\.x), [0, 112, 224])
        XCTAssertEqual(result.frames.map(\.y), [0, 0, 0])
        XCTAssertEqual(result.frames.map(\.width), [100, 100, 100])
        XCTAssertEqual(result.height, 80)
    }

    func testTheNextCardGoesUnderTheShortestColumn() {
        let result = place([50, 80, 30, 40], columns: 3, width: 324)
        // Column three is shortest (30), so the fourth card lands there, one gap below.
        XCTAssertEqual(result.frames[3].x, 224)
        XCTAssertEqual(result.frames[3].y, 42)
        XCTAssertEqual(result.height, 82)
    }

    func testTiesGoToTheLeftmostColumn() {
        let result = place([40, 40, 40, 10], columns: 3, width: 324)
        XCTAssertEqual(result.frames[3].x, 0)
        XCTAssertEqual(result.frames[3].y, 52)
    }

    func testAWideCardSitsBelowTheTallerOfTheColumnsItCovers() {
        let result = place([50, 80, 30, 60], spans: [1, 1, 1, 2], columns: 3, width: 324)
        // Columns (0,1) top out at 80, columns (1,2) at 80 too: the leftmost pair wins the tie.
        XCTAssertEqual(result.frames[3].x, 0)
        XCTAssertEqual(result.frames[3].y, 92)
        XCTAssertEqual(result.frames[3].width, 212)
        XCTAssertEqual(result.height, 152)
    }

    func testAWideCardPrefersThePairOfColumnsThatLeavesTheSmallestHole() {
        let result = place([100, 20, 30, 60], spans: [1, 1, 1, 2], columns: 3, width: 324)
        // Pair (0,1) tops out at 100, pair (1,2) at 30.
        XCTAssertEqual(result.frames[3].x, 112)
        XCTAssertEqual(result.frames[3].y, 42)
    }

    func testAFirstWideCardStartsAtTheTopWithNoGapAboveIt() {
        let result = place([60, 40], spans: [2, 1], columns: 4, width: 436)
        XCTAssertEqual(result.frames[0].x, 0)
        XCTAssertEqual(result.frames[0].y, 0)
        XCTAssertEqual(result.frames[0].width, 212)
        // The next card takes the first empty column, beside it.
        XCTAssertEqual(result.frames[1].x, 224)
        XCTAssertEqual(result.frames[1].y, 0)
    }

    func testASpanWiderThanTheGridIsClampedToIt() {
        let result = place([60], spans: [5], columns: 2, width: 212)
        XCTAssertEqual(result.frames[0].width, 212)
        XCTAssertEqual(result.frames[0].x, 0)
    }

    func testFramesKeepTheOrderTheyWereGiven() {
        let heights: [Double] = [10, 20, 30, 40, 50, 60, 70]
        let result = place(heights, columns: 2, width: 212)
        XCTAssertEqual(result.frames.map(\.height), heights)
    }

    func testNoTwoCardsOverlap() {
        let heights: [Double] = [120, 60, 90, 200, 45, 80, 130, 70, 95, 110]
        let spans = [1, 1, 2, 1, 1, 1, 2, 1, 1, 1]
        let result = place(heights, spans: spans, columns: 4, width: 436)
        for a in result.frames.indices {
            for b in result.frames.indices where b > a {
                let left = result.frames[a], right = result.frames[b]
                let apartX = left.x + left.width <= right.x || right.x + right.width <= left.x
                let apartY = left.y + left.height <= right.y || right.y + right.height <= left.y
                XCTAssertTrue(apartX || apartY, "cards \(a) and \(b) overlap")
            }
        }
    }

    func testZeroColumnsIsTreatedAsOne() {
        let result = place([10, 20], columns: 0, width: 100)
        XCTAssertEqual(result.frames.map(\.y), [0, 22])
        XCTAssertEqual(result.frames.map(\.width), [100, 100])
    }
}
