import Foundation

// MARK: - The seam

/// What the system is asked to show while a run transcribes in the background.
public struct TranscriptionTaskRequest: Equatable, Sendable {
    public let title: String
    public let subtitle: String
    /// `TranscriptionTaskPresentation.unitsPerRecording` per recording awaiting transcription.
    public let totalUnitCount: Int64

    public init(title: String, subtitle: String, totalUnitCount: Int64) {
        self.title = title
        self.subtitle = subtitle
        self.totalUnitCount = totalUnitCount
    }
}

/// Whoever can ask the operating system for time to transcribe with the screen off.
///
/// A protocol with one method, and the reason is the spec's: `BGTaskScheduler` cannot be
/// unit-tested — it needs a real bundle, a real identifier list and a real scheduler — and it uses
/// iOS 26 symbols this package (macOS 14 / iOS 17) may not name. So the decision ("durable write,
/// then submit, then — only if submitting failed — transcribe inline") lives in `CaptureFinisher`
/// where a fake that throws can drive it, and the platform call lives in the app target where no
/// decision does.
///
/// `submit` returning means the system has accepted the work and will call back into
/// `CaptureFinisher.resumeUnfinished` itself. Throwing means it will not, and the caller still has
/// the foreground to do the work in.
public protocol ContinuedTranscriptionHost: Sendable {
    func submit(_ request: TranscriptionTaskRequest) async throws
}

/// How `CaptureFinisher.finish` got the transcription going. Returned for the caller's benefit —
/// the screen says different things — and so a test can assert on the route rather than infer it.
public enum FinishRoute: Equatable, Sendable {
    /// A run was already in progress (or had just been submitted); it will pick this one up.
    case joinedRunningPass
    /// The system accepted a background task, which will transcribe this and anything else waiting.
    case submitted
    /// No host, or the host refused: transcribed here and now, exactly as before any of this.
    case transcribedInline
}

// MARK: - What the system UI says

/// The words and numbers handed to the system's progress UI.
///
/// Pure, because "which words does the Dynamic Island get" is the only interesting thing about it,
/// and that is string formatting and arithmetic.
public enum TranscriptionTaskPresentation {

    /// Progress units per recording. A run's total is this times the number of recordings it has
    /// seen; a recording added mid-run raises the total rather than resetting the bar.
    public static let unitsPerRecording: Int64 = 1000

    /// The lecture's own name, because the system truncates from the end and the name is the one
    /// thing that differs between three queued lectures. Never empty — an adopted recording with no
    /// title still gets something the system will show.
    public static func title(for item: QueuedCapture) -> String {
        let trimmed = item.payload.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Your recording" : trimmed
    }

    /// "Transcribing · 1 of 3", or just "Transcribing" when there is one.
    public static func subtitle(position: Int, of total: Int) -> String {
        guard total > 1 else { return "Transcribing" }
        return "Transcribing · \(max(1, min(position, total))) of \(total)"
    }

    /// The request a Stop submits, for the entries now awaiting transcription. The just-stopped
    /// recording is named — it is the one the user is thinking about — and counted in the total.
    public static func request(
        naming current: QueuedCapture, awaiting: [QueuedCapture]
    ) -> TranscriptionTaskRequest {
        let total = max(1, awaiting.count)
        return TranscriptionTaskRequest(
            title: title(for: current),
            subtitle: subtitle(position: 1, of: total),
            totalUnitCount: Int64(total) * unitsPerRecording
        )
    }

    /// Completed units: every recording finished counts in full, the current one by its fraction.
    public static func completedUnits(finished: Int, currentFraction: Double) -> Int64 {
        Int64(finished) * unitsPerRecording
            + Int64((min(max(currentFraction, 0), 1) * Double(unitsPerRecording)).rounded(.down))
    }
}

/// Where a run is, reported as it goes. Carries what the system UI and the app's own pill need.
public struct TranscriptionRunStatus: Equatable, Sendable {
    public let clientId: UUID
    public let title: String
    /// 1-based position of the recording being transcribed in this run.
    public let position: Int
    /// Every recording this run has seen so far, finished or not. Only ever grows.
    public let total: Int
    /// 0...1 within the current recording.
    public let fraction: Double

    public init(clientId: UUID, title: String, position: Int, total: Int, fraction: Double) {
        self.clientId = clientId
        self.title = title
        self.position = position
        self.total = total
        self.fraction = fraction
    }

    public var subtitle: String { TranscriptionTaskPresentation.subtitle(position: position, of: total) }
    public var totalUnitCount: Int64 { Int64(total) * TranscriptionTaskPresentation.unitsPerRecording }
    public var completedUnitCount: Int64 {
        TranscriptionTaskPresentation.completedUnits(finished: position - 1, currentFraction: fraction)
    }
}

// MARK: - When to resume without a tap

/// Which recordings are picked up again automatically — at launch, on returning to the app, in a
/// background processing window — rather than waiting for "Finish transcribing".
///
/// ### Why this exists, given the spec says not to
///
/// The spec rules out automatic resume because of the phone that started all this: no speech
/// model, so every automatic attempt was a 600 MB download timing out, on every launch, for ever.
/// That reason is kept, and enforced: **nothing resumes automatically unless the model is already
/// on this phone**, so an automatic resume can never start a download.
///
/// With that gate, the only cost left is compute the user already asked for by pressing Stop —
/// and the alternative is a lecture paused by iOS sitting untranscribed until someone notices.
///
/// ### Which reasons qualify
///
/// - `nil` — never attempted, or the app was killed mid-pass. Nobody chose this.
/// - `.interrupted` — iOS took the time back, or a recording pre-empted it. Nobody chose this.
///
/// Everything else waits for a person, on purpose. `.transcriptionFailed` is what the user gets by
/// tapping Stop in the system UI, and resuming it behind their back would overrule that tap; it is
/// also what an engine that threw gets, and re-running a failure on a timer is the battery-burning
/// loop `markTranscriptionFailed` exists to prevent. The model, decode and missing-audio failures
/// cannot be fixed by trying again.
public enum TranscriptionResumePolicy {

    public static func resumesAutomatically(_ item: QueuedCapture) -> Bool {
        guard item.needsTranscription else { return false }
        switch item.transcriptionFailure {
        case nil, .interrupted?: return true
        case .transcriptionFailed?, .speechModelUnavailable?, .audioUnreadable?, .audioMissing?:
            return false
        }
    }

    /// The entries an automatic resume should work through, oldest first.
    public static func automatic(
        _ items: [QueuedCapture], isSpeechModelReady: Bool
    ) -> [QueuedCapture] {
        guard isSpeechModelReady else { return [] }
        return items.filter(resumesAutomatically).sorted(by: CaptureFinisher.runOrder)
    }
}

// MARK: - When background time has run out

/// Whether the app may begin something that takes a `beginBackgroundTask` assertion right now.
///
/// iOS warns an app that its background time is ending by calling every task's expiration handler,
/// once, with about five seconds left. **A task begun after that is never told to end** — its
/// handler is not called — so its assertion is still held when the grace period closes and the
/// system terminates the app. That is what the note-queue nudge did after a pass paused by that
/// same expiry: the pass stopped correctly, then the run's tidy-up began a new task, and the app
/// was killed five seconds later instead of being suspended.
///
/// The remaining time is the test, not a remembered "it expired" flag, because the budget comes
/// back whenever iOS wakes the app again (an intent, a background task, the foreground) and a flag
/// would have to learn about each of those.
public enum BackgroundTimePolicy {

    /// Above the ~5 seconds at which iOS fires the expiration handlers, with a margin. Anything
    /// begun with less is begun too late to be ended properly, and too late to be useful.
    public static let minimumSecondsToBegin: Double = 8

    /// - Parameters:
    ///   - isInBackground: the app is not on screen (`UIApplication.State.background`).
    ///   - secondsRemaining: `UIApplication.backgroundTimeRemaining`.
    public static func mayBeginWork(isInBackground: Bool, secondsRemaining: Double) -> Bool {
        !isInBackground || secondsRemaining >= minimumSecondsToBegin
    }
}

// MARK: - The Live Activity after Stop

/// What the recording's Live Activity says once the recording has stopped.
///
/// Design: "State words only: 'Saved · Transcribing on this iPhone' → 'Writing notes' → 'Notes
/// ready'. Private mode says 'Your recording' instead of the name. No progress bar." The two states
/// the design does not name — waiting for a network, and a pass that will not finish by itself —
/// are added in the same voice, because the alternative is a Lock Screen that says "Transcribing"
/// over a lecture that is not being transcribed.
public enum AfterStopPhase: String, Codable, Equatable, Sendable, CaseIterable {
    case transcribing
    /// Transcribed; the upload waits for a connection (or its backoff).
    case waitingToUpload
    case writingNotes
    case notesReady
    /// Paused by iOS or by a newer recording; carries on by itself.
    case paused
    /// Stopped from the system UI, or the pass failed: needs "Finish transcribing".
    case didNotFinish
    /// Cannot start until the speech model is on this phone.
    case needsSpeechModel

    /// The Lock Screen is Private, so the name line is always this. (The setting that would show
    /// the lecture's name does not exist yet; when it does, it changes this line only.)
    public static let privateTitle = "Your recording"

    public var words: String {
        switch self {
        case .transcribing: return "Saved · Transcribing on this iPhone"
        case .waitingToUpload: return "Saved · Waiting to upload"
        case .writingNotes: return "Writing notes"
        case .notesReady: return "Notes ready"
        case .paused: return "Saved · Transcribing paused"
        case .didNotFinish: return "Saved · Transcribing did not finish"
        case .needsSpeechModel: return "Saved · Needs the speech model"
        }
    }

    /// Whether nothing more will happen without the user, so the activity can be let go.
    public var isSettled: Bool {
        switch self {
        case .notesReady, .didNotFinish, .needsSpeechModel: return true
        case .transcribing, .waitingToUpload, .writingNotes, .paused: return false
        }
    }

    /// The phase for one recording, from the outbox and what this process is doing.
    ///
    /// - Parameters:
    ///   - entry: the recording's outbox entry, or nil once it has left the outbox — which only a
    ///     successful sync does.
    ///   - isTranscribing: a pass over it, or a run that will reach it, is in progress.
    ///   - notesSettled: the note queue has been seen empty since the upload. Nil when not known.
    public static func of(
        entry: QueuedCapture?, isTranscribing: Bool, notesSettled: Bool?
    ) -> AfterStopPhase {
        guard let entry else { return notesSettled == true ? .notesReady : .writingNotes }
        if entry.needsTranscription {
            if isTranscribing { return .transcribing }
            switch entry.transcriptionFailure {
            case nil: return .transcribing
            case .interrupted?: return .paused
            case .speechModelUnavailable?: return .needsSpeechModel
            case .transcriptionFailed?, .audioUnreadable?, .audioMissing?: return .didNotFinish
            }
        }
        // Transcribed, still in the outbox: the server has not got it.
        return entry.hasReachedServer ? .writingNotes : .waitingToUpload
    }
}
