import Foundation

/// A transcriber that can report how its download is going.
///
/// Not part of `Transcriber` itself, because most implementations have nothing to report — the
/// stub has no files, and the protocol is the seam that lets a test double stand in for a 600 MB
/// model. A separate, optional conformance keeps "can you tell me about a download?" out of the
/// path every chunk goes through.
///
/// It exists because of what the phone showed: `Library/Application Support` did not exist at all,
/// there were no model files anywhere, and a partial WhisperKit download sat in `Documents`. The
/// 461 MB fetch had been failing for days **with nothing on screen at any point** — no progress,
/// no error, no retry — and five lectures were lost behind that silence. A download nobody can see
/// is a download nobody can fix.
public protocol ModelDownloading: Sendable {
    /// Download if needed and load. `progress` is called on an arbitrary queue.
    func prepare(progress: (@Sendable (ModelLoadProgress) -> Void)?) async throws
}

/// Whether this phone can transcribe anything at all.
///
/// Deliberately not `ModelManager.State`. That type describes a manager that owns its *own*
/// transcriber, and the iPhone app must not have one — `SpeechEngine` is the single owner of the
/// weights, and a second manager constructing a second Parakeet is a second 461 MB resident copy
/// and an app iOS kills rather than backgrounds. This is a plain value the app's one owner
/// publishes, with no model behind it.
public enum SpeechModelState: Equatable, Sendable {

    /// Not looked yet. Distinct from `missing` on purpose: "no model" is the sentence that sends a
    /// user into a 461 MB download, and saying it before checking is the one wrong answer here.
    case unknown

    /// Looked, and the files are not on this phone. This is what the user's device was in.
    case missing

    case downloading(ModelLoadProgress)

    /// The files are on this phone.
    case ready

    case failed(String)

    public var isReady: Bool { self == .ready }

    public var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }

    /// Whether a recording can be transcribed right now. `unknown` answers false, for the same
    /// reason it exists: not having looked is not the same as having found it.
    public var canTranscribe: Bool { self == .ready }
}

/// Where the compiled model files are, as a question about a directory rather than about a class.
///
/// Lifted out of `ModelManager` so that the iPhone app can ask "is the model on this phone?"
/// without constructing a `ModelManager`, which would construct a transcriber, which would be a
/// second copy of the weights. `ModelManager` now asks the same function, so there is one answer
/// rather than two that agree until one is edited.
public enum SpeechModelFiles {

    /// Every directory under `root` that holds compiled CoreML models.
    ///
    /// The shape of the search is FluidAudio's doing and is explained where it used to live: the
    /// SDK writes into `<root>/<repo-name>` rather than into the folder it is handed, and the repo
    /// name moves with the model version, so the rule is "any folder here containing a compiled
    /// model" rather than a hard-coded path.
    ///
    /// `root` is a parameter rather than a read of `AppPaths`, which is what makes this testable:
    /// the interesting answers are about a directory that does not exist and a directory holding
    /// the wrong things, and neither is reproducible against the real one.
    public static func compiledModelDirectories(in root: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []

        return contents.filter { url in
            guard url.hasDirectoryPath, url.lastPathComponent != "Logs" else { return false }
            let inner = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            return inner.contains { $0.hasSuffix(".mlmodelc") || $0.hasSuffix(".mlpackage") }
        }
    }

    public static func isDownloaded(in root: URL) -> Bool {
        !compiledModelDirectories(in: root).isEmpty
    }

    /// The answer for this device.
    ///
    /// **A compiled model, not a downloaded file.** The phone that lost the lectures had
    /// `Documents/huggingface/config.json` and `tokenizer.json` and no weights — a download that
    /// began and never finished. Anything that counted bytes present, or a folder existing, would
    /// have called that phone ready.
    public static var isDownloadedOnThisDevice: Bool {
        isDownloaded(in: AppPaths.applicationSupport)
    }
}

/// What the app says about the speech model, in one place.
///
/// In MurmurKit rather than in the Settings view for the reason every piece of copy in this app is
/// here: the iOS target is in neither test runner, so a `private var statusLine` in a SwiftUI view
/// is untested by construction — and the sentence that tells a user their lectures cannot be
/// transcribed until a 461 MB file arrives is not a sentence to ship untested.
public enum SpeechModelText {

    /// The right-hand side of the Settings row.
    public static func status(_ state: SpeechModelState) -> String {
        switch state {
        case .unknown: return "Checking…"
        case .missing: return "Not downloaded"
        case .downloading(let progress):
            // The percentage as well as the phase, because the phase alone ("Downloading model
            // (3 of 12 files)…") is what the user stared at for days without knowing whether it
            // was moving.
            return "\(Int((progress.fraction * 100).rounded()))%"
        case .ready: return "On this phone"
        case .failed: return "Download failed"
        }
    }

    /// The sentence under the row. Says what the state means for recordings, because that is the
    /// only reason a user is reading this screen.
    public static func footnote(_ state: SpeechModelState) -> String {
        switch state {
        case .unknown:
            return "Murmur transcribes on this phone, so the speech model has to be downloaded once before any recording can be turned into text."
        case .missing:
            return "Recordings are safe, but none of them can be transcribed until this is downloaded. It is about 600 MB and only happens once — use Wi-Fi if you can."
        case .downloading(let progress):
            return "\(progress.description) Keep Murmur open. Recordings already on this phone will wait for it."
        case .ready:
            return "Transcription runs entirely on this phone. Nothing about a recording is sent anywhere until its transcript is ready."
        case .failed(let message):
            return "The download did not finish: \(message) Nothing was lost — recordings on this phone wait until it succeeds."
        }
    }

    /// What the button says, or nil when there is nothing to press.
    ///
    /// Nil while downloading: a second tap on a running 600 MB download is how you get two of
    /// them.
    public static func actionTitle(_ state: SpeechModelState) -> String? {
        switch state {
        case .unknown, .downloading: return nil
        case .missing: return "Download the speech model"
        case .failed: return "Try the download again"
        case .ready: return "Download it again"
        }
    }
}
