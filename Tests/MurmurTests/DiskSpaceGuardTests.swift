import XCTest
@testable import MurmurKit

final class DiskSpaceGuardTests: XCTestCase {

    private func guardWith(freeBytes: Int64) -> DiskSpaceGuard {
        DiskSpaceGuard(bytesPerSecond: 4000, provider: { freeBytes })
    }

    func testRefusesToStartWithoutRoomForTheReserve() {
        // 4 MB free is about 16 minutes of audio, but the reserve exists so the phone is not
        // left with zero bytes for anything else.
        let g = guardWith(freeBytes: 4_000_000)
        XCTAssertFalse(g.canRecord(forSeconds: 5400))
    }

    func testAllowsAFullLectureWhenThereIsRoom() {
        // 90 minutes at 4 KB/s is ~21.6 MB; 500 MB is plenty.
        XCTAssertTrue(guardWith(freeBytes: 500_000_000).canRecord(forSeconds: 5400))
    }

    func testMaximumRecordableSecondsSubtractsTheReserve() {
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 100_000, provider: { 200_000 })
        XCTAssertEqual(g.maximumRecordableSeconds, 100)
    }

    func testMaximumIsNeverNegative() {
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 500_000, provider: { 1000 })
        XCTAssertEqual(g.maximumRecordableSeconds, 0)
    }

    func testNoWarningWhileThereIsPlentyLeft() {
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 0, provider: { 3_600_000 })
        XCTAssertEqual(g.warning(afterSeconds: 10), .none)
    }

    func testLowWarningFiresWithTimeToAct() {
        // 600 s of headroom left: enough to stop, delete something, and carry on.
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 0, provider: { 600_000 })
        XCTAssertEqual(g.warning(afterSeconds: 0), .low(remainingSeconds: 600))
    }

    func testCriticalWarningFiresNearTheEnd() {
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 0, provider: { 60_000 })
        XCTAssertEqual(g.warning(afterSeconds: 0), .critical(remainingSeconds: 60))
    }

    func testWarningReadsFreeSpaceEachTimeRatherThanCaching() {
        // The user might delete a video mid-lecture. A cached reading would keep nagging.
        final class Box: @unchecked Sendable { var value: Int64 = 60_000 }
        let box = Box()
        let g = DiskSpaceGuard(bytesPerSecond: 1000, reserveBytes: 0, provider: { box.value })
        XCTAssertEqual(g.warning(afterSeconds: 0), .critical(remainingSeconds: 60))
        box.value = 3_600_000
        XCTAssertEqual(g.warning(afterSeconds: 0), .none)
    }
}
