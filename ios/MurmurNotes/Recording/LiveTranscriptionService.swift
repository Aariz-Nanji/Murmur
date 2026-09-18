import Foundation
import MurmurKit
import Observation
// For the memory-warning notification. See observeConditions().
import UIKit

/// The one Parakeet instance in the process.
///
/// **This matters more than it looks.** The model is ~461 MB resident. `CaptureCoordinator` used
/// to own a private `ParakeetTranscriber()`, which was fine while nothing else transcribed; the
/// live pass is a second caller, and a second instance would mean two copies of the weights and an
/// app iOS kills on sight. One instance, `prepare()` returns immediately once loaded, and the live
/// pass warming it up before Stop is a straight saving on the wait afterwards.
///
/// A `static let` on an enum rather than a property of either caller, because "who owns the model"
/// should not be a question with an owner — both use it and neither may release it out from under
/// the other. Nothing here ever calls `shutdown()` for exactly that reason; see the note on
/// thermal suspension below.
enum SpeechEngine {
    static let shared = ParakeetTranscriber()
}

/// What the live pass produced for a capture, so the post-stop pass can be compared against it.
///
/// A separate actor rather than a value handed along the call chain, because the two passes do not
/// meet: the live pass belongs to `AudioRecorderService` and ends at Stop, and the authoritative
/// pass is started afterwards by the library, which knows nothing about it. Keyed on `clientId`,
/// which is the identity both of them already have.
///
/// Bounded twice over. `take` removes, so the ordinary path holds a transcript only between Stop
/// and the end of the authoritative pass — and the dictionary is capped as well, because the
/// ordinary path is not the only one: a transcription that throws (a decode failure, a file that
/// has gone) never reaches the comparison, and its entry would sit there for the life of the
/// process. A few hundred kilobytes per orphan, in an app whose whole problem is being killed for
/// holding memory.
///
/// Two lectures' worth, which is one more than any correct sequence needs.
actor LiveTranscriptLog {

    static let shared = LiveTranscriptLog()

    private static let capacity = 2

    private var byCapture: [UUID: LiveTranscript] = [:]
    /// Insertion order, oldest first. A handful of UUIDs, so an array is cheaper than anything
    /// cleverer and is the only thing that makes "oldest" a question with an answer.
    private var order: [UUID] = []

    func record(_ transcript: LiveTranscript, for clientId: UUID) {
        if byCapture[clientId] == nil { order.append(clientId) }
        byCapture[clientId] = transcript

        while order.count > Self.capacity {
            byCapture.removeValue(forKey: order.removeFirst())
        }
    }

    func take(_ clientId: UUID) -> LiveTranscript? {
        order.removeAll { $0 == clientId }
        return byCapture.removeValue(forKey: clientId)
    }
}

/// Transcribes a lecture *while it is still being recorded*, as a preview.
///
/// ### What this is allowed to be
///
/// A pure reader. It opens the recording for reading, on a poll, and never writes, moves,
/// truncates or closes it. The writer is `AVAudioRecorder` in `mediaserverd`, a different process,
/// which is the reason this is safe rather than merely careful: there is no shared state for this
/// class to corrupt, no lock it can hold, and no thread it can block that capture depends on. If
/// it stalls, throws, deadlocks or is killed outright, the recording on disk is bit-for-bit what
/// it would have been and `CaptureCoordinator.finish` runs exactly as before. **Failure degrades
/// to today's behaviour by construction, not by careful coding**, and that is the only basis on
/// which running a 461 MB model during a lecture is defensible at all.
///
/// ### What it is not
///
/// Authoritative. The post-stop pass still produces the transcript that is stored and sent. This
/// text is shown on the recording screen and then discarded — except for a copy kept in
/// `LiveTranscriptLog` just long enough for `finish` to compare the two and log how often they
/// disagree. That counter is the evidence that would later justify promoting the live result and
/// removing the wait after Stop; without it, "they should be identical" is an argument rather than
/// a measurement.
///
/// The argument, for the record: `LiveChunkCursor` cuts at the same stride `ChunkPlan` does, from
/// sample zero, so chunk *k* is the same samples either way; `TranscriptSegment` times come from
/// absolute sample indices rather than from anything accumulated; and
/// `ParakeetTranscriber.runInference` builds a fresh `TdtDecoderState` per call, so no model state
/// crosses a chunk boundary. Transcribing chunk *k* during the recording should therefore be
/// byte-identical to transcribing it afterwards. Should.
///
/// ### The real risk is memory, not heat
///
/// Inference on the Neural Engine barely warms a phone; what kills an app recording for ninety
/// minutes in a pocket is jetsam. The model is resident for the whole lecture instead of for the
/// couple of minutes after Stop, and a backgrounded app holding 461 MB is exactly what iOS
/// reclaims first. This is precisely why the CAF change had to land first: a jetsam kill now costs
/// the seconds since the last flush rather than the lecture.
///
/// So the preview stands down — under memory pressure, and at `.serious` thermal state — and it
/// never, under any pressure, touches the recording. What it deliberately does **not** do is call
/// `shutdown()` to hand back the 461 MB: the post-stop pass shares that instance, and a live pass
/// unloading the model while the authoritative one is using it would trade a preview for the
/// transcript. Standing down means "stop running inference", not "free the model".
@MainActor
@Observable
public final class LiveTranscriptionService {

    /// Why the preview is or is not producing text. The recording screen says so rather than
    /// showing an empty panel that might equally mean silence.
    public enum State: Equatable, Sendable {
        /// Not running. No recording, or the pass was never started.
        case off
        /// Loading the speech model. First lecture after an update, mostly.
        case starting
        /// Running. Text appears roughly a chunk behind the microphone.
        case listening
        /// Stood down to protect the phone. Recording is unaffected.
        case resting(Reason)
        /// The model could not be loaded. The transcript after Stop is unaffected — it loads its
        /// own copy and may well succeed by then.
        case unavailable

        public enum Reason: Equatable, Sendable {
            case heat
            case memory
        }
    }

    /// The preview, oldest line first. Never the payload — see the note on the type.
    public private(set) var transcript = LiveTranscript()
    public private(set) var state: State = .off

    /// How far behind the microphone the text is, in seconds, as of the last chunk.
    /// Logged rather than shown: it is diagnostic, and a number ticking up next to a transcript
    /// reads as a fault even when it is 30 s by design.
    public private(set) var lagSeconds: Double = 0

    /// Seconds between looks at the file.
    ///
    /// Well under the 30 s chunk length, so a completed chunk is picked up promptly, and far above
    /// anything that could be called polling pressure: a look is one `open`/`close` of a local
    /// file. Sleeping until the next expected boundary instead would be tighter and wrong — the
    /// writer runs between 0.13 s and 2.70 s behind, so the boundary is not where the clock says
    /// it is.
    private let pollSeconds: Double = 3

    private var worker: Task<Void, Never>?
    private var conditionTokens: [any NSObjectProtocol] = []

    /// Read by the worker before each poll. Set by the thermal and memory observers.
    private var isResting = false

    public init() {}

    // MARK: - Lifecycle

    /// Begin previewing the recording at `url`.
    ///
    /// Called from `AudioRecorderService.start` and not from the recording screen, deliberately:
    /// the screen can be minimised mid-lecture, and a preview owned by a view would stop the
    /// moment the user went back to the library and restart — from sample zero — when they
    /// returned. The pass belongs to the recording, so it lives as long as the recording does.
    public func start(recordingAt url: URL, clientId: UUID) {
        guard worker == nil else { return }

        transcript = LiveTranscript()
        lagSeconds = 0
        state = .starting
        observeConditions()

        // `Task.detached` and `.utility`, both load-bearing. This class is `@MainActor`, so an
        // ordinary `Task` would inherit the main actor and run a 30-second speech model on the
        // thread drawing the timer. Detached gets it off; `.utility` tells the system this is
        // background work, so it is scheduled behind anything the user is waiting on — including,
        // and this is the point, the audio session.
        worker = Task.detached(priority: .utility) { [weak self] in
            await self?.run(url: url, clientId: clientId)
        }
    }

    /// Stop previewing. Idempotent, and never waits.
    ///
    /// Cancellation is a request the loop checks between chunks; a chunk already inside the model
    /// finishes rather than being torn out of CoreML mid-prediction. Nothing downstream waits for
    /// this — `AudioRecorderService.stop` returns the file URL immediately and the authoritative
    /// pass starts on it — so a live chunk still running for another two seconds delays nothing.
    public func stop() {
        worker?.cancel()
        worker = nil
        stopObserving()
        state = .off
        isResting = false
    }

    // MARK: - The loop

    /// `nonisolated` so it runs on the detached task's own executor rather than hopping to the
    /// main actor on entry — which is what a plain method on a `@MainActor` class would do, and
    /// would put the model straight back on the thread this whole arrangement exists to keep free.
    /// Every line that touches this object's state goes through an `await` and is visibly a hop.
    private nonisolated func run(url: URL, clientId: UUID) async {
        let engine = SpeechEngine.shared
        do {
            try await engine.prepare()
        } catch {
            murmurLog(.error, Log.asr, "live", "model unavailable, no preview: \(error.localizedDescription)")
            await set(state: .unavailable)
            return
        }
        guard !Task.isCancelled else { return }
        await set(state: .listening)

        let chunked = ChunkedTranscriber(transcriber: engine)
        var cursor = LiveChunkCursor(chunkSeconds: chunked.chunkSeconds)
        var peakFootprint: UInt64 = 0
        var chunksDone = 0

        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(pollSeconds))
            guard !Task.isCancelled else { break }
            if await isResting { continue }

            let frames = GrowingAudioFile.readableFrames(at: url)

            for range in cursor.take(availableSamples: frames) {
                let resting = await isResting
                guard !Task.isCancelled, !resting else { break }

                // A nil read costs one chunk of *preview* and nothing else. The cursor has
                // already moved past it, on purpose: rewinding would retry the same range every
                // three seconds for the rest of the lecture if the file genuinely could not
                // serve it, and a preview that stops moving is less alarming than one that
                // repeats itself. The authoritative pass reads the same audio after Stop.
                guard let samples = GrowingAudioFile.read(range, from: url) else {
                    murmurLog(.error, Log.asr, "live", "could not read samples \(range.lowerBound)–\(range.upperBound)")
                    continue
                }

                let started = Date()
                guard let text = await chunked.text(forChunk: samples) else { continue }
                guard !Task.isCancelled else { break }

                let behind = Double(frames - range.upperBound) / AudioFormat.sampleRate
                await append(text, range: range, lag: behind, clientId: clientId)

                chunksDone += 1
                if let footprint = Self.footprintBytes() {
                    peakFootprint = max(peakFootprint, footprint)
                }
                murmurLog(.debug, Log.asr, "live", String(
                    format: "chunk %.0f–%.0f s in %.0f ms, %.1f s behind, peak %.0f MB",
                    Double(range.lowerBound) / AudioFormat.sampleRate,
                    Double(range.upperBound) / AudioFormat.sampleRate,
                    Date().timeIntervalSince(started) * 1000,
                    behind,
                    Double(peakFootprint) / 1_000_000
                ))
            }
        }

        murmurLog(.info, Log.asr, "live", String(
            format: "preview ended after %d chunks, peak footprint %.0f MB",
            chunksDone, Double(peakFootprint) / 1_000_000
        ))
    }

    private func set(state newState: State) {
        // A rest that arrived while the model was loading must not be overwritten by the
        // `.listening` the loader sets on its way out.
        if isResting, case .listening = newState { return }
        state = newState
    }

    private func append(_ text: String, range: Range<Int>, lag: Double, clientId: UUID) async {
        transcript.append(text, range: range)
        lagSeconds = lag
        // Written after every chunk rather than once at Stop. Stop and the start of the
        // authoritative pass happen in the same turn of `finishRecording`, so a single write
        // posted at Stop would be racing the read that wants it.
        await LiveTranscriptLog.shared.record(transcript, for: clientId)
    }

    // MARK: - Standing down

    /// Watch for the two things that should stop inference — heat and memory pressure.
    ///
    /// **The current state is read before the observer is registered, and the order is the trap.**
    /// `thermalStateDidChangeNotification` fires on a *change*. An app that registers and then
    /// waits to be told is an app that never hears anything if the phone was already hot when the
    /// lecture started — which is the single most likely case, because the thing that heats a
    /// phone is having just been used. Reading first costs a duplicate notification in the rare
    /// case the state changes in between, which is harmless: `applyThermal` is idempotent.
    private func observeConditions() {
        stopObserving()

        applyThermal(ProcessInfo.processInfo.thermalState)

        conditionTokens.append(NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // `Notification` is not Sendable, so the value is read here and only a plain enum
            // crosses into the task — the same pattern the interruption observer next door uses.
            let thermal = ProcessInfo.processInfo.thermalState
            Task { @MainActor in self?.applyThermal(thermal) }
        })

        // Memory pressure is the one that actually ends this app, so it is observed even though
        // the brief was about heat. A warning is iOS saying "give something back or be killed",
        // and the largest thing this process holds that is not the lecture is the preview's
        // reason for existing. Standing down permanently for the rest of the recording rather
        // than resuming when the warning clears: there is no "pressure over" notification, and
        // guessing at one is how an app gets killed on the second warning.
        conditionTokens.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.rest(because: .memory) }
        })
    }

    private func stopObserving() {
        for token in conditionTokens { NotificationCenter.default.removeObserver(token) }
        conditionTokens.removeAll()
    }

    /// `.serious` and above stands the preview down; `.fair` and `.nominal` let it run.
    ///
    /// `.serious` is the point at which iOS is already throttling the CPU and the system is asking
    /// apps to shed work. Waiting for `.critical` would mean the preview was still asking for the
    /// Neural Engine while the OS was preparing to shut things down around it — and the recording
    /// is downstream of that.
    ///
    /// Heat is allowed to *lift*, unlike memory pressure: thermal state is a level that genuinely
    /// comes back down and the notification says so, so a phone that cools off gets its preview
    /// back. What it does not get back is the chunks it missed — the cursor has moved on.
    private func applyThermal(_ thermal: ProcessInfo.ThermalState) {
        switch thermal {
        case .serious, .critical:
            rest(because: .heat)
        case .nominal, .fair:
            guard isResting, case .resting(.heat) = state else { return }
            murmurLog(.info, Log.asr, "live", "thermal state back to \(thermal), resuming preview")
            isResting = false
            state = .listening
        @unknown default:
            break
        }
    }

    private func rest(because reason: State.Reason) {
        guard !isResting else { return }
        isResting = true
        state = .resting(reason)
        murmurLog(.info, Log.asr, "live", "preview standing down (\(reason)); recording unaffected")
    }

    // MARK: - Memory

    /// This process's physical footprint, which is the number jetsam judges an app on.
    ///
    /// `phys_footprint` and not `resident_size`: resident size counts pages shared with other
    /// processes and clean file-backed pages, so it overstates by hundreds of megabytes and would
    /// make the model look bigger than it is. Footprint is what the memory limit is applied to.
    ///
    /// Logged rather than acted on. The threshold at which iOS kills an app is not published and
    /// varies by device and by whether the app is foregrounded; a number this code invented would
    /// be wrong on most phones. The memory *warning* is the signal that is actually authoritative,
    /// and that is what `observeConditions` acts on.
    private nonisolated static func footprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }
}
