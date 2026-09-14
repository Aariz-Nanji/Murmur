import AVFoundation
import Foundation
import MurmurKit

/// Everything that happens after Stop: decode the file, transcribe it, queue the transcript.
///
/// Ordering is deliberate. The payload is enqueued to disk *before* any upload is attempted, so
/// killing the app between transcription and sync costs nothing — the queue picks it up on the
/// next launch, and sync is idempotent on `clientId`, so a resend updates rather than duplicates.
@MainActor
final class CaptureCoordinator {

    static let shared = CaptureCoordinator()

    private var cachedQueue: SyncQueue?

    /// Nil until the device has been enrolled.
    ///
    /// Built on demand and cached rather than `lazy`, and the difference is load-bearing: a
    /// `lazy var` is evaluated exactly once, so a read taken before enrolment would memoise
    /// `nil` and this singleton would have no queue for the rest of the process — every
    /// recording silently unsendable. Now the only thing memoised is a queue that was actually
    /// built.
    private var queue: SyncQueue? {
        if let cachedQueue { return cachedQueue }
        guard let key = DeviceEnrolment.deviceKey else { return nil }
        let built = SyncQueue(
            directory: URL.documentsDirectory.appendingPathComponent("SyncQueue", isDirectory: true),
            client: MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)
        )
        cachedQueue = built
        return built
    }

    private let transcriber = ParakeetTranscriber()

    func finish(
        recording url: URL,
        session: RecordingSession,
        title: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try await transcriber.prepare()

        let samples = try Self.decode(url)
        let chunked = ChunkedTranscriber(transcriber: transcriber)
        let transcript = try await chunked.transcribe(samples, progress: progress)

        let payload = CapturePayload(
            clientId: session.clientId,
            type: session.type,
            title: title,
            startedAt: session.startedAt,
            durationSeconds: session.durationSeconds,
            transcript: transcript,
            bookmarks: session.bookmarks
        )

        // Enqueue first, drain second. If the app dies between the two, the lecture is safely on
        // disk and the next drain sends it.
        try await queue?.enqueue(payload)
        _ = await queue?.drain()

        // Then push the note queue. The server does start a job when the transcript lands, but its
        // eager drain is best-effort and does nothing at all when the sync itself ate the sixty
        // second budget — which a large transcript insert against a cold database easily does. So
        // the phone is the primary driver, not a backstop.
        //
        // Not awaited, and deliberately outside the caller's error path: a lecture that synced
        // fine must not report an error because a nudge did not land.
        NoteQueueNudger.shared.nudge()
    }

    // MARK: - Re-driving the outbox

    /// Send anything still sitting on disk.
    ///
    /// `SyncQueue.drain()` used to have exactly one call site — the line above, right after a
    /// recording was transcribed — which made the outbox durable but single-shot. A lecture
    /// recorded with no signal got one attempt, failed it, and then waited for the user to
    /// happen to record *another* lecture, because nothing else ever drained. That also made
    /// `BackoffPolicy.standard`'s documented "roughly an hour of trying" fictional: twelve
    /// attempts at growing intervals only happen if something asks twelve times.
    ///
    /// Safe to call as often as a screen likes. Items inside their backoff are skipped by
    /// `isDue`, parked items are skipped entirely, and sync is idempotent on `clientId`.
    @discardableResult
    func drainPending() async -> DrainReport {
        await queue?.drain() ?? DrainReport()
    }

    /// What is still waiting to reach the server, so the library can show it.
    ///
    /// Worth showing for the same reason the outbox exists: until a capture syncs it does not
    /// appear in the library at all, because the library lists what the *server* has. A lecture
    /// recorded in a basement therefore vanished from the user's point of view while being
    /// perfectly safe on disk, which is the worst possible combination of true and reassuring.
    func pendingUploads() async -> [QueuedCapture] {
        await queue?.pending() ?? []
    }

    /// Un-park everything and try it immediately — the "try again" button's action.
    ///
    /// `retryParked()` had zero call sites before this. Parking exists precisely so a user can
    /// re-drive an item the queue gave up on, and nothing in the app could.
    @discardableResult
    func retryParkedUploads() async -> DrainReport {
        guard let queue else { return DrainReport() }
        await queue.retryParked()
        return await queue.drain()
    }

    /// Read the AAC file back as 16 kHz mono Float32 — the format the model wants.
    ///
    /// Note this loads the entire recording into memory: ~344 MB for a 90-minute lecture at
    /// 16 kHz, alongside a ~471 MB model. `ChunkedTranscriber` bounds what the *model* sees, not
    /// what the process holds. Streaming chunk-by-chunk from the file would fix that and belongs
    /// here rather than in MurmurKit, which cannot import AVFoundation.
    private static func decode(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioFormat.sampleRate,
            channels: AVAudioChannelCount(AudioFormat.channelCount),
            interleaved: false
        ) else { throw TranscriptionError.engineFailed("could not build the target audio format") }

        let accumulator = SampleAccumulator(sampleRate: AudioFormat.sampleRate)
        accumulator.prepare(forSeconds: Double(file.length) / file.fileFormat.sampleRate + 1)

        guard let converter = AVAudioConverter(from: file.processingFormat, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16384),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 16384)
        else { throw TranscriptionError.engineFailed("could not build the audio converter") }

        // The converter's input block is typed `@Sendable` by the SDK even though it is invoked
        // synchronously on this thread, so a mutable local captured inside it is a data race as
        // far as the compiler is concerned. `Sources/MurmurCore/Audio/AudioRecorder.swift` hit
        // exactly this and solved it the same way: confine the state to an object.
        let feed = ConverterFeed()

        // Driven by `framePosition` against `length`, NOT by waiting for a zero-length read.
        //
        // `AVAudioFile.read(into:)` **throws** at end of file rather than returning a buffer with
        // `frameLength == 0`, so a `while true` loop that breaks on zero never reaches its exit
        // condition — it consumes the whole file and then throws on the following read. That
        // surfaced as "OSStatus error -39" (eofErr) on every single recording, which looked like
        // a corrupt-file problem and was really an off-by-one-read.
        while file.framePosition < file.length {
            try file.read(into: input)
            // Belt and braces: if a future SDK does return an empty buffer at EOF, stop rather
            // than spinning forever against a `framePosition` that no longer advances.
            if input.frameLength == 0 { break }

            feed.pending = input
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                guard let next = feed.pending else {
                    status.pointee = .noDataNow
                    return nil
                }
                feed.pending = nil
                status.pointee = .haveData
                return next
            }
            if let error { throw TranscriptionError.engineFailed(error.localizedDescription) }
            if let channel = output.floatChannelData?[0], output.frameLength > 0 {
                accumulator.append(channel, count: Int(output.frameLength))
            }
        }

        return accumulator.takeSamples()
    }
}

/// Holds the buffer the converter's input block should hand over next.
///
/// Exists only so that state is not a mutable local captured by a `@Sendable` closure. Confined
/// to one synchronous decode loop on one thread, which is why `@unchecked` is honest here rather
/// than a shrug.
private final class ConverterFeed: @unchecked Sendable {
    var pending: AVAudioPCMBuffer?
}
