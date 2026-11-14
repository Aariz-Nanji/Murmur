import Foundation
import MurmurKit
import Observation

/// The speech models in this process, and the only place they are constructed.
///
/// ### Why a single owner
///
/// Parakeet is ~461 MB resident and Whisper base.en is ~150 MB. A second instance of either is a
/// second copy of the weights and an app iOS kills rather than backgrounds, so "who owns the
/// model" must not be a question with more than one answer. It used to live beside the live
/// transcription service, which was the *other* caller; that has gone, and the reason for a single
/// owner has not — `CaptureCoordinator` is now the only caller, and keeping the models here rather
/// than as its private properties is what stops the next caller quietly making a second pair.
///
/// ### What stays loaded and what does not
///
/// `parakeet` is never shut down. It is the engine every transcript needs, loading it costs
/// several seconds, and the cost of holding it is one the app has always paid.
///
/// `whisper` **is** shut down, by `DualEngineTranscriber.shutdownSecondary`, as soon as the pass
/// after Stop finishes. That asymmetry is the memory argument in one line: the second engine is
/// affordable because it is resident only while the app is foregrounded and the user is watching a
/// progress bar, and the mistake the live pass made was holding a model through ninety backgrounded
/// minutes. Keeping Whisper loaded "in case the next lecture wants it" would be that mistake again,
/// for a smaller model.
enum SpeechEngine {

    /// The primary. Fast, punctuates by itself, and the one that produces a transcript on its own
    /// if anything else fails.
    static let parakeet = ParakeetTranscriber()

    /// The second opinion. Loaded on demand by the dual pass and released when it ends.
    static let whisper = WhisperKitTranscriber()

    /// What `CaptureCoordinator` actually transcribes with.
    ///
    /// `confidenceFloor` is left at its default of nil — both engines run on every chunk. The
    /// reasoning, which is about a mean over thirty seconds being a poor detector of one bad word,
    /// is on the property itself and is worth reading before anyone sets it.
    static let dual = DualEngineTranscriber(primary: parakeet, secondary: whisper)
}

/// Whether this phone can transcribe, as something a screen can show and a button can change.
///
/// ### Why this exists
///
/// It did not, and that is the second half of how five lectures were lost. `ModelManager` has had
/// a `state`, a `ModelLoadProgress` and a `redownload()` since the Mac app was written, and **the
/// iPhone app has never shown any of it**: there is no model screen, no progress, no error and no
/// retry. So a 600 MB download that failed on 19 September went on failing until the 22nd with
/// nothing anywhere saying so — the phone had no `Application Support` directory at all, no
/// compiled model, and a WhisperKit download that stopped after two JSON files. Every recording
/// since died at `prepare()`, and the app's only response was an alert the user read as a network
/// blip.
///
/// ### Why not `ModelManager`
///
/// Because `ModelManager` owns a transcriber, and this app already has one owner of those —
/// `SpeechEngine`. A second manager would construct a second Parakeet: another ~461 MB of weights,
/// in a process iOS kills rather than backgrounds. So this drives `SpeechEngine.dual`, the
/// instance every transcript already goes through, and holds no model of its own. What it holds is
/// a `SpeechModelState`, which is a value.
@MainActor
@Observable
final class SpeechModelDownload {

    static let shared = SpeechModelDownload()

    private(set) var state: SpeechModelState = .unknown

    /// Non-nil while a download is running. Also the lock: one 600 MB fetch at a time.
    private var task: Task<Void, Never>?

    /// Look at the disk, without downloading anything.
    ///
    /// Cheap — a directory listing — so screens call it whenever they appear. Deliberately does
    /// nothing while a download is in flight: the files are not all there yet by definition, and
    /// overwriting the progress with "Not downloaded" would make a working download look broken.
    func refresh() {
        guard task == nil else { return }
        state = SpeechModelFiles.isDownloadedOnThisDevice ? .ready : .missing
    }

    /// Fetch and load the model, reporting as it goes.
    ///
    /// Safe to call when it is already running: the guard makes a second tap a no-op rather than
    /// a second download.
    func download() {
        guard task == nil else { return }
        state = .downloading(ModelLoadProgress(fraction: 0, phase: .preparing))

        task = Task { [weak self] in
            do {
                try await SpeechEngine.dual.prepare { progress in
                    // FluidAudio calls this on an arbitrary queue, hence the hop.
                    Task { @MainActor in self?.state = .downloading(progress) }
                }
                self?.state = .ready
            } catch {
                let message = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                self?.state = .failed(message)
            }
            // **The second engine goes straight back, exactly as it does after a transcription
            // pass.** A download started from Settings loads Whisper as well as Parakeet, and
            // leaving its ~150 MB resident because the user visited a settings screen is the same
            // mistake the live preview made, arrived at from a new direction. Parakeet stays, as
            // it always does, so the download's whole benefit is kept.
            await SpeechEngine.dual.shutdownSecondary()
            self?.task = nil
        }
    }
}
