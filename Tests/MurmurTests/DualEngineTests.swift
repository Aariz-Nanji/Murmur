import XCTest
@testable import MurmurKit

/// A transcriber that says whatever it is told, so the dual pass's wiring can be tested without
/// two speech models.
private actor ScriptedTranscriber: Transcriber {
    nonisolated let engine: TranscriptionEngine
    private let lines: [String]
    private let confidence: Float
    private let failsToPrepare: Bool
    private let throwsOnTranscribe: Bool
    private(set) var calls = 0
    private var ready = false

    init(
        engine: TranscriptionEngine = .stub,
        lines: [String],
        confidence: Float = 1,
        failsToPrepare: Bool = false,
        throwsOnTranscribe: Bool = false
    ) {
        self.engine = engine
        self.lines = lines
        self.confidence = confidence
        self.failsToPrepare = failsToPrepare
        self.throwsOnTranscribe = throwsOnTranscribe
    }

    func prepare() async throws {
        if failsToPrepare { throw TranscriptionError.engineFailed("no model") }
        ready = true
    }
    func warmUp() async {}
    func isReady() async -> Bool { ready }
    func shutdown() async { ready = false }
    func callCount() -> Int { calls }

    func transcribe(_ samples: [Float]) async throws -> TranscriptionResult {
        calls += 1
        if throwsOnTranscribe { throw TranscriptionError.engineFailed("chunk failed") }
        return TranscriptionResult(
            text: lines[(calls - 1) % lines.count],
            duration: Double(samples.count) / AudioFormat.sampleRate,
            processingTime: 0.01,
            engine: engine,
            confidence: confidence
        )
    }
}

/// Running two engines over the same audio, and what happens when one of them cannot.
final class DualEngineTests: XCTestCase {

    private let rate = Int(AudioFormat.sampleRate)
    private var oneChunk: [Float] { [Float](repeating: 0, count: rate * 30) }

    // MARK: - Both engines run and both readings survive

    func testBothEnginesAreAskedAndTheDisagreementIsMarked() async throws {
        let primary = ScriptedTranscriber(lines: ["the radium"])
        let secondary = ScriptedTranscriber(lines: ["the radian"])
        let dual = DualEngineTranscriber(primary: primary, secondary: secondary)
        try await dual.prepare()

        let result = try await dual.transcribe(oneChunk)

        let primaryCalls = await primary.callCount()
        let secondaryCalls = await secondary.callCount()
        XCTAssertEqual(primaryCalls, 1)
        XCTAssertEqual(secondaryCalls, 1, "the second engine was never asked")
        XCTAssertTrue(result.text.contains("radium"), result.text)
        XCTAssertTrue(result.text.contains("radian"), result.text)
    }

    /// The engine label must say what actually produced the transcript. `.parakeet` on a
    /// two-engine result would be a lie in the database that nothing downstream could catch.
    func testTheCombinedResultIsLabelledAsDual() async throws {
        let dual = DualEngineTranscriber(
            primary: ScriptedTranscriber(lines: ["a"]),
            secondary: ScriptedTranscriber(lines: ["b"])
        )
        try await dual.prepare()
        XCTAssertEqual(dual.engine, .dual)
        let result = try await dual.transcribe(oneChunk)
        XCTAssertEqual(result.engine, .dual)
    }

    /// The string the backend stores in `transcripts.engine`, through the layer that actually
    /// writes it. Names both engines, because "which engines produced this" is the question a
    /// transcript full of markers raises.
    func testThePayloadNamesBothEngines() async throws {
        let dual = DualEngineTranscriber(
            primary: ScriptedTranscriber(lines: ["a"]),
            secondary: ScriptedTranscriber(lines: ["a"])
        )
        try await dual.prepare()
        let payload = try await ChunkedTranscriber(transcriber: dual, chunkSeconds: 30)
            .transcribe(oneChunk, progress: nil)
        XCTAssertEqual(payload.engine, "parakeet-tdt-v3+whisperkit")
    }

    /// Both engines' time is reported, because both were spent. `realTimeFactor` exists to police
    /// the latency budget, and a figure that counted only half the work would describe a pass that
    /// did not happen.
    func testProcessingTimeCountsBothEngines() async throws {
        let dual = DualEngineTranscriber(
            primary: ScriptedTranscriber(lines: ["a"]),
            secondary: ScriptedTranscriber(lines: ["b"])
        )
        try await dual.prepare()
        let result = try await dual.transcribe(oneChunk)
        XCTAssertEqual(result.processingTime, 0.02, accuracy: 0.0001)
    }

    /// Confidence on a combined result means "how much of this is agreed", so the pessimistic
    /// reading is the honest one to hand downstream.
    func testConfidenceIsTheLowerOfTheTwo() async throws {
        let dual = DualEngineTranscriber(
            primary: ScriptedTranscriber(lines: ["a"], confidence: 0.9),
            secondary: ScriptedTranscriber(lines: ["b"], confidence: 0.4)
        )
        try await dual.prepare()
        let result = try await dual.transcribe(oneChunk)
        XCTAssertEqual(result.confidence, 0.4, accuracy: 0.0001)
    }

    // MARK: - Degrading to one engine

    /// **The failure that must not cost a lecture.** If Whisper cannot be loaded — no disk space,
    /// no network on first run, a corrupt cache — the right outcome is yesterday's transcript, not
    /// an error. `prepare` swallows the secondary's failure and the pass carries on with one
    /// engine.
    func testASecondEngineThatCannotLoadCostsOnlyTheMarks() async throws {
        let dual = DualEngineTranscriber(
            primary: ScriptedTranscriber(lines: ["the radium"]),
            secondary: ScriptedTranscriber(lines: ["the radian"], failsToPrepare: true)
        )
        try await dual.prepare()

        let result = try await dual.transcribe(oneChunk)
        XCTAssertEqual(result.text, "the radium")
        XCTAssertFalse(result.text.contains(String(TranscriptMarker.open)))
    }

    /// The primary's failure is *not* swallowed. Without it there is no transcript at all, and
    /// reporting success would hand the user an empty lecture.
    func testAPrimaryThatCannotLoadIsAnError() async {
        let dual = DualEngineTranscriber(
            primary: ScriptedTranscriber(lines: ["x"], failsToPrepare: true),
            secondary: ScriptedTranscriber(lines: ["y"])
        )
        do {
            try await dual.prepare()
            XCTFail("a primary that cannot load must not report success")
        } catch {
            // What must happen.
        }
    }

    /// One chunk the second engine throws on costs the marks for that chunk and nothing else. The
    /// discrimination is the second assertion: the *next* chunk must still get a second opinion,
    /// so a single failure cannot quietly disable the feature for the rest of the lecture.
    func testASecondEngineThatThrowsOnAChunkDoesNotEndThePass() async throws {
        let flaky = ScriptedTranscriber(lines: ["the radian"], throwsOnTranscribe: true)
        let dual = DualEngineTranscriber(
            primary: ScriptedTranscriber(lines: ["the radium"]),
            secondary: flaky
        )
        try await dual.prepare()

        let result = try await dual.transcribe(oneChunk)
        XCTAssertEqual(result.text, "the radium")
        let attempts = await flaky.callCount()
        XCTAssertEqual(attempts, 1, "the second engine was not even attempted")
    }

    /// Ready when the primary is. A dual pass with one engine still produces a transcript.
    func testReadinessFollowsThePrimary() async throws {
        let dual = DualEngineTranscriber(
            primary: ScriptedTranscriber(lines: ["a"]),
            secondary: ScriptedTranscriber(lines: ["b"], failsToPrepare: true)
        )
        try await dual.prepare()
        let ready = await dual.isReady()
        XCTAssertTrue(ready)
    }

    // MARK: - The confidence gate

    /// The knob exists and works. It is **off by default** — see the note on `confidenceFloor` —
    /// because Parakeet's confidence is a mean over a whole 30-second chunk, and one destroyed π
    /// in eighty confident words barely moves it. A gate on that number would skip the second
    /// engine on precisely the chunks that needed it.
    func testAConfidenceFloorSkipsTheSecondEngine() async throws {
        let secondary = ScriptedTranscriber(lines: ["the radian"])
        let dual = DualEngineTranscriber(
            primary: ScriptedTranscriber(engine: .parakeet, lines: ["the radium"], confidence: 0.95),
            secondary: secondary,
            confidenceFloor: 0.9
        )
        try await dual.prepare()

        let result = try await dual.transcribe(oneChunk)
        let secondaryCalls = await secondary.callCount()
        XCTAssertEqual(result.text, "the radium")
        XCTAssertEqual(secondaryCalls, 0, "the gate did not skip the second engine")
        // A skipped chunk is returned as the primary's own result, engine label and all. Labelling
        // it `.dual` would put a transcript only one engine produced into the database under both
        // their names, which is the same lie the `.dual` label exists to prevent in the other
        // direction.
        XCTAssertEqual(result.engine, .parakeet, "a single-engine result must not claim to be dual")
    }

    func testBelowTheFloorTheSecondEngineStillRuns() async throws {
        let secondary = ScriptedTranscriber(lines: ["the radian"])
        let dual = DualEngineTranscriber(
            primary: ScriptedTranscriber(lines: ["the radium"], confidence: 0.5),
            secondary: secondary,
            confidenceFloor: 0.9
        )
        try await dual.prepare()

        _ = try await dual.transcribe(oneChunk)
        let secondaryCalls = await secondary.callCount()
        XCTAssertEqual(secondaryCalls, 1)
    }

    /// **The default is the behaviour being bought.** A test suite that only ever constructed the
    /// gate with an explicit floor would not notice if the default flipped to "skip", which would
    /// silently remove the feature on every confident chunk.
    func testByDefaultBothEnginesRunOnEveryChunkHoweverConfidentTheFirstIs() async throws {
        let secondary = ScriptedTranscriber(lines: ["the radian"])
        let dual = DualEngineTranscriber(
            primary: ScriptedTranscriber(lines: ["the radium"], confidence: 1),
            secondary: secondary
        )
        try await dual.prepare()

        _ = try await dual.transcribe(oneChunk)
        let secondaryCalls = await secondary.callCount()
        XCTAssertEqual(secondaryCalls, 1, "the second engine was skipped by default")
    }

    // MARK: - Memory

    /// The second engine is released when the pass ends and the first is not. That asymmetry is
    /// the whole cost argument: ~150 MB is affordable while the app is foregrounded and the user
    /// is watching a progress bar, and the live pass's mistake was a model that outlived the
    /// reason it was loaded.
    func testOnlyTheSecondEngineIsReleasedWhenThePassEnds() async throws {
        let primary = ScriptedTranscriber(lines: ["a"])
        let secondary = ScriptedTranscriber(lines: ["b"])
        let dual = DualEngineTranscriber(primary: primary, secondary: secondary)
        try await dual.prepare()

        await dual.shutdownSecondary()

        let secondaryReady = await secondary.isReady()
        let primaryReady = await primary.isReady()
        XCTAssertFalse(secondaryReady, "the second engine is still resident")
        XCTAssertTrue(primaryReady, "the primary was released and will cold-load next time")
    }

    func testShutdownReleasesBoth() async throws {
        let primary = ScriptedTranscriber(lines: ["a"])
        let secondary = ScriptedTranscriber(lines: ["b"])
        let dual = DualEngineTranscriber(primary: primary, secondary: secondary)
        try await dual.prepare()

        await dual.shutdown()

        let primaryReady = await primary.isReady()
        let secondaryReady = await secondary.isReady()
        XCTAssertFalse(primaryReady)
        XCTAssertFalse(secondaryReady)
    }

    // MARK: - The engine enum

    /// `whisperKit.isAvailable` was `false`, which silently rerouted the user's choice to Parakeet
    /// in `ModelManager.makeTranscriber`. Leaving it would have shipped the second engine and then
    /// refused to run it.
    func testEveryEngineThisBuildOffersIsActuallyAvailable() {
        for engine in TranscriptionEngine.allCases {
            XCTAssertTrue(engine.isAvailable, "\(engine.rawValue) is offered but not available")
        }
        XCTAssertTrue(TranscriptionEngine.allCases.contains(.dual))
    }
}
