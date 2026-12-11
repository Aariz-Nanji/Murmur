// AVAudioPCMBuffer predates Sendable annotation; the converter input block below is invoked
// synchronously on the calling thread despite being typed @Sendable — the same reason
// `AudioRecorder` and `SystemAudioCapture` reach for @preconcurrency.
@preconcurrency import AVFoundation
import Foundation
import MurmurKit

/// Records an online class: what the Mac is playing, plus the user's own voice, into one file.
///
/// ### Why not `AudioRecorder`
/// Dictation accumulates in memory and is capped at five minutes, which is right for a sentence
/// pasted into a text field and catastrophic for a 92-minute lecture (~353 MB at the 64,000 B/s
/// this writes — float32, not the 16-bit rate the iPhone uses). `AudioRecorder`
/// is deliberately left alone; this is a second recorder with a different contract — one source
/// more, no cap, and every sample on disk before the next one arrives.
///
/// ### Nothing here starts on its own
/// `start` is only ever reached from a deliberate user action. The meeting watcher *offers*;
/// it does not record. Constructing a `MeetingRecorder` opens no device and allocates no engine.
@MainActor
public final class MeetingRecorder {

    public enum RecorderError: LocalizedError {
        case alreadyRecording

        public var errorDescription: String? {
            switch self {
            case .alreadyRecording:
                return "A meeting is already being recorded."
            }
        }
    }

    /// Built on `start` and torn down on `stop`, rather than held for the life of the app.
    /// Unlike dictation there is no first-press latency worth pre-warming away here — the user
    /// has just clicked "record this class" and is not measuring milliseconds — and an idle
    /// `AVAudioEngine` is one more thing holding a reference to an audio device.
    private var engine: AVAudioEngine?
    private var systemAudio: (any MeetingSystemAudio)?
    /// Owned from `start` until this recorder has seen its file finalised, and **that**, not
    /// `isRecording`, is what says there is a file still to close. `stop()` clears `isRecording`
    /// on its first line and may then wait a long time for the system-audio stream; a quit in
    /// that window used to find the flag false and leave the file open with up to two seconds of
    /// each source still in memory. See `closeFileForTermination`.
    private var mixer: MeetingMixer?
    private var microphoneTap: MeetingMicrophoneTap?
    private var configurationObserver: NSObjectProtocol?
    private var currentURL: URL?
    private var wantsMicrophone = false

    /// Latest smoothed level, 0...1, for the HUD meter.
    public private(set) var level: Float = 0

    /// Seconds of audio that have actually reached the file.
    ///
    /// Deliberately not a wall clock. If capture dies mid-lecture a clock keeps counting and the
    /// HUD keeps claiming to be recording; this number stops, which is the truth.
    public private(set) var elapsed: TimeInterval = 0

    /// The first write error of the session, set **as it happens** rather than at the end.
    ///
    /// A disk that fills at minute 3 has to be visible at minute 3. Reporting it only from
    /// `stop()` would let the user go on believing an hour is being captured while every write
    /// fails, which is the same silent loss in a slower form. `onWriteFailure` is the push
    /// version for a HUD that needs to react.
    ///
    /// The recording is *not* abandoned when this is set — a partially written lecture is still
    /// a lecture, and throwing the URL away is the failure this file exists to prevent.
    public private(set) var writeFailure: Error?

    public private(set) var isRecording = false

    /// True from the first line of `start` until it has either failed or set `isRecording`. See
    /// the guard at the top of `start`.
    private var isStarting = false

    /// The capture id of the class being recorded **right now**, or nil.
    ///
    /// Read by orphan adoption, and it is not optional politeness there: the mixer writes
    /// continuously, so a class in progress is on disk from its first second and has no outbox
    /// entry until Stop — by the file alone it is indistinguishable from audio left behind by a
    /// crash. See `MeetingSync.adoptOrphans`.
    ///
    /// Derived from the file's name rather than stored beside it, so there is one answer to "which
    /// capture is this file?" and `RecordingFile` owns it.
    public var liveRecordingId: UUID? {
        currentURL.flatMap { RecordingFile.clientId(forFileName: $0.lastPathComponent) }
    }

    /// Called on the main actor whenever `level` or `elapsed` changes (~30×/second).
    public var onProgress: (@MainActor (Float, TimeInterval) -> Void)?

    /// Called on the main actor once, the moment a write first fails.
    public var onWriteFailure: (@MainActor (Error) -> Void)?

    private let makeSystemAudio: @MainActor () -> any MeetingSystemAudio
    /// Where `start` puts a new recording. Asked at `start`, so constructing a recorder creates
    /// no folder.
    private let recordingsDirectory: @MainActor () -> URL

    public convenience init() {
        self.init(
            makeSystemAudio: { SystemAudioCapture() },
            recordingsDirectory: { MeetingAudioFile.directory() }
        )
    }

    /// The seam the quit tests use: a stream whose `stop()` never returns cannot be had from
    /// ScreenCaptureKit on demand, and a test must never write where the installed app keeps its
    /// recordings, including on the path where the thing it tests has failed.
    init(
        makeSystemAudio: @escaping @MainActor () -> any MeetingSystemAudio,
        recordingsDirectory: @escaping @MainActor () -> URL
    ) {
        self.makeSystemAudio = makeSystemAudio
        self.recordingsDirectory = recordingsDirectory
    }

    /// Tests only: put the recorder where the bottom of `start` leaves it, around a mixer the test
    /// built, without a microphone or Screen Recording access.
    func adoptForTesting(mixer: MeetingMixer, url: URL) {
        systemAudio = makeSystemAudio()
        self.mixer = mixer
        currentURL = url
        isRecording = true
    }

    // MARK: - Recording

    /// Begin recording. Only ever called from a deliberate user action.
    ///
    /// System audio is required — it is the lecture. The microphone is best-effort: if it is
    /// unavailable the class is still worth recording, so the failure is logged and capture
    /// continues without it rather than losing the hour.
    public func start(captureMicrophone: Bool) async throws {
        // Both flags, and `isStarting` is why this is not one. `isRecording` is not set until the
        // bottom of this method, which is two `await`s away — the microphone is prepared and
        // ScreenCaptureKit is started in between — so a second call arriving in that window passed
        // the guard, overwrote `mixer`, `systemAudio` and `currentURL`, and left the first
        // recording's file being written by a mixer nothing could reach and its `SCStream` running
        // for the life of the process. Unreachable today, because the only caller is a click on an
        // offer that is dismissed before it fires; `alreadyRecording` should still mean what its
        // name says.
        //
        // `mixer == nil` for the other end of the same thing: a `stop()` that is still waiting has
        // cleared `isRecording` but not finalised its file, and a start let through here would
        // replace the mixer that file is waiting on (and be torn down in turn when that stop
        // finally returned).
        guard !isRecording, !isStarting, mixer == nil else { throw RecorderError.alreadyRecording }
        isStarting = true
        defer { isStarting = false }

        let url = MeetingAudioFile.url(for: UUID(), in: recordingsDirectory())
        let writer = try MeetingAudioFile.open(at: url)

        wantsMicrophone = captureMicrophone
        // Cleared here rather than at the end of `start`: the mixer reports failures the moment
        // they happen, and the microphone tap can be delivering before `start` has returned.
        writeFailure = nil
        level = 0
        elapsed = 0

        let microphone = captureMicrophone ? prepareMicrophone() : nil
        if captureMicrophone && microphone == nil {
            murmurLog(.error, Log.audio, "audio",
                      "microphone unavailable; recording the meeting without the user's own voice")
        }

        let mixer = MeetingMixer(
            writer: writer,
            capturesMicrophone: microphone != nil,
            onProgress: { [weak self] level, frames in
                Task { @MainActor in
                    guard let self, self.isRecording else { return }
                    self.level = level
                    self.elapsed = Double(frames) / AudioFormat.sampleRate
                    self.onProgress?(self.level, self.elapsed)
                }
            },
            onFailure: { [weak self] error in
                Task { @MainActor in
                    guard let self else { return }
                    self.writeFailure = error
                    self.onWriteFailure?(error)
                }
            }
        )

        if let microphone {
            do {
                try startMicrophone(microphone, into: mixer)
            } catch {
                murmurLog(.error, Log.audio, "audio",
                          "microphone tap failed to start: \(error.localizedDescription)")
                mixer.microphoneWillNotArrive()
            }
        }

        let capture = makeSystemAudio()
        // Set before `start()`, as `SystemAudioCapture` requires, and never reassigned.
        capture.onSamples = { samples in mixer.appendSystem(samples) }
        do {
            try await capture.start()
        } catch {
            // System audio is the lecture. Without it there is nothing worth keeping, so unwind
            // completely — including the empty file, which would otherwise sit in the library
            // pretending to be a class.
            stopMicrophone()
            try? mixer.finish()
            try? FileManager.default.removeItem(at: url)
            throw error
        }

        systemAudio = capture
        self.mixer = mixer
        currentURL = url
        isRecording = true
        observeConfigurationChanges()
        murmurLog(.info, Log.audio, "audio",
                  "meeting recording started; microphone \(microphone != nil ? "on" : "off")")
    }

    /// Stop, finalise the file and hand back where it is. `nil` if nothing was recording — a
    /// stale menu item or a double-press, which must not fabricate a lecture.
    ///
    /// Deliberately does not `throw`. The brief's signature was `throws -> URL`, but the only
    /// thing that can go wrong at this point is a failed write, and throwing would take the URL
    /// of a nearly complete lecture with it. The error surfaces on `writeFailure` instead, and
    /// the file is always returned.
    @discardableResult
    public func stop() async -> URL? {
        guard isRecording else { return nil }
        isRecording = false

        await systemAudio?.stop()
        systemAudio = nil
        stopMicrophone()
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
            configurationObserver = nil
        }

        // Awaited, not `queue.sync`: this runs on the main actor, and a flush stuck behind a disk
        // that has stopped answering would hold the main thread with it, so the quit deadline in
        // `AppDelegate`, which is a main-actor task, could never fire. The mixer stays owned
        // until this returns, so a quit that gives up waiting still finds it.
        let finished = await mixer?.finishWithoutBlocking()
        if let error = finished?.failure {
            writeFailure = error
            murmurLog(.error, Log.audio, "audio",
                      "meeting recording had a write failure: \(error.localizedDescription)")
        }
        // Counted inside `finish`, so the tails it flushed are included.
        let frames = finished?.framesWritten ?? 0
        mixer = nil
        level = 0
        elapsed = Double(frames) / AudioFormat.sampleRate

        let url = currentURL
        currentURL = nil
        murmurLog(.info, Log.audio, "audio",
                  String(format: "meeting recording stopped; %.1f s written", elapsed))
        return url
    }

    /// Flush and close the audio file, synchronously, because the app is being quit.
    ///
    /// `applicationWillTerminate` is synchronous and `stop()` is not, so a `Task` started there is
    /// never run: on ⌘Q the recorder is simply abandoned mid-write. That is survivable — CAF is
    /// readable with its writer still open, which is the whole reason meetings are written in it,
    /// and the file is adopted on the next launch — but "survives because the format forgives us"
    /// is a weaker promise than "was closed properly".
    ///
    /// **Whoever still owns a mixer has a file to close.** The test is the mixer, not
    /// `isRecording`: a quit can arrive while `stop()` is still waiting for the system-audio
    /// stream, with the flag already false and the audio both sources had not yet covered still
    /// in memory. `finish` is idempotent, so if that `stop()` got there first this only reads the
    /// result.
    ///
    /// **Bounded.** This is the main thread on its way into `exit`. If the mixer's queue is stuck
    /// in a write, waiting for it would make Murmur impossible to quit, so after
    /// `terminationFlushBound` it is left: every chunk already written is in the file, and that is
    /// what the next launch adopts.
    ///
    /// **Only the file.** The system-audio stream and the audio engine are left as they are,
    /// because stopping them is asynchronous and there is no time left in which to await it; the
    /// process exiting releases both. No flag is changed either: nothing is going to read one
    /// again, and clearing `isRecording` would claim a stop that did not happen.
    ///
    /// Deliberately does not enqueue anything. Writing an outbox entry needs an `await` on an
    /// actor, which this context cannot do either — adoption at the next launch is what covers it,
    /// and it has to work anyway for `kill -9`, which calls nothing at all.
    public func closeFileForTermination() {
        closeFileForTermination(waitingAtMost: Self.terminationFlushBound)
    }

    /// How long a quit waits for the last audio to reach the file. A healthy flush is two seconds
    /// of samples and one close, which is milliseconds.
    static let terminationFlushBound: TimeInterval = 2

    func closeFileForTermination(waitingAtMost bound: TimeInterval) {
        guard let mixer else { return }
        guard let finished = mixer.finish(waitingAtMost: bound) else {
            murmurLog(.error, Log.audio, "audio",
                      "meeting file did not flush within the quit bound; what is on disk is left for the next launch")
            return
        }
        if let error = finished.failure {
            murmurLog(.error, Log.audio, "audio",
                      "meeting file did not close cleanly on quit: \(error.localizedDescription)")
        }
        murmurLog(.info, Log.audio, "audio",
                  String(format: "quit during a meeting; %.1f s closed and left for the next launch",
                         Double(finished.framesWritten) / AudioFormat.sampleRate))
    }

    // MARK: - Microphone

    private func prepareMicrophone() -> (format: AVAudioFormat, converter: AVAudioConverter)? {
        let engine = self.engine ?? AVAudioEngine()
        self.engine = engine

        let format = engine.inputNode.inputFormat(forBus: 0)
        // A zero sample rate means the device isn't really there — most often this is what a
        // missing microphone permission looks like from the audio engine's side.
        guard format.channelCount > 0, format.sampleRate > 0 else { return nil }

        // Resample only; the channel count is left alone and `AudioDownmix` flattens it after.
        // A stereo input — a USB interface, an aggregate device — handed to a converter with a
        // mono output format loses its second channel silently. See `AudioDownmix` for the
        // measurement.
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioFormat.sampleRate,
            channels: format.channelCount,
            interleaved: false
        ), let converter = AVAudioConverter(from: format, to: target) else { return nil }
        converter.reset()
        return (format, converter)
    }

    private func startMicrophone(
        _ microphone: (format: AVAudioFormat, converter: AVAudioConverter), into mixer: MeetingMixer
    ) throws {
        guard let engine else { return }
        let tap = MeetingMicrophoneTap(
            converter: microphone.converter,
            targetFormat: microphone.converter.outputFormat,
            onSamples: { samples in mixer.appendMicrophone(samples) }
        )
        microphoneTap = tap
        // Before the tap, never after. The mixer drops microphone audio while the microphone is
        // written off, and enqueuing this first is what guarantees the flag is back on by the
        // time the first revived chunk reaches the queue. A no-op on the initial start.
        mixer.microphoneDidResume()
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: microphone.format) { buffer, _ in
            tap.process(buffer)
        }
        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            microphoneTap = nil
            throw error
        }
    }

    private func stopMicrophone() {
        guard let engine else { return }
        if microphoneTap != nil {
            engine.inputNode.removeTap(onBus: 0)
        }
        engine.stop()
        microphoneTap = nil
        self.engine = nil
    }

    // MARK: - Device changes

    /// AirPods connecting halfway through a lecture invalidates the engine's format, and a tap
    /// feeding a stale converter produces nothing at all. Dictation lasts seconds and can afford
    /// to lose one; an hour of a class silently missing the user's questions cannot.
    ///
    /// The file is untouched by this — it is already on disk — so recovery is only ever
    /// rebuilding the microphone side. If the rebuild fails the recording continues on system
    /// audio alone, which the mixer handles as a stalled source.
    private func observeConfigurationChanges() {
        guard let engine else { return }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.rebuildMicrophone() }
        }
    }

    private func rebuildMicrophone() {
        guard isRecording, wantsMicrophone, let mixer else { return }
        murmurLog(.info, Log.audio, "audio", "audio device changed mid-meeting; rebuilding the tap")

        if let engine, microphoneTap != nil {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            microphoneTap = nil
        }
        guard let microphone = prepareMicrophone() else {
            mixer.microphoneWillNotArrive()
            murmurLog(.error, Log.audio, "audio", "no usable microphone after the device change")
            return
        }
        do {
            try startMicrophone(microphone, into: mixer)
        } catch {
            mixer.microphoneWillNotArrive()
            murmurLog(.error, Log.audio, "audio",
                      "could not restart the microphone after the device change: \(error.localizedDescription)")
        }
    }
}

/// What `MeetingRecorder` needs from the system-audio stream. `SystemAudioCapture` in the app.
protocol MeetingSystemAudio: AnyObject, Sendable {
    var onSamples: (([Float]) -> Void)? { get set }
    func start() async throws
    func stop() async
}

extension SystemAudioCapture: MeetingSystemAudio {}

// MARK: - Mixing two live sources

/// Aligns two independently arriving audio streams and writes their sum to disk.
///
/// ### The problem this exists to solve
/// `AudioMix.sum` takes two *complete* arrays. Here the two sources are live: ScreenCaptureKit
/// calls back on its own queue at its own cadence, the microphone tap fires on an audio thread
/// at a different one, and the chunks are neither matched in size nor aligned in time. Summing
/// whichever two chunks happen to be in hand writes the system's chunk unmixed and the
/// microphone's chunk after it, and every such mismatch shifts the microphone a little further
/// from the moment it was actually spoken. Over 90 minutes that is the difference between a
/// question landing on the sentence that prompted it and landing on the next topic.
///
/// ### The policy
/// Each source accumulates into its own pending buffer, and only the span **both** sources have
/// covered is drained and written. Sample *k* of the system stream is therefore always summed
/// with sample *k* of the microphone stream. Both arrive at 16 kHz after conversion, so equal
/// counts mean equal elapsed time — a premise that rests on neither converter losing frames as
/// it goes, which `SystemAudioCaptureTests` measures rather than assumes.
///
/// One caveat on "equal": each `AVAudioConverter` absorbs a one-time priming latency before it
/// starts returning as many frames as it takes — about 1,094 frames, 68 ms, on the system path.
/// The two sources therefore *begin* a fixed fraction of a syllable apart and nothing here
/// corrects it. It is a constant, it does not grow, and it is well under the length of a word;
/// alignment from that offset onwards is exact, which is what a 90-minute lecture needs.
///
/// ### When one source stalls
/// Waiting forever would let the other source's backlog grow to the size of the lecture — the
/// in-memory accumulation this whole recorder exists to avoid. So the lead is bounded: once one
/// source is more than `maxLeadFrames` ahead, the excess is written with silence standing in for
/// the stalled source. That keeps every sample at its true position in the timeline and caps the
/// memory held at two seconds per source.
///
/// Silence rather than dropping the leader's samples, because a stall means the stalled source
/// genuinely produced nothing for that span — its next chunk belongs to *now*, not to two
/// seconds ago. Two seconds is far larger than any chunk cadence either source uses, so ordinary
/// jitter never reaches it and clock drift between the two devices (tens of ppm at worst) would
/// take days to.
///
/// ### Threading
/// Everything below `queue` is confined to one serial queue, which is also what makes a single
/// `MeetingAudioFile.Writer` safe to share between two callback threads. The sources only
/// enqueue, so neither the audio thread nor ScreenCaptureKit's queue ever blocks on a disk
/// write. `@unchecked Sendable` rather than an actor for the same reason `TapProcessor` is:
/// `installTap` and `SCStreamOutput` hand us synchronous callbacks that cannot be actor isolated.
///
/// A callback that races `finish()` loses: `finished` is set inside the same `queue.sync` that
/// flushes and closes, so anything enqueued after it is dropped by the `guard !finished` in the
/// append methods. That is bounded at one chunk per source — tens of milliseconds at the very
/// end of a recording the user has already stopped — and is the right trade against writing to
/// a file that has been closed.
final class MeetingMixer: @unchecked Sendable {

    /// Two seconds. See "When one source stalls" above for why this number and not a smaller one.
    static let maxLeadFrames = Int(AudioFormat.sampleRate * 2)

    private let writer: MeetingAudioFile.Writer
    private let queue = DispatchQueue(label: "com.murmur.meeting-mixer", qos: .userInitiated)
    private let onProgress: (@Sendable (Float, Int) -> Void)?
    /// Fired once, on the first failed write, so a disk that fills at minute 3 is known at
    /// minute 3 rather than at the end of the lecture.
    private let onFailure: (@Sendable (Error) -> Void)?

    // MARK: Queue-confined state. Nothing below is touched off `queue`.
    private var system = PendingSamples()
    private var microphone = PendingSamples()
    private var capturesMicrophone: Bool
    private var meter = AudioLevelMeter()
    private var framesSinceProgress = 0
    private let framesBetweenProgress = Int(AudioFormat.sampleRate / 30)
    private var failure: Error?
    private var finished = false

    init(
        writer: MeetingAudioFile.Writer,
        capturesMicrophone: Bool,
        onProgress: (@Sendable (Float, Int) -> Void)? = nil,
        onFailure: (@Sendable (Error) -> Void)? = nil
    ) {
        self.writer = writer
        self.capturesMicrophone = capturesMicrophone
        self.onProgress = onProgress
        self.onFailure = onFailure
    }

    /// Delivered on ScreenCaptureKit's sample-handler queue.
    func appendSystem(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async { [self] in
            guard !finished else { return }
            system.append(samples)
            drainOnQueue(flushing: false)
        }
    }

    /// Delivered on the AVAudioEngine tap thread.
    ///
    /// Discarded outright while the microphone is not part of the mix. A tap that has been
    /// declared gone but is somehow still firing — a revived engine after a device change, a
    /// callback in flight when it was written off — would otherwise pile into a buffer that
    /// `drainOnQueue` no longer looks at: unbounded growth *and* a voice that never reaches the
    /// file. Dropping it is the honest half of that choice; `microphoneDidResume` is the other.
    func appendMicrophone(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async { [self] in
            guard !finished, capturesMicrophone else { return }
            microphone.append(samples)
            drainOnQueue(flushing: false)
        }
    }

    /// The microphone failed to start, or died and could not be rebuilt. Stop waiting for it —
    /// otherwise every write from here on is delayed by the full stall tolerance for no reason.
    func microphoneWillNotArrive() {
        queue.async { [self] in
            guard !finished, capturesMicrophone else { return }
            // Drain *before* clearing the flag, so the backlog the microphone did manage to
            // deliver is still mixed into the span it covers. Clearing first would send the
            // drain down the system-only branch and throw up to two seconds of the user's voice
            // away. Flushing rather than a partial drain because the system audio past that span
            // is genuinely un-mixable — the microphone produced nothing for it — so holding it
            // back would only delay it.
            drainOnQueue(flushing: true)
            capturesMicrophone = false
        }
    }

    /// A microphone that was written off has come back — a device change that failed and then
    /// succeeded on a later one.
    ///
    /// Must be called *before* the tap is installed. The serial queue gives that ordering
    /// meaning: this runs before any sample the revived tap enqueues, so no chunk is dropped by
    /// `appendMicrophone`'s guard and none is mixed against system audio from before the gap.
    ///
    /// Nothing has to be released first: both pending buffers are necessarily empty here. With
    /// the microphone out of the mix, system audio is written the moment it arrives and
    /// microphone audio is dropped rather than queued. So the returning voice cannot be paired
    /// with audio from before the gap — it starts at the next output frame, which is exactly
    /// where the timeline already is.
    func microphoneDidResume() {
        queue.async { [self] in
            guard !finished, !capturesMicrophone else { return }
            capturesMicrophone = true
        }
    }

    /// What a finished mixer left: how much reached the file, and the session's first write error
    /// if there was one.
    struct Finished: Sendable {
        let framesWritten: Int
        let failure: Error?
    }

    /// Flush both tails, close the file, and report the session's first write error if there was
    /// one. Idempotent. Blocks the caller until the queue has done it: see the two below for
    /// callers that cannot afford that.
    func finish() throws {
        if let failure = queue.sync(execute: finishOnQueue).failure { throw failure }
    }

    /// `finish`, awaited: the caller's thread is free while the queue flushes. For the main actor,
    /// where a `queue.sync` behind a stalled write stalls everything else on it too.
    func finishWithoutBlocking() async -> Finished {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: finishOnQueue()) }
        }
    }

    /// `finish`, waited for at most `bound` seconds; nil if the queue had not got to it by then.
    /// The flush is still queued in that case and runs if the queue ever moves. For termination,
    /// which has to block (nothing runs after it) but must not block for ever.
    func finish(waitingAtMost bound: TimeInterval) -> Finished? {
        let done = DispatchSemaphore(value: 0)
        let result = FinishedBox()
        queue.async { [self] in
            result.value = finishOnQueue()
            done.signal()
        }
        guard done.wait(timeout: .now() + bound) == .success else { return nil }
        return result.value
    }

    /// Written on the queue before the semaphore is signalled and read only after a successful
    /// wait, which is the ordering that makes it safe.
    private final class FinishedBox: @unchecked Sendable {
        var value: Finished?
    }

    private func finishOnQueue() -> Finished {
        if !finished {
            finished = true
            drainOnQueue(flushing: true)
            writer.close()
        }
        return Finished(framesWritten: writer.framesWritten, failure: failure)
    }

    /// Block until every enqueued chunk has been written. Teardown and tests only — calling this
    /// from a capture callback would put a disk write back on the audio thread.
    func waitForPendingWrites() {
        queue.sync {}
    }

    var framesWritten: Int {
        queue.sync { writer.framesWritten }
    }

    var elapsed: TimeInterval {
        Double(framesWritten) / AudioFormat.sampleRate
    }

    // MARK: - Draining

    /// `flushing` means "release everything both sources have, padding whichever is short" —
    /// used at the end of the recording and at either edge of the microphone being dropped from
    /// or added back to the mix.
    private func drainOnQueue(flushing: Bool) {
        let ready = readyFrames(flushing: flushing)
        guard ready > 0 else { return }

        let fromSystem = system.take(ready)
        guard capturesMicrophone else {
            write(fromSystem)
            return
        }
        let fromMicrophone = microphone.take(ready)
        // `AudioMix.sum` keeps the longer of the two in full and treats the shorter as ending in
        // silence, which is exactly the stall policy — so the padding needs no separate code.
        //
        // It is worth being explicit about why padding the *result* is enough, and why the
        // shorter source does not also need those silent frames pushed into its own buffer to
        // keep the two streams aligned afterwards. `readyFrames` never asks for more than the
        // leading source holds, so the laggard is always drained to empty here — `take` returns
        // everything it has. An empty buffer has no position left to be wrong about: the next
        // chunk that source delivers starts at index 0 and is written at the next output frame,
        // which is precisely where the padding just advanced the timeline to. A stall therefore
        // costs the silence it really was and nothing after it.
        // `testAudioAfterAStallLandsWhereTheSilenceLeftOff` and `testRepeatedStallsDoNotCompound`
        // are what hold that true.
        write(AudioMix.sum(fromSystem, fromMicrophone))
    }

    /// How many frames both sources have covered, plus anything the stall tolerance releases.
    private func readyFrames(flushing: Bool) -> Int {
        guard capturesMicrophone else { return system.count }
        if flushing { return max(system.count, microphone.count) }

        let common = min(system.count, microphone.count)
        let lead = max(system.count, microphone.count) - common
        return lead > Self.maxLeadFrames ? common + (lead - Self.maxLeadFrames) : common
    }

    private func write(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        do {
            try writer.append(samples)
        } catch {
            // Logged once. A disk that has filled fails on every subsequent write too, and 50
            // identical lines a second would bury the one that mattered.
            if failure == nil {
                failure = error
                murmurLog(.error, Log.audio, "audio",
                          "could not write meeting audio: \(error.localizedDescription)")
                onFailure?(error)
            }
            return
        }

        framesSinceProgress += samples.count
        guard framesSinceProgress >= framesBetweenProgress, let onProgress else { return }
        framesSinceProgress = 0
        let level = samples.withUnsafeBufferPointer { meter.level(for: $0) }
        onProgress(level, writer.framesWritten)
    }
}

/// A source's audio waiting for the other source to catch up.
///
/// A plain `Array` with `removeFirst(n)` would shuffle the whole backlog down on every callback —
/// up to 32,000 floats, 50 times a second. A read head instead, compacted only when it gets
/// large, keeps the common case a copy of just what is being written.
private struct PendingSamples {
    private var storage: [Float] = []
    private var head = 0

    var count: Int { storage.count - head }

    mutating func append(_ samples: [Float]) {
        storage.append(contentsOf: samples)
    }

    mutating func take(_ requested: Int) -> [Float] {
        let taken = min(requested, count)
        guard taken > 0 else { return [] }
        let result = Array(storage[head..<(head + taken)])
        head += taken
        if head == storage.count {
            storage.removeAll(keepingCapacity: true)
            head = 0
        } else if head >= 1 << 16 {
            storage.removeFirst(head)
            head = 0
        }
        return result
    }
}

// MARK: - The microphone side

/// The audio-thread half of `MeetingRecorder`'s microphone capture.
///
/// Structurally identical to `AudioRecorder`'s `TapProcessor`, and deliberately so — same
/// conversion, same `pendingInput` dance, same reasons. It is a separate type only because
/// `TapProcessor` is private to `AudioRecorder.swift` and hardwired to `SampleAccumulator`, the
/// fixed-capacity in-memory buffer a meeting must not use. `AudioRecorder` is not modified, so
/// the shared shape lives in the comments rather than in a shared class.
private final class MeetingMicrophoneTap: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let targetFormat: AVAudioFormat
    private let onSamples: @Sendable ([Float]) -> Void

    /// The buffer the converter's input block should hand over next. Instance state rather than
    /// a local captured by the block: the block is typed `@Sendable` by the SDK even though it
    /// is invoked synchronously, so capturing a mutable local in it is a data race as far as the
    /// compiler is concerned.
    private var pendingInput: AVAudioPCMBuffer?

    init(
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat,
        onSamples: @escaping @Sendable ([Float]) -> Void
    ) {
        self.converter = converter
        self.targetFormat = targetFormat
        self.onSamples = onSamples
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard capacity > 0,
              let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity)
        else { return }

        pendingInput = buffer
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { [self] _, statusOut in
            guard let next = pendingInput else {
                // Already handed this buffer over; the converter wants more than we have.
                statusOut.pointee = .noDataNow
                return nil
            }
            pendingInput = nil
            statusOut.pointee = .haveData
            return next
        }
        pendingInput = nil

        guard status != .error, error == nil, output.frameLength > 0,
              let samples = AudioDownmix.monoSamples(of: output)
        else { return }

        onSamples(samples)
    }
}
