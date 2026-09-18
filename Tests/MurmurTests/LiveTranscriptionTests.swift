import XCTest
@testable import MurmurKit

/// The arithmetic behind transcribing a recording while it is still being made.
///
/// Everything testable about the live pass is here, because everything else about it is "open a
/// file and read some frames" — which cannot be tested off a device and is kept deliberately
/// small for that reason. See `GrowingAudioFile` in the iOS target for what is *not* covered here
/// and the note at the foot of this file for what only a phone can settle.
final class LiveChunkCursorTests: XCTestCase {

    private let rate = Int(AudioFormat.sampleRate)

    // MARK: - Whole chunks only

    func testNothingIsEmittedBeforeAWholeChunkExists() {
        var cursor = LiveChunkCursor(chunkSeconds: 30)
        // One sample short of a chunk. Emitting here would cut the same audio twice: once short
        // now, and again in full when the rest arrives.
        XCTAssertTrue(cursor.take(availableSamples: rate * 30 - 1).isEmpty)
        XCTAssertEqual(cursor.consumedSamples, 0)
    }

    func testExactlyOneChunkIsEmittedOnTheBoundary() {
        var cursor = LiveChunkCursor(chunkSeconds: 30)
        XCTAssertEqual(cursor.take(availableSamples: rate * 30), [0..<(rate * 30)])
    }

    func testAPartialTailIsHeldBackAfterAWholeChunk() {
        var cursor = LiveChunkCursor(chunkSeconds: 30)
        // 47 seconds available: one whole chunk out, seventeen seconds held.
        XCTAssertEqual(cursor.take(availableSamples: rate * 47), [0..<(rate * 30)])
        XCTAssertEqual(cursor.consumedSamples, rate * 30)
    }

    // MARK: - Contiguous, gapless, non-overlapping

    func testChunksAreContiguousAcrossManyPolls() {
        var cursor = LiveChunkCursor(chunkSeconds: 30)
        var emitted: [Range<Int>] = []

        // Poll every 7 seconds for five minutes, the way the real loop does — deliberately not a
        // multiple of the chunk length, so boundaries are crossed mid-poll.
        for second in stride(from: 7, through: 300, by: 7) {
            emitted += cursor.take(availableSamples: rate * second)
        }

        XCTAssertFalse(emitted.isEmpty)
        XCTAssertEqual(emitted.first?.lowerBound, 0)
        for (a, b) in zip(emitted, emitted.dropFirst()) {
            XCTAssertEqual(a.upperBound, b.lowerBound, "gap or overlap between live chunks")
        }
    }

    func testEveryChunkIsExactlyOneChunkLong() {
        var cursor = LiveChunkCursor(chunkSeconds: 30)
        var emitted: [Range<Int>] = []
        for second in stride(from: 5, through: 200, by: 5) {
            emitted += cursor.take(availableSamples: rate * second)
        }
        XCTAssertFalse(emitted.isEmpty)
        for range in emitted {
            XCTAssertEqual(range.count, rate * 30)
        }
    }

    func testNoChunkIsEmittedTwice() {
        var cursor = LiveChunkCursor(chunkSeconds: 30)
        var emitted: [Range<Int>] = []
        // The same frame count seen repeatedly — what happens when the poll is faster than the
        // recording grows, which it usually is.
        for _ in 0..<10 { emitted += cursor.take(availableSamples: rate * 60) }
        XCTAssertEqual(emitted.count, 2)
        XCTAssertEqual(Set(emitted.map(\.lowerBound)).count, 2)
    }

    func testSeveralChunksArriveAtOnceAfterFallingBehind() {
        var cursor = LiveChunkCursor(chunkSeconds: 30)
        // Suspended for heat, then resumed with three minutes of unread audio. All six chunks
        // come back, in order — skipping to the newest would put a hole in the transcript.
        let ranges = cursor.take(availableSamples: rate * 180)
        XCTAssertEqual(ranges.count, 6)
        XCTAssertEqual(ranges.first?.lowerBound, 0)
        XCTAssertEqual(ranges.last?.upperBound, rate * 180)
    }

    func testAShrinkingFileDoesNotRewind() {
        var cursor = LiveChunkCursor(chunkSeconds: 30)
        _ = cursor.take(availableSamples: rate * 60)
        XCTAssertTrue(cursor.take(availableSamples: rate * 10).isEmpty)
        XCTAssertEqual(cursor.consumedSamples, rate * 60)
    }

    // MARK: - The same boundaries the authoritative pass uses

    func testBoundariesMatchChunkPlanExactly() {
        // The claim the whole live/post-stop comparison rests on: chunk k holds the same samples
        // whether it was cut during the recording or after it. If these two ever diverge, the
        // mismatch counter logged after Stop becomes meaningless — it would be measuring two
        // different slices of audio rather than two transcriptions of one.
        var cursor = LiveChunkCursor(chunkSeconds: 30)
        let live = cursor.take(availableSamples: rate * 120)
        let planned = ChunkPlan.chunks(sampleCount: rate * 120, chunkSeconds: 30)
        XCTAssertEqual(live, planned)
    }

    func testBoundariesMatchChunkPlanWhereThePlanHasATail() {
        var cursor = LiveChunkCursor(chunkSeconds: 30)
        let live = cursor.take(availableSamples: rate * 95)
        let planned = ChunkPlan.chunks(sampleCount: rate * 95, chunkSeconds: 30)
        // The live pass never emits the 5-second tail, so it has one fewer chunk — but every
        // chunk it *does* emit is identical to the plan's.
        XCTAssertEqual(live.count, planned.count - 1)
        XCTAssertEqual(live, Array(planned.dropLast()))
    }
}

final class LiveTranscriptTests: XCTestCase {

    private let rate = Int(AudioFormat.sampleRate)

    private func range(_ fromSecond: Int, _ toSecond: Int) -> Range<Int> {
        (rate * fromSecond)..<(rate * toSecond)
    }

    func testLatestIsTheMostRecentLine() {
        var transcript = LiveTranscript()
        transcript.append("first", range: range(0, 30))
        transcript.append("second", range: range(30, 60))
        XCTAssertEqual(transcript.latest?.text, "second")
    }

    func testEarlierIsEverythingElseMostRecentFirst() {
        var transcript = LiveTranscript()
        transcript.append("one", range: range(0, 30))
        transcript.append("two", range: range(30, 60))
        transcript.append("three", range: range(60, 90))
        XCTAssertEqual(transcript.earlier.map(\.text), ["two", "one"])
    }

    func testBlankTextIsDropped() {
        var transcript = LiveTranscript()
        // A silent chunk. `ChunkedTranscriber` emits no segment for one either, and if this kept
        // it the audit below would count every silence as an unmatched chunk.
        transcript.append("   \n ", range: range(0, 30))
        XCTAssertTrue(transcript.isEmpty)
    }

    func testTextIsTrimmed() {
        var transcript = LiveTranscript()
        transcript.append("  hello  ", range: range(0, 30))
        XCTAssertEqual(transcript.latest?.text, "hello")
    }

    func testIdentityIsThePositionInTheRecordingNotTheArrayIndex() {
        var transcript = LiveTranscript()
        transcript.append("one", range: range(0, 30))
        transcript.append("two", range: range(30, 60))
        // Keyed on the array index these would be 0 and 1, and every visible line would change
        // identity each time a new one arrived at the end.
        XCTAssertEqual(transcript.lines.map(\.id), [0, rate * 30])
    }

    func testTimesComeFromAbsoluteSampleIndices() {
        var transcript = LiveTranscript()
        transcript.append("late", range: range(3600, 3630))
        XCTAssertEqual(transcript.latest?.startMs, 3_600_000)
        XCTAssertEqual(transcript.latest?.endMs, 3_630_000)
    }

    func testRecentReturnsTheLastLinesOldestFirst() {
        var transcript = LiveTranscript()
        for i in 0..<10 { transcript.append("line \(i)", range: range(i * 30, (i + 1) * 30)) }
        XCTAssertEqual(transcript.recent(3).map(\.text), ["line 7", "line 8", "line 9"])
    }

    func testRecentCopesWithFewerLinesThanAsked() {
        var transcript = LiveTranscript()
        transcript.append("only", range: range(0, 30))
        XCTAssertEqual(transcript.recent(5).map(\.text), ["only"])
    }
}

final class LiveTranscriptAuditTests: XCTestCase {

    private let rate = Int(AudioFormat.sampleRate)

    private func range(_ fromSecond: Int, _ toSecond: Int) -> Range<Int> {
        (rate * fromSecond)..<(rate * toSecond)
    }

    private func segment(_ text: String, _ fromSecond: Int, _ toSecond: Int) -> TranscriptSegment {
        TranscriptSegment(text: text, startMs: fromSecond * 1000, endMs: toSecond * 1000)
    }

    func testIdenticalPassesReportNoMismatches() {
        var live = LiveTranscript()
        live.append("the first chunk", range: range(0, 30))
        live.append("the second chunk", range: range(30, 60))

        let audit = LiveTranscriptAudit.compare(live: live, against: [
            segment("the first chunk", 0, 30),
            segment("the second chunk", 30, 60),
        ])

        XCTAssertEqual(audit.comparedChunks, 2)
        XCTAssertEqual(audit.mismatchedChunks, 0)
        XCTAssertEqual(audit.unmatchedChunks, 0)
        XCTAssertEqual(audit.mismatchRate, 0, accuracy: 0.0001)
    }

    func testADifferentWordCounts() {
        var live = LiveTranscript()
        live.append("the first chunk", range: range(0, 30))
        live.append("the second chunk", range: range(30, 60))

        let audit = LiveTranscriptAudit.compare(live: live, against: [
            segment("the first chunk", 0, 30),
            segment("the second chunc", 30, 60),
        ])

        XCTAssertEqual(audit.comparedChunks, 2)
        XCTAssertEqual(audit.mismatchedChunks, 1)
        XCTAssertEqual(audit.mismatchRate, 0.5, accuracy: 0.0001)
    }

    func testTheTailTheLivePassNeverSawIsNotCountedAgainstIt() {
        // The live pass ends at Stop, so the final partial chunk — and anything after the last
        // whole chunk it managed — is by definition absent from it. Counting that as a failure
        // would make the counter report a mismatch on literally every recording.
        var live = LiveTranscript()
        live.append("chunk one", range: range(0, 30))

        let audit = LiveTranscriptAudit.compare(live: live, against: [
            segment("chunk one", 0, 30),
            segment("the tail after stop", 30, 47),
        ])

        XCTAssertEqual(audit.comparedChunks, 1)
        XCTAssertEqual(audit.mismatchedChunks, 0)
        XCTAssertEqual(audit.unmatchedChunks, 0)
    }

    func testAChunkTheFinalPassDroppedInTheMiddleIsUnmatched() {
        // Not a text difference — this is the authoritative pass having skipped a chunk that
        // threw, in the middle of a recording the live pass got right. Worth its own counter:
        // it means the two passes disagree about whether there is any audio there at all.
        var live = LiveTranscript()
        live.append("one", range: range(0, 30))
        live.append("two", range: range(30, 60))
        live.append("three", range: range(60, 90))

        let audit = LiveTranscriptAudit.compare(live: live, against: [
            segment("one", 0, 30),
            segment("three", 60, 90),
        ])

        XCTAssertEqual(audit.comparedChunks, 2)
        XCTAssertEqual(audit.mismatchedChunks, 0)
        XCTAssertEqual(audit.unmatchedChunks, 1)
    }

    func testAChunkTheLivePassMissedInTheMiddleIsUnmatched() {
        // The mirror image: the live pass dropped a chunk (an unreadable poll, a suspension
        // boundary) that the final pass has. It is *before* the last live chunk, so it is a real
        // hole rather than the expected tail.
        var live = LiveTranscript()
        live.append("one", range: range(0, 30))
        live.append("three", range: range(60, 90))

        let audit = LiveTranscriptAudit.compare(live: live, against: [
            segment("one", 0, 30),
            segment("two", 30, 60),
            segment("three", 60, 90),
        ])

        XCTAssertEqual(audit.comparedChunks, 2)
        XCTAssertEqual(audit.unmatchedChunks, 1)
    }

    func testSilenceOnBothSidesIsNotAMismatch() {
        // Neither pass records anything for a silent chunk, so there is nothing to compare and
        // nothing to report. A comparison keyed on array position rather than start time would
        // report every chunk after the silence as a mismatch.
        var live = LiveTranscript()
        live.append("before", range: range(0, 30))
        live.append("", range: range(30, 60))
        live.append("after", range: range(60, 90))

        let audit = LiveTranscriptAudit.compare(live: live, against: [
            segment("before", 0, 30),
            segment("after", 60, 90),
        ])

        XCTAssertEqual(audit.comparedChunks, 2)
        XCTAssertEqual(audit.mismatchedChunks, 0)
        XCTAssertEqual(audit.unmatchedChunks, 0)
    }

    func testAnEmptyLivePassIsNotCountedAsAgreement() {
        // The live pass never ran — no model, or a recording shorter than one chunk. Reporting
        // "0 mismatches" out of nothing would look like perfect agreement in the log.
        let audit = LiveTranscriptAudit.compare(live: LiveTranscript(), against: [
            segment("everything", 0, 30),
        ])
        XCTAssertEqual(audit.comparedChunks, 0)
        XCTAssertEqual(audit.mismatchedChunks, 0)
        XCTAssertEqual(audit.mismatchRate, 0, accuracy: 0.0001)
    }

    func testMismatchRateIsZeroRatherThanNaNWithNothingCompared() {
        let audit = LiveTranscriptAudit(comparedChunks: 0, mismatchedChunks: 0, unmatchedChunks: 0)
        XCTAssertEqual(audit.mismatchRate, 0, accuracy: 0.0001)
        XCTAssertFalse(audit.summary.contains("nan"))
    }
}

/// The naming rule and the extension migration behind it.
///
/// The interesting case only exists on a phone that has been *updated* rather than freshly
/// installed — it has `.m4a` recordings from before the format changed — which is exactly the case
/// that cannot be reached by running the app. Hence `RecordingFile` being a plain value type with
/// an injectable `exists`.
final class RecordingFileTests: XCTestCase {

    private let directory = URL(fileURLWithPath: "/tmp/murmur-test-recordings", isDirectory: true)
    private let id = UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!

    func testNewRecordingsAreCAF() {
        XCTAssertEqual(RecordingFile.name(for: id), "3f2504e0-4f89-11d3-9a0c-0305e82c3301.caf")
    }

    func testNamesAreLowercased() {
        // `UUID.uuidString` is upper-case. The filesystem on a phone is case-insensitive, so a
        // mixed rule works there and fails the moment two paths are compared as strings.
        XCTAssertEqual(RecordingFile.name(for: id), RecordingFile.name(for: id).lowercased())
    }

    func testTheOldExtensionIsStillKnown() {
        // The whole migration in one assertion. Drop `m4a` from this list and every recording made
        // before the format changed becomes a file nothing in the app can ever delete.
        XCTAssertTrue(RecordingFile.knownExtensions.contains("m4a"))
    }

    func testCurrentFormatIsSearchedFirst() {
        XCTAssertEqual(RecordingFile.knownExtensions.first, "caf")
    }

    func testPossibleURLsCoverEveryKnownExtension() {
        let urls = RecordingFile.possibleURLs(for: id, in: directory)
        XCTAssertEqual(urls.count, RecordingFile.knownExtensions.count)
        XCTAssertEqual(Set(urls.map(\.pathExtension)), Set(RecordingFile.knownExtensions))
    }

    func testAPreMigrationRecordingIsStillFound() {
        // The phone that has been updated: no `.caf`, an `.m4a` from last term.
        let legacy = directory.appendingPathComponent("\(id.uuidString.lowercased()).m4a")
        let found = RecordingFile.existingURL(for: id, in: directory) { $0 == legacy }
        XCTAssertEqual(found, legacy)
    }

    func testTheCurrentFormatWinsWhenBothExist() {
        // Can only happen if a delete half-failed. The newer file is the real recording.
        let found = RecordingFile.existingURL(for: id, in: directory) { _ in true }
        XCTAssertEqual(found?.pathExtension, "caf")
    }

    func testNothingOnDiskIsNil() {
        XCTAssertNil(RecordingFile.existingURL(for: id, in: directory) { _ in false })
    }

    func testEachCaptureGetsItsOwnName() {
        XCTAssertNotEqual(RecordingFile.name(for: UUID()), RecordingFile.name(for: UUID()))
    }
}
