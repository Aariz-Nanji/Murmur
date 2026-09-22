import Foundation

/// What the library's section of not-yet-synced recordings says about itself.
///
/// ### Why this is a type and not four strings in a view
///
/// The section used to be about exactly one thing — recordings that were transcribed and had not
/// been uploaded — and said so: "WAITING TO UPLOAD" over "These are saved on this phone. They join
/// the library once they reach the server." Both sentences are now false for some of its
/// contents. A recording whose transcription failed, or whose transcription never ran because the
/// app was killed, is not waiting to upload; it is waiting for **this phone** to do something, and
/// nothing about reaching the server is the next step. Reusing that copy would put a reassuring
/// sentence over a recording that is not going anywhere until somebody taps something — which is
/// the same species of mistake as the bug this all exists to fix, where the app's silence was the
/// whole problem.
///
/// In MurmurKit rather than in `LibraryView` because the iOS target is in neither test runner. A
/// `private var footnote` in a SwiftUI view is untested by construction, and this is the copy that
/// tells a user whether a lecture is safe.
public enum WaitingSectionText {

    // MARK: - The section

    /// Whether anything here is waiting on this phone rather than on the network.
    public static func needsThisPhone(_ items: [QueuedCapture]) -> Bool {
        items.contains(where: \.needsTranscription)
    }

    /// The label above the cards.
    ///
    /// "ON THIS PHONE" the moment anything in it still owes a transcript, because at that point
    /// "waiting to upload" names the wrong half of the pipeline. Not "NOT UPLOADED", which reads
    /// as a failure notice over recordings that are merely in a queue and perfectly fine.
    public static func heading(_ items: [QueuedCapture]) -> String {
        needsThisPhone(items) ? "ON THIS PHONE" : "WAITING TO UPLOAD"
    }

    /// The sentence under the cards.
    ///
    /// Three forms, and the third is the one that matters: when the speech model is the thing in
    /// the way, saying "these need transcribing" without saying why would leave the user pressing
    /// a button that cannot work.
    public static func footnote(_ items: [QueuedCapture]) -> String {
        if items.contains(where: { $0.transcriptionFailure == .speechModelUnavailable }) {
            return "These are safe on this phone. They cannot be transcribed until the speech "
                + "model has downloaded — open Settings to start it, then come back and finish "
                + "them."
        }
        if needsThisPhone(items) {
            return "These are safe on this phone. Some of them still need transcribing; that "
                + "picks up where it left off, and they join the library once they reach the "
                + "server."
        }
        return "These are saved on this phone. They join the library once they reach the server."
    }

    /// The one button under the section, or nil when there is nothing to press.
    ///
    /// One button rather than one per state, because the section is a single list and a user
    /// looking at it has a single question — "what do I do about this?". The order of the cases is
    /// the answer to that question in order of what is actually blocking: the model first (nothing
    /// else can proceed without it), then the transcript, then the upload.
    public enum Action: Equatable, Sendable {
        /// The model is missing. Sends the user to Settings, where the download lives.
        case getSpeechModel
        /// Transcribe what still needs it, resuming rather than starting again.
        case finishTranscribing
        /// Un-park and re-drive the uploads.
        case retryUpload

        public var title: String {
            switch self {
            // Names what the user gets rather than what the app does. "Fix the speech model"
            // would suggest something is broken with the app; the file is simply not here yet.
            case .getSpeechModel: return "Get the speech model"
            // "Finish", not "Retry": it resumes a recording that already exists as a named,
            // filed entry, and the word is the difference between that and starting again.
            case .finishTranscribing: return "Finish transcribing"
            case .retryUpload: return "Try uploading again"
            }
        }
    }

    /// - Parameter isSpeechModelReady: whether the model files are on this phone. Passed in
    ///   rather than read here, because this type is pure and the answer is a directory listing.
    public static func action(
        _ items: [QueuedCapture], isSpeechModelReady: Bool
    ) -> Action? {
        if needsThisPhone(items) {
            return isSpeechModelReady ? .finishTranscribing : .getSpeechModel
        }
        if items.contains(where: \.isParked) { return .retryUpload }
        return nil
    }

    // MARK: - One card

    /// The line at the bottom of a card, and whether it is asking for something.
    public struct Status: Equatable, Sendable {
        public let label: String
        /// Whether to draw it in the attention role. True for everything that will not move on
        /// its own, and false for the ordinary case of a recording sitting in a queue.
        public let needsAttention: Bool

        public init(label: String, needsAttention: Bool) {
            self.label = label
            self.needsAttention = needsAttention
        }
    }

    /// What one card says it is doing.
    ///
    /// The untranscribed states come first, because they are the more specific truth: an entry
    /// that owes a transcript is also unsynced, and "Waiting to upload" over it would be the
    /// reassuring half of a sentence whose other half is "…once something transcribes it, which
    /// nothing is going to do by itself".
    public static func status(for item: QueuedCapture) -> Status {
        if item.needsTranscription {
            switch item.transcriptionFailure {
            case .speechModelUnavailable:
                return Status(
                    label: "Not transcribed — the speech model is not on this phone",
                    needsAttention: true
                )
            case .audioUnreadable:
                return Status(label: "Its audio could not be read", needsAttention: true)
            case .audioMissing:
                return Status(label: "Its audio is no longer on this phone", needsAttention: true)
            case .transcriptionFailed:
                return Status(label: "Transcribing did not finish", needsAttention: true)
            case nil:
                // Never attempted: the app was killed mid-transcription, or this recording was
                // adopted from a file left behind by a build that could lose one. Attention,
                // because nothing will pick it up without a tap.
                return Status(label: "Not transcribed yet", needsAttention: true)
            }
        }
        if item.isParked {
            return Status(
                label: "Upload did not succeed — saved on this phone", needsAttention: true
            )
        }
        return Status(label: "Waiting to upload", needsAttention: false)
    }

    /// What the confirmation in front of discarding one of these says.
    ///
    /// Two forms, because the old one promised to delete "its transcript and its audio" and an
    /// untranscribed recording has no transcript. Over-describing what a destructive button
    /// destroys is not harmless: it is how a user learns the sentences on these dialogs are
    /// approximate, and the one dialog that has to be read is the irreversible one.
    public static func discardMessage(for item: QueuedCapture) -> String {
        if item.needsTranscription {
            return "This one is only on this phone. It was never transcribed and never reached "
                + "the server, so there is no copy anywhere else. Its audio is deleted. Nothing "
                + "brings it back."
        }
        return "This one is only on this phone — it never finished uploading, so there is no "
            + "copy on the server. Its transcript and its audio are deleted. Nothing brings it "
            + "back."
    }
}
