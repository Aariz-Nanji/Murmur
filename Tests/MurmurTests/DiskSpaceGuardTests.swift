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

    // MARK: - The format the guard is actually measuring

    // These are the assertions that had to move when the recorder stopped writing AAC. The
    // recording is now uncompressed LPCM — 16 kHz, mono, 16-bit — because that is what survives
    // the app being killed mid-lecture; see `AudioRecorderService`. Eight times the bytes.

    func testTheDefaultRateIsUncompressedLPCMAndNotAAC() {
        // 16000 samples a second at two bytes each. The literal is spelled out rather than
        // computed so that this test disagrees with a wrong constant instead of agreeing with it.
        XCTAssertEqual(DiskSpaceGuard.lpcmBytesPerSecond, 32_000)
        // And it is the default a caller that says nothing gets — the recorder builds its guard
        // with `DiskSpaceGuard(directory:)` and names no rate at all.
        XCTAssertEqual(DiskSpaceGuard(provider: { 0 }).bytesPerSecond, 32_000)
    }

    func testANinetyMinuteLectureNeedsAboutOneHundredAndSeventyThreeMegabytes() {
        // 5400 s × 32 000 B = 172.8 MB, on top of the 200 MB reserve.
        let needed = 5400 * DiskSpaceGuard.lpcmBytesPerSecond
        XCTAssertEqual(needed, 172_800_000)

        let justEnough = DiskSpaceGuard(provider: { 172_800_000 + 200_000_000 })
        XCTAssertTrue(justEnough.canRecord(forSeconds: 5400))

        let justShort = DiskSpaceGuard(provider: { 172_800_000 + 200_000_000 - 1 })
        XCTAssertFalse(justShort.canRecord(forSeconds: 5400))
    }

    func testAPhoneWithHalfAGigabyteFreeNoLongerGetsAnHourOfHeadroomPromised() {
        // **The discriminating one.** 500 MB free, 200 MB reserved, so 300 MB usable.
        //
        // At the old AAC rate that reads as 75 000 seconds — twenty hours — and the guard would
        // have said so under the timer while the phone actually had 9 375 seconds of LPCM, about
        // two and a half hours. The failure this is guarding against is not "the number is wrong";
        // it is a number the user *acts on* being wrong by 8×, which is worse than showing
        // nothing at all.
        let free: Int64 = 500_000_000
        let guardian = DiskSpaceGuard(provider: { free })

        XCTAssertEqual(guardian.maximumRecordableSeconds, 9375)

        let asIfStillAAC = DiskSpaceGuard(bytesPerSecond: 4000, provider: { free })
        XCTAssertEqual(asIfStillAAC.maximumRecordableSeconds, 75_000)
        XCTAssertNotEqual(guardian.maximumRecordableSeconds, asIfStillAAC.maximumRecordableSeconds)
    }

    func testAPhoneThatCouldRecordALectureOnAACCannotNecessarilyOnLPCM() {
        // 250 MB free: 50 MB usable after the reserve. That is 12 500 s of AAC — plenty for a
        // lecture — and 1 562 s of LPCM, about twenty-six minutes. The guard has to refuse.
        let guardian = DiskSpaceGuard(provider: { 250_000_000 })
        XCTAssertFalse(guardian.canRecord(forSeconds: 3600))
        XCTAssertTrue(DiskSpaceGuard(bytesPerSecond: 4000, provider: { 250_000_000 })
            .canRecord(forSeconds: 3600))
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
