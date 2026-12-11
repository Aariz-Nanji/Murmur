import AVFoundation
import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// Quitting while a class records, at the recorder: the audio that was captured reaches the file
/// even when the stop a quit waits for has hung, and nothing the quit does on the main thread
/// waits for the mixer's queue without a bound.
@MainActor
final class QuitDuringRecordingTests: XCTestCase {

    /// A system-audio stream whose `stop()` returns only when the test says so.
    private final class HangingSystemAudio: MeetingSystemAudio, @unchecked Sendable {
        var onSamples: (([Float]) -> Void)?
        private let lock = NSLock()
        private var released = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private let hangs: Bool

        init(hangs: Bool) { self.hangs = hangs }

        func start() async throws {}

        func stop() async {
            guard hangs else { return }
            await withCheckedContinuation { continuation in
                lock.lock()
                if released {
                    lock.unlock()
                    continuation.resume()
                } else {
                    waiters.append(continuation)
                    lock.unlock()
                }
            }
        }

        func release() {
            lock.lock()
            released = true
            let waiting = waiters
            waiters = []
            lock.unlock()
            waiting.forEach { $0.resume() }
        }
    }

    /// Given its folder, so a `start` that gets past the guard it should not still writes to a
    /// temporary directory.
    private static func recorder(_ audio: HangingSystemAudio) -> MeetingRecorder {
        MeetingRecorder(makeSystemAudio: { audio }, recordingsDirectory: { TestRecordings.directory })
    }

    private static func samples(of url: URL) throws -> Int {
        Int(try AVAudioFile(forReading: url).length)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 2) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// A mixer whose queue is stuck in a write, as on a disk that has stopped answering. The
    /// progress callback runs on that queue from inside `write`, so blocking it is a stalled
    /// write. Released after `seconds` so a regression fails on the clock instead of hanging the
    /// test run.
    private func stalledMixer(at url: URL, for seconds: TimeInterval) throws -> MeetingMixer {
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let mixer = try MeetingMixer(
            writer: MeetingAudioFile.open(at: url), capturesMicrophone: false,
            onProgress: { _, _ in
                entered.signal()
                gate.wait()
                gate.signal()
            }
        )
        mixer.appendSystem([Float](repeating: 0.5, count: 1_000))
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { gate.signal() }
        return mixer
    }

    // MARK: - Item 1: the file is finalised by whoever still owns the mixer

    /// The quit bound ran out while `stop()` was still waiting for the system-audio stream.
    /// `isRecording` is already false by then, and the audio both sources had not yet covered is
    /// still in the mixer: the termination flush has to write it.
    func testAQuitDuringAHungStopStillFlushesWhatWasCaptured() async throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }
        let audio = HangingSystemAudio(hangs: true)
        let recorder = Self.recorder(audio)
        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: true)
        recorder.adoptForTesting(mixer: mixer, url: url)

        // Held back: the microphone has not covered this second yet.
        mixer.appendSystem([Float](repeating: 0.5, count: 16_000))
        mixer.waitForPendingWrites()
        XCTAssertEqual(try Self.samples(of: url), 0)

        let stopping = Task { await recorder.stop() }
        await waitUntil { !recorder.isRecording }
        XCTAssertFalse(recorder.isRecording, "stop() is now waiting for the stream")

        recorder.closeFileForTermination()

        XCTAssertEqual(try Self.samples(of: url), 16_000, "the held-back second was dropped on quit")
        XCTAssertEqual(recorder.liveRecordingId, RecordingFile.clientId(forFileName: url.lastPathComponent),
                       "still this recorder's file until stop() has returned")

        // The stream answers after all: stop() finishes normally and does not close twice.
        audio.release()
        let stopped = await stopping.value
        XCTAssertEqual(stopped, url)
        XCTAssertNil(recorder.writeFailure)
        XCTAssertEqual(recorder.elapsed, 1, accuracy: 0.001)
    }

    /// A recorder still finalising one class must not be handed another: `start` would replace the
    /// mixer the first file is waiting on.
    func testARecorderStillFinishingAClassRefusesToStartAnother() async throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }
        let audio = HangingSystemAudio(hangs: true)
        let recorder = Self.recorder(audio)
        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: false)
        recorder.adoptForTesting(mixer: mixer, url: url)

        let stopping = Task { await recorder.stop() }
        await waitUntil { !recorder.isRecording }

        var startedASecondClass = false
        do {
            try await recorder.start(captureMicrophone: false)
            startedASecondClass = true
        } catch {
            XCTAssertTrue(error is MeetingRecorder.RecorderError)
        }
        XCTAssertFalse(startedASecondClass, "started a second class over one that is not finalised")

        audio.release()
        _ = await stopping.value
        // Only reached when the assertion above has failed: do not leave that file behind.
        if startedASecondClass, let extra = await recorder.stop() {
            try? FileManager.default.removeItem(at: extra)
        }
    }

    // MARK: - Item 2: nothing on the quit path waits for the mixer queue without a bound

    /// The mixer's queue is stuck in a write. `stop()` must wait for it without holding the main
    /// thread, or the quit deadline (which runs on the main actor) can never fire.
    func testTheQuitDeadlineFiresWhileTheFlushIsStalled() async throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = Self.recorder(HangingSystemAudio(hangs: false))
        recorder.adoptForTesting(mixer: try stalledMixer(at: url, for: 3), url: url)

        let started = Date()
        let finished = await BoundedWait.run(timeout: .milliseconds(200)) {
            await recorder.stop()
        }
        let waited = Date().timeIntervalSince(started)

        XCTAssertFalse(finished, "the stop cannot have finished: its flush is stalled")
        XCTAssertLessThan(waited, 1.5, "the deadline waited for the stalled flush")
    }

    /// `applicationWillTerminate` runs on the main thread and returns into `exit`. Its flush is
    /// given a bound and then left: what is already on disk is what the next launch adopts.
    func testTheTerminationFlushGivesUpOnAStalledQueue() async throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = Self.recorder(HangingSystemAudio(hangs: false))
        recorder.adoptForTesting(mixer: try stalledMixer(at: url, for: 3), url: url)

        let started = Date()
        recorder.closeFileForTermination(waitingAtMost: 0.2)
        let waited = Date().timeIntervalSince(started)

        XCTAssertLessThan(waited, 1.5, "quitting waited for the stalled flush")
        // What had reached the file before the stall is still there to adopt.
        XCTAssertEqual(try Self.samples(of: url), 1_000)
    }

    // MARK: - A normal Stop and save is unchanged

    func testAnOrdinaryStopFlushesClosesAndReturnsTheFile() async throws {
        let url = TestRecordings.url()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = Self.recorder(HangingSystemAudio(hangs: false))
        let mixer = try MeetingMixer(writer: MeetingAudioFile.open(at: url), capturesMicrophone: true)
        recorder.adoptForTesting(mixer: mixer, url: url)
        mixer.appendSystem([Float](repeating: 0.5, count: 16_000))
        mixer.appendMicrophone([Float](repeating: 0.25, count: 8_000))

        let stopped = await recorder.stop()

        XCTAssertEqual(stopped, url)
        XCTAssertFalse(recorder.isRecording)
        XCTAssertNil(recorder.liveRecordingId)
        XCTAssertNil(recorder.writeFailure)
        XCTAssertEqual(recorder.elapsed, 1, accuracy: 0.001)
        XCTAssertEqual(try Self.samples(of: url), 16_000)
        // Nothing left to close, and nothing to stop.
        recorder.closeFileForTermination()
        let again = await recorder.stop()
        XCTAssertNil(again)
    }
}
