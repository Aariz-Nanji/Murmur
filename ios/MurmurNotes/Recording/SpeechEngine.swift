import Foundation
import MurmurKit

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
