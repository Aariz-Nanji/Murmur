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

    /// Which machine the recording is sitting on.
    ///
    /// Added when the Mac started keeping an outbox of its own. Every sentence below is about
    /// *where a recording is*, so the noun is the one word in them that cannot be shared — "saved
    /// on this phone", read in a Mac's menu bar, is simply false, and a user who is being told
    /// their lecture is safe deserves a sentence that is true about the machine in front of them.
    ///
    /// A parameter rather than two copies of the copy. The wording is the promise; a second set of
    /// strings for the Mac would be a second promise, drifting from this one the first time either
    /// is adjusted. Defaulted to `.phone` so every existing call site means exactly what it meant.
    public enum Device: Sendable {
        case phone
        case mac

        /// Reads directly into "saved on \(noun)".
        public var noun: String {
            switch self {
            case .phone: return "this phone"
            case .mac: return "this Mac"
            }
        }
    }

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
    ///
    /// Takes the device for the same reason its siblings do, and it matters most here: this is the
    /// string drawn largest and first, so "ON THIS PHONE" over a Mac's outbox is the one untruth
    /// nobody could miss. Uppercased from `Device.noun` rather than written out twice, so the two
    /// forms cannot drift.
    public static func heading(_ items: [QueuedCapture], on device: Device = .phone) -> String {
        needsThisPhone(items) ? "ON \(device.noun.uppercased())" : "WAITING TO UPLOAD"
    }

    /// The sentence under the cards.
    ///
    /// Three forms, and the third is the one that matters: when the speech model is the thing in
    /// the way, saying "these need transcribing" without saying why would leave the user pressing
    /// a button that cannot work.
    public static func footnote(_ items: [QueuedCapture], on device: Device = .phone) -> String {
        if items.contains(where: { $0.transcriptionFailure == .speechModelUnavailable }) {
            return "These are safe on \(device.noun). They cannot be transcribed until the speech "
                + "model has downloaded — open Settings to start it, then come back and finish "
                + "them."
        }
        if needsThisPhone(items) {
            return "These are safe on \(device.noun). Some of them still need transcribing; that "
                + "picks up where it left off, and they join the library once they reach the "
                + "server."
        }
        return "These are saved on \(device.noun). They join the library once they reach the server."
    }

    /// What to say about recordings this device is holding for an account it is not signed in to.
    ///
    /// Nil when there are none, which is almost always. When there are, saying nothing is the one
    /// unacceptable option: they will never move, and a queue that will never move while looking
    /// exactly like one that is about to is the silent-stuck state this whole vocabulary exists to
    /// prevent. It names the reason and the remedy, and it says they are safe, because they are —
    /// nothing here ever deletes them.
    public static func strandedNote(_ count: Int, on device: Device = .phone) -> String? {
        guard count > 0 else { return nil }
        let subject = count == 1 ? "1 recording is" : "\(count) recordings are"
        return "\(subject) waiting for a different account. They are safe on \(device.noun); sign "
            + "in to the account they were recorded for to send them."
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
    public static func status(for item: QueuedCapture, on device: Device = .phone) -> Status {
        if item.needsTranscription {
            return untranscribed(item.transcriptionFailure, on: device)
        }
        if item.isParked {
            return Status(
                label: "Upload did not succeed — saved on \(device.noun)", needsAttention: true
            )
        }
        return Status(label: "Waiting to upload", needsAttention: false)
    }

    /// The line for a recording that still owes a transcript, by why it does.
    ///
    /// Split out of `status(for:on:)` so that a screen holding a *reason* rather than an entry —
    /// the Mac reports a failure the moment a recording stops, before it has re-read the outbox —
    /// says the same words as the card it will draw a second later.
    public static func untranscribed(
        _ reason: TranscriptionFailureReason?, on device: Device = .phone
    ) -> Status {
        switch reason {
        case .speechModelUnavailable:
            return Status(
                label: "Not transcribed — the speech model is not on \(device.noun)",
                needsAttention: true
            )
        case .audioUnreadable:
            return Status(label: "Its audio could not be read", needsAttention: true)
        case .audioMissing:
            return Status(label: "Its audio is no longer on \(device.noun)", needsAttention: true)
        case .transcriptionFailed:
            return Status(label: "Transcribing did not finish", needsAttention: true)
        case nil:
            // Never attempted: the app was killed mid-transcription, or this recording was
            // adopted from a file left behind by a build that could lose one. Attention,
            // because nothing will pick it up without a tap.
            return Status(label: "Not transcribed yet", needsAttention: true)
        }
    }

    /// The same thing said in full, for somewhere with room for a sentence — an alert rather than
    /// a card.
    ///
    /// **Ends by saying the recording is safe, in every case**, because after the reordering this
    /// vocabulary exists to describe it always is: the outbox entry is written before anything
    /// that can fail. That sentence is the one thing a user needs when transcription fails, and
    /// leaving it to be inferred is how four lectures were believed lost.
    public static func explanation(
        for reason: TranscriptionFailureReason?, on device: Device = .phone
    ) -> String {
        switch reason {
        case .speechModelUnavailable:
            return "The speech model has not finished downloading, so this recording could not "
                + "be written up. Open Settings to download it. The recording is saved on "
                + "\(device.noun) and will wait."
        case .audioUnreadable:
            return "This recording's audio could not be read. It is still saved on \(device.noun)."
        case .audioMissing:
            return "The audio for this recording is no longer on \(device.noun)."
        case .transcriptionFailed:
            return "Transcribing did not finish. The recording is saved on \(device.noun) and you "
                + "can try again."
        case nil:
            return "This recording has not been transcribed yet. It is saved on \(device.noun) "
                + "and nothing about it has been lost."
        }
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
