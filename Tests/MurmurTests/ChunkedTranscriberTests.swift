import XCTest
@testable import MurmurKit

/// Returns a different string per call so segment assembly is observable.
private actor CountingTranscriber: Transcriber {
    nonisolated var engine: TranscriptionEngine { .stub }
    private var calls = 0
    private var ready = false

    func prepare() async throws { ready = true }
    func warmUp() async {}
    func isReady() async -> Bool { ready }
    func shutdown() async { ready = false }

    func transcribe(_ samples: [Float]) async throws -> TranscriptionResult {
        calls += 1
        return TranscriptionResult(
            text: "chunk \(calls)",
            duration: Double(samples.count) / AudioFormat.sampleRate,
            processingTime: 0.01,
            engine: .stub
        )
    }
}

/// Throws on one nominated call, or on every call when `failOnCall` is nil.
///
/// Models the failure the short-final-chunk bug produced — `TranscriptionError.audioTooShort` out
/// of the engine — but nothing here depends on *which* error it is, because the loop under test
/// must not be reading them.
private actor FailingTranscriber: Transcriber {
    nonisolated var engine: TranscriptionEngine { .stub }
    private let failOnCall: Int?
    private var calls = 0
    private var ready = false

    init(failOnCall: Int?) { self.failOnCall = failOnCall }

    func prepare() async throws { ready = true }
    func warmUp() async {}
    func isReady() async -> Bool { ready }
    func shutdown() async { ready = false }

    func transcribe(_ samples: [Float]) async throws -> TranscriptionResult {
        calls += 1
        if failOnCall == nil || failOnCall == calls { throw TranscriptionError.audioTooShort }
        return TranscriptionResult(
            text: "chunk \(calls)",
            duration: Double(samples.count) / AudioFormat.sampleRate,
            processingTime: 0.01,
            engine: .stub
        )
    }
}

/// Blocks until cancelled, so the loop's cancellation behaviour can be observed.
private actor BlockingTranscriber: Transcriber {
    nonisolated var engine: TranscriptionEngine { .stub }
    private var ready = false

    func prepare() async throws { ready = true }
    func warmUp() async {}
    func isReady() async -> Bool { ready }
    func shutdown() async { ready = false }

    func transcribe(_ samples: [Float]) async throws -> TranscriptionResult {
        try await Task.sleep(for: .seconds(30))
        return TranscriptionResult(text: "never", duration: 0, processingTime: 0, engine: .stub)
    }
}

final class ChunkedTranscriberTests: XCTestCase {

    private let rate = Int(AudioFormat.sampleRate)

    // MARK: - Chunk planning

    func testShortAudioIsASingleChunk() {
        let chunks = ChunkPlan.chunks(sampleCount: rate * 10, chunkSeconds: 30)
        XCTAssertEqual(chunks, [0..<(rate * 10)])
    }

    func testLongAudioSplitsOnTheChunkBoundary() {
        let chunks = ChunkPlan.chunks(sampleCount: rate * 75, chunkSeconds: 30)
        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks[0], 0..<(rate * 30))
        XCTAssertEqual(chunks[1], (rate * 30)..<(rate * 60))
        XCTAssertEqual(chunks[2], (rate * 60)..<(rate * 75))
    }

    func testChunksExactlyCoverTheInputWithNoGapsOrOverlap() {
        let count = rate * 91
        let chunks = ChunkPlan.chunks(sampleCount: count, chunkSeconds: 30)
        XCTAssertEqual(chunks.first?.lowerBound, 0)
        XCTAssertEqual(chunks.last?.upperBound, count)
        for (a, b) in zip(chunks, chunks.dropFirst()) {
            XCTAssertEqual(a.upperBound, b.lowerBound, "gap or overlap between chunks")
        }
    }

    func testEmptyAudioProducesNoChunks() {
        XCTAssertTrue(ChunkPlan.chunks(sampleCount: 0, chunkSeconds: 30).isEmpty)
    }

    // MARK: - The final chunk no engine would accept

    // Roughly one recording in a hundred used to lose its entire transcript here. The plan cut
    // whatever was left over — down to a single sample — every engine throws below 0.3 s, and the
    // throw escaped the loop in `transcribe`, discarding ninety minutes of already-transcribed
    // chunks at the last one. Two independent repairs, tested separately.

    func testASingleSampleTailIsNotEmitted() {
        // The exact shape of the bug: 30 s and one sample.
        let chunks = ChunkPlan.chunks(sampleCount: rate * 30 + 1, chunkSeconds: 30)
        XCTAssertEqual(chunks, [0..<(rate * 30)])
    }

    func testATailJustUnderTheEngineFloorIsNotEmitted() {
        // 0.29 s — under FluidAudio's 0.3 s floor, so it could only ever have thrown.
        let count = rate * 60 + Int(0.29 * AudioFormat.sampleRate)
        let chunks = ChunkPlan.chunks(sampleCount: count, chunkSeconds: 30)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks.last?.upperBound, rate * 60)
    }

    func testATailAtTheEngineFloorIsKept() {
        // **The discriminating half.** A plan that dropped every short tail, rather than only the
        // ones below the floor, would also pass the two tests above — and would silently throw
        // away up to thirty seconds off the end of a lecture. Exactly 0.3 s is transcribable and
        // must survive.
        let count = rate * 60 + ChunkPlan.minimumFinalChunkSamples
        let chunks = ChunkPlan.chunks(sampleCount: count, chunkSeconds: 30)
        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks.last, (rate * 60)..<count)
    }

    func testAnOrdinaryShortTailIsStillKept() {
        // 12 s of tail. Nothing about this fix may cost audio anyone could hear.
        let chunks = ChunkPlan.chunks(sampleCount: rate * 42, chunkSeconds: 30)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks.last, (rate * 30)..<(rate * 42))
    }

    func testAWholeRecordingShorterThanTheFloorProducesNoChunks() {
        // A quarter-second recording — a mis-tap on the record button. No transcript either way;
        // what matters is that it is empty rather than an error.
        let chunks = ChunkPlan.chunks(sampleCount: Int(0.25 * AudioFormat.sampleRate), chunkSeconds: 30)
        XCTAssertTrue(chunks.isEmpty)
    }

    func testAShortButTranscribableRecordingStillProducesOneChunk() {
        let chunks = ChunkPlan.chunks(sampleCount: rate * 2, chunkSeconds: 30)
        XCTAssertEqual(chunks, [0..<(rate * 2)])
    }

    func testCoverageIsStillGaplessAfterTheTailIsDropped() {
        let count = rate * 90 + 3
        let chunks = ChunkPlan.chunks(sampleCount: count, chunkSeconds: 30)
        XCTAssertEqual(chunks.first?.lowerBound, 0)
        for (a, b) in zip(chunks, chunks.dropFirst()) {
            XCTAssertEqual(a.upperBound, b.lowerBound, "gap or overlap between chunks")
        }
        // Everything up to the dropped runt is still covered.
        XCTAssertEqual(chunks.last?.upperBound, rate * 90)
    }

    // MARK: - Assembly

    func testAssemblesOneSegmentPerChunkWithCorrectTimes() async throws {
        let engine = CountingTranscriber()
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)

        let payload = try await chunked.transcribe([Float](repeating: 0, count: rate * 75), progress: nil)

        XCTAssertEqual(payload.segments.count, 3)
        XCTAssertEqual(payload.segments[0].startMs, 0)
        XCTAssertEqual(payload.segments[0].endMs, 30_000)
        XCTAssertEqual(payload.segments[1].startMs, 30_000)
        XCTAssertEqual(payload.segments[2].endMs, 75_000)
    }

    func testFullTextIsTheSegmentsJoined() async throws {
        let engine = CountingTranscriber()
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)

        let payload = try await chunked.transcribe([Float](repeating: 0, count: rate * 75), progress: nil)
        XCTAssertEqual(payload.fullText, "chunk 1 chunk 2 chunk 3")
    }

    func testProgressReachesOneAndNeverGoesBackwards() async throws {
        let engine = CountingTranscriber()
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)

        final class Box: @unchecked Sendable { var values: [Double] = [] }
        let box = Box()
        _ = try await chunked.transcribe([Float](repeating: 0, count: rate * 90)) { box.values.append($0) }

        XCTAssertFalse(box.values.isEmpty)
        XCTAssertEqual(box.values.last ?? 0, 1.0, accuracy: 0.001)
        for (a, b) in zip(box.values, box.values.dropFirst()) {
            XCTAssertLessThanOrEqual(a, b)
        }
    }

    // MARK: - One chunk failing must not cost the lecture

    func testAFailingChunkIsSkippedAndTheRestSurvive() async throws {
        // The engine throws on the third of four chunks. Before this, that threw out of
        // `transcribe` and the caller got an error with no transcript at all — ninety minutes of
        // successfully transcribed audio discarded because of the last thirty seconds.
        let engine = FailingTranscriber(failOnCall: 3)
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)

        let payload = try await chunked.transcribe(
            [Float](repeating: 0, count: rate * 120), progress: nil
        )

        XCTAssertEqual(payload.segments.count, 3)
        XCTAssertEqual(payload.fullText, "chunk 1 chunk 2 chunk 4")
    }

    /// The property that makes a dropped chunk honest rather than hidden: times come from
    /// absolute sample indices, so the missing 60–90 s shows as a gap between segments instead of
    /// chunk 4 sliding up to pretend it started at 60 s. The text assertion above would pass
    /// against an implementation that renumbered; this one would not.
    func testAFailedChunkLeavesAHoleInTheTimes() async throws {
        let engine = FailingTranscriber(failOnCall: 3)
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)

        let payload = try await chunked.transcribe(
            [Float](repeating: 0, count: rate * 120), progress: nil
        )

        XCTAssertEqual(payload.segments.map(\.startMs), [0, 30_000, 90_000])
        XCTAssertEqual(payload.segments.last?.endMs, 120_000)
    }

    func testProgressStillReachesOneWhenAChunkFails() async throws {
        let engine = FailingTranscriber(failOnCall: 2)
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)

        final class Box: @unchecked Sendable { var values: [Double] = [] }
        let box = Box()
        _ = try await chunked.transcribe([Float](repeating: 0, count: rate * 90)) {
            box.values.append($0)
        }

        // A `continue` that skipped the progress call would leave the bar stuck below 1 for the
        // rest of the recording, which on the one screen that has nothing else to say reads as a
        // hang.
        XCTAssertEqual(box.values.count, 3)
        XCTAssertEqual(box.values.last ?? 0, 1.0, accuracy: 0.001)
    }

    func testEveryChunkFailingProducesAnEmptyTranscriptRatherThanAnError() async throws {
        // The model is loaded but refusing everything. An empty transcript is a lecture whose
        // audio is still on disk and can be retried; a thrown error at this point used to be the
        // same thing dressed up as a failure.
        let engine = FailingTranscriber(failOnCall: nil)
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)

        let payload = try await chunked.transcribe(
            [Float](repeating: 0, count: rate * 60), progress: nil
        )
        XCTAssertTrue(payload.segments.isEmpty)
        XCTAssertEqual(payload.fullText, "")
    }

    func testCancellingTheLastChunkThrowsRatherThanReturningAPartialPayload() async throws {
        // **Exactly one chunk, and that is what makes this discriminating.**
        //
        // The first version of this test cancelled during the first of four chunks and passed
        // whether or not the catch re-threw — because the `try Task.checkCancellation()` at the
        // top of the *next* iteration throws it anyway. With one chunk there is no next
        // iteration: a `catch` that swallowed cancellation would fall out of the loop and hand
        // back a payload, and the caller would be told a cancelled transcription succeeded and
        // produced nothing. That is a lecture reported as transcribed-to-empty.
        let engine = BlockingTranscriber()
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)
        let samples = [Float](repeating: 0, count: rate * 30)

        let task = Task { try await chunked.transcribe(samples, progress: nil) }
        // Long enough for the loop to be inside the chunk rather than before it.
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()

        do {
            let payload = try await task.value
            XCTFail("a cancelled transcription returned \(payload.segments.count) segments instead of throwing")
        } catch is CancellationError {
            // What must happen.
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }
    }

    func testTextForChunkReturnsNilRatherThanThrowing() async throws {
        // The live pass's entry point. It must never throw: a preview that gives up on the whole
        // lecture because one chunk failed is worse than a preview with a gap in it.
        let engine = FailingTranscriber(failOnCall: nil)
        try await engine.prepare()
        let chunked = ChunkedTranscriber(transcriber: engine, chunkSeconds: 30)
        let text = await chunked.text(forChunk: [Float](repeating: 0, count: rate * 30))
        XCTAssertNil(text)
    }

    func testTextForChunkReturnsTrimmedTextAndNilForSilence() async throws {
        let speaking = StubTranscriber(fixedText: "  said something  ", simulatedLatency: 0)
        try await speaking.prepare()
        let said = await ChunkedTranscriber(transcriber: speaking)
            .text(forChunk: [Float](repeating: 0, count: rate * 30))
        XCTAssertEqual(said, "said something")

        let silent = StubTranscriber(fixedText: "   ", simulatedLatency: 0)
        try await silent.prepare()
        let nothing = await ChunkedTranscriber(transcriber: silent)
            .text(forChunk: [Float](repeating: 0, count: rate * 30))
        XCTAssertNil(nothing)
    }

    func testEmptyChunkTextIsDroppedFromSegments() async throws {
        let silent = StubTranscriber(fixedText: "   ", simulatedLatency: 0)
        try await silent.prepare()
        let chunked = ChunkedTranscriber(transcriber: silent, chunkSeconds: 30)

        let payload = try await chunked.transcribe([Float](repeating: 0, count: rate * 60), progress: nil)
        // A silent chunk contributes nothing rather than a run of blank segments the UI would
        // have to filter later.
        XCTAssertTrue(payload.segments.isEmpty)
        XCTAssertEqual(payload.fullText, "")
    }
}
