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
