import Foundation

// What the Mac's menu-bar popover shows, decided without AppKit or SwiftUI so both test runners
// reach it. The view (`MenuBarView`) reads `AppState`, builds a `PopoverInputs` and draws whatever
// `PopoverContent.of` returns; no decision about *which* state is on screen lives in the view.

/// The speech model as far as the popover cares. The Mac's `ModelManager.State` has more cases
/// (loading, warming up); the view folds them into these.
public enum PopoverSpeechModel: Equatable, Sendable {
    case ready
    /// Downloading, loading or warming up, with the phase in words. Never a percentage.
    case preparing(String)
    /// Never loaded and nothing under way.
    case missing
    case failed(String)
}

public struct PopoverInputs: Equatable, Sendable {
    public var isRecordingMeeting: Bool
    /// Set while a running recording is failing to reach the disk.
    public var recordingWriteFailure: String?
    public var isDictating: Bool
    public var isConnected: Bool
    public var speechModel: PopoverSpeechModel
    /// Classes this Mac still holds.
    public var waiting: [QueuedCapture]
    /// "Finish transcribing" is running now.
    public var isFinishingTranscription: Bool

    public init(
        isRecordingMeeting: Bool, recordingWriteFailure: String?, isDictating: Bool,
        isConnected: Bool, speechModel: PopoverSpeechModel, waiting: [QueuedCapture],
        isFinishingTranscription: Bool
    ) {
        self.isRecordingMeeting = isRecordingMeeting
        self.recordingWriteFailure = recordingWriteFailure
        self.isDictating = isDictating
        self.isConnected = isConnected
        self.speechModel = speechModel
        self.waiting = waiting
        self.isFinishingTranscription = isFinishingTranscription
    }
}

/// The badge beside "Murmur" in the popover's header. Words first; the mark repeats them.
public struct PopoverBadge: Equatable, Sendable {
    public enum Mark: Equatable, Sendable {
        case none
        /// The one red in Murmur, beside the word "Recording".
        case recordingDot
        /// An 8pt swatch in the colour of what is being written up.
        case swatch
        /// The board's "Ready": an 8pt teal dot. A pastel, so not a new hue.
        case readyDot
        /// D has no amber: a Mac-level "needs you" is a hollow white ring.
        case hollowRing
    }

    public let text: String
    public let mark: Mark

    public init(text: String, mark: Mark) {
        self.text = text
        self.mark = mark
    }
}

/// One class in "Writing up N".
public struct PopoverClass: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let title: String
    public let strip: StageStrip

    public init(id: UUID, title: String, strip: StageStrip) {
        self.id = id
        self.title = title
        self.strip = strip
    }
}

public enum PopoverContent: Equatable, Sendable {
    case recording(writeFailure: String?)
    case writingUp([PopoverClass])
    case notConnected
    case speechModelMissing(reason: String?)
    case gettingSpeechModel(detail: String)
    case idle

    /// Most urgent first. A recording outranks everything: it is the one state that is costing
    /// the user something while they look away.
    public static func of(_ inputs: PopoverInputs) -> PopoverContent {
        if inputs.isRecordingMeeting {
            return .recording(writeFailure: inputs.recordingWriteFailure)
        }
        if !inputs.waiting.isEmpty {
            return .writingUp(inputs.waiting.map { item in
                PopoverClass(
                    id: item.payload.clientId,
                    title: item.payload.title,
                    strip: StageStrip.of(
                        item, on: .mac,
                        transcribingNow: inputs.isFinishingTranscription && item.needsTranscription
                    )
                )
            })
        }
        if !inputs.isConnected { return .notConnected }
        switch inputs.speechModel {
        case .ready: return .idle
        case .preparing(let detail): return .gettingSpeechModel(detail: detail)
        case .missing: return .speechModelMissing(reason: nil)
        case .failed(let reason): return .speechModelMissing(reason: reason)
        }
    }

    public var badge: PopoverBadge {
        switch self {
        case .recording:
            return PopoverBadge(text: "Recording", mark: .recordingDot)
        case .writingUp(let classes):
            return PopoverBadge(text: "Writing up \(classes.count)", mark: .none)
        case .notConnected:
            return PopoverBadge(text: "Not connected", mark: .hollowRing)
        case .speechModelMissing:
            return PopoverBadge(text: "Speech model missing", mark: .hollowRing)
        case .gettingSpeechModel:
            return PopoverBadge(text: "Getting the speech model", mark: .hollowRing)
        case .idle:
            return PopoverBadge(text: "Ready", mark: .readyDot)
        }
    }

    /// Why the manual Start recording cannot be pressed right now, or nil when it can.
    ///
    /// The manual start is a user decision: the detector misses some calls, so a class it never
    /// noticed must still be recordable. It stays available when this Mac is not connected or has
    /// no speech model, because the recording is saved on this Mac either way.
    public static func startRecordingRefusal(_ inputs: PopoverInputs) -> String? {
        if inputs.isRecordingMeeting { return "Murmur is already recording." }
        if inputs.isDictating { return "Finish dictating first." }
        return nil
    }
}

/// The popover's own words. Strings another surface already owns (`WaitingSectionText`, the
/// meeting offer's titles) are used from there, not repeated here.
public enum PopoverText {
    public static let title = "Murmur"

    public static func dictationHint(hotkey: String) -> String { "Hold \(hotkey) to dictate" }
    public static let dictationDetail = "Into any app. Works with no network."

    /// Read before anything records. Says what will happen and what will not.
    public static let offerExplanation =
        "Murmur offers to record when a call starts. It never starts on its own. Missed one? Start it yourself."
    public static let startRecording = "Start recording"
    /// What a recording started here will hear, at the trailing edge of the Start control.
    public static let startRecordingInputs = "Mac audio + mic"
    public static let startRecordingDetail = "For a call or lecture Murmur did not notice."
    public static let needsScreenRecording =
        "Hearing a call needs Screen Recording. macOS asks when you start."
    public static let screenRecordingNeedsRestart =
        "Screen Recording is on. Quit and reopen Murmur to use it."

    public static func recordingSource(appName: String?) -> String {
        appName.map { "\($0) call" } ?? "This Mac"
    }
    public static let recordingInputs = "Mac audio and your mic"
    /// The line under the recording's name: "Started 09:10 · Mac audio and your mic".
    public static func recordingMeta(started: String?) -> String {
        started.map { "\($0) · \(recordingInputs)" } ?? recordingInputs
    }
    public static let durability =
        "Written to disk as it records. If Murmur quits, you lose seconds, not the class."
    public static let stopAndSave = "Stop and save"

    public static func started(
        at date: Date, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return "Started \(formatter.string(from: date))"
    }

    /// Elapsed time: `1:23`, then `1:02:05` past the hour.
    public static func timer(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let (hours, minutes, seconds) = (total / 3600, (total % 3600) / 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    public static let writingUpLead = "Safe on this Mac from the moment you press Stop."

    public static let notConnectedBody =
        "Recordings and dictation work now. Recordings wait safely on this Mac and upload for notes once it's connected."
    public static let connectThisMac = "Connect this Mac…"

    public static let speechModelMissingTitle = "The speech model is not on this Mac"
    public static func speechModelMissingBody(reason: String?) -> String {
        let lead = reason.map { "\($0) " } ?? ""
        return lead + "Dictation and transcription wait for it. Recordings are still saved."
    }
    public static let tryAgain = "Try again"
    public static let gettingSpeechModelBody =
        "Dictation and transcription start once it is here. Recordings are still saved."

    public static let recentHeading = "Recent"
    public static let openLibrary = "Open library"
}

/// One of the two recent lectures on the idle popover.
public struct PopoverRecent: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    /// "Today · 09:05 · 52 min"
    public let meta: String
    /// The folder owns the colour; a lecture with no folder is `.none`, which draws as lilac.
    public let tint: FolderTint

    public init(id: String, title: String, meta: String, tint: FolderTint) {
        self.id = id
        self.title = title
        self.meta = meta
        self.tint = tint
    }

    /// `meta` as the two lines a narrow card draws: when it was ("Today · 09:05"), then how long
    /// ("52 min"). A popover card is about 125pt wide, and the one-line form does not fit there.
    public var metaLines: [String] {
        let separator = " · "
        guard let cut = meta.range(of: separator, options: .backwards) else { return [meta] }
        return [String(meta[..<cut.lowerBound]), String(meta[cut.upperBound...])]
    }

    /// When it was, without the length: the one line the popover card draws.
    public var when: String { metaLines[0] }

    /// The first `limit` lectures whose notes can be read, in the order given (the server's
    /// newest first).
    public static func pick(
        from captures: [CaptureSummary], folders: [Folder], now: Date, limit: Int = 2,
        calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent
    ) -> [PopoverRecent] {
        let tints = Dictionary(folders.map { ($0.id, $0.displayTint) }, uniquingKeysWith: { first, _ in first })
        return HomePaneText.recent(captures.filter(\.hasNotes), limit: limit).map { capture in
            let stamp = CaptureCardText.stamp(
                for: capture.startedAt, now: now, style: .full, calendar: calendar, locale: locale
            )
            return PopoverRecent(
                id: capture.id,
                title: capture.title,
                meta: stamp.capitalized(with: locale) + " · "
                    + CaptureCardText.duration(seconds: capture.durationSeconds),
                tint: capture.folderId.flatMap { tints[$0] } ?? .none
            )
        }
    }
}
