import Foundation
import MurmurKit

/// What the meeting prompt is showing, and what the buttons on it do.
///
/// ### The one thing this must get right
/// **Nothing here may ever start a recording on its own.** `MeetingWatcher` notices a call and
/// calls `offer`; `offer` puts words on the screen and arms a timer, and that is all it does.
/// The only path to `onStartRecording` is `perform(.record)` or `perform(.recordAnyway)`, both of
/// which exist solely to be called from a click. The timeout dismisses; it never records. A
/// recording that begins during something private is the failure this whole sub-project is
/// arranged to prevent, so every one of those paths has a test of its own.
///
/// ### Why this is not in the view
/// The decisions worth testing — does a timeout record, can a stale timer dismiss a live
/// warning, is there room on disk for a lecture — are all decisions, not pixels. Keeping them in
/// a type that imports no AppKit means they can be driven directly under both test runners, and
/// the view is left with nothing but layout.
@MainActor
public final class MeetingPromptController {

    /// A button on the prompt. The label lives here rather than in the view so the wording is
    /// testable alongside everything else the user reads.
    public enum Action: Equatable, Sendable {
        case record
        case recordAnyway
        case notNow
        case never(bundleID: String)
        case stopRecording
        /// Opens Privacy & Security › Screen Recording. Starts nothing.
        case openScreenRecordingSettings
        case dismiss

        public var label: String {
            switch self {
            case .record: return MeetingPromptText.record
            case .recordAnyway: return MeetingPromptText.recordAnyway
            case .notNow: return MeetingPromptText.notNow
            case .never(let bundleID): return MeetingPromptText.neverButton(for: bundleID)
            case .stopRecording: return MeetingPromptText.stopRecording
            case .openScreenRecordingSettings: return PermissionAction.takeMeThere.title
            case .dismiss: return MeetingPromptText.dismiss
            }
        }
    }

    public struct Presentation: Equatable, Sendable {
        /// What the panel is for, so the view can draw an offer (which expires) differently from
        /// a message that has to be read.
        public enum Kind: Equatable, Sendable {
            case offer
            case problem
        }

        public let title: String
        public let body: String
        public let actions: [Action]
        public var kind: Kind = .problem
        /// How long the panel stays up unanswered, for the view's shrinking rule. `nil` means it
        /// does not expire. Filled in by `present`, which is also what arms the timer.
        public var expiresAfter: TimeInterval?

        public init(
            title: String, body: String, actions: [Action], kind: Kind = .problem,
            expiresAfter: TimeInterval? = nil
        ) {
            self.title = title
            self.body = body
            self.actions = actions
            self.kind = kind
            self.expiresAfter = expiresAfter
        }

        /// Everything the user reads, so a test can check the whole panel rather than the title.
        public var allText: [String] { [title, body] + actions.map(\.label) }
    }

    /// `nil` means nothing is on screen.
    public private(set) var presentation: Presentation?

    /// Which app the current offer is about. `nil` unless an offer is showing — the brief's
    /// `AppState.meetingPrompt` mirrors this.
    public private(set) var offeredBundleID: String?

    /// Bumped every time something new is presented, so a timer armed for an earlier prompt can
    /// recognise itself as stale. See `timeoutFired`.
    private(set) var generation = 0

    private var timer: Timer?

    /// When what is on screen closes by itself, or `nil` if it does not. The popover's copy of the
    /// offer counts down to this, the same deadline as the floating panel.
    public private(set) var deadline: Date?

    /// Whether a manual Start would be refused right now: a message that has to be read is up
    /// (see `startManually`). The popover asks so it never draws an enabled Start that does nothing.
    public var blocksManualStart: Bool { presentation != nil && !currentExpires }
    /// Whether what is on screen is allowed to expire at all. A warning about a live recording
    /// is not, and that has to be a property of the message rather than of which timers happen
    /// to be armed.
    private var currentExpires = false
    private let timeout: TimeInterval
    private let diskSpace: @MainActor () -> DiskSpaceGuard

    /// Asked, rather than tracked, so there is one answer to "are we recording?" and it lives
    /// with the recorder.
    public var isRecording: @MainActor () -> Bool = { false }

    /// Called with the app the offer was about, which may be nil for a `Record` click on an
    /// offer whose app this build has no name for.
    ///
    /// **It is an argument rather than something the callee reads back off this object**, and that
    /// is a fix rather than a preference: every path to here calls `dismiss()` first, `dismiss()`
    /// clears `offeredBundleID`, so a caller reaching for it afterwards always found nil and every
    /// class on the Mac was titled "Meeting — …" with `MeetingPromptText.knownNames` dead code.
    /// Passing it forward means the name cannot be cleared out from under the one caller that
    /// needs it.
    public var onStartRecording: (@MainActor (String?) -> Void)?
    public var onStopRecording: (@MainActor () -> Void)?
    public var onSuppress: (@MainActor (String) -> Void)?
    /// "Take me there" on the missing-permission message.
    public var onOpenScreenRecordingSettings: (@MainActor () -> Void)?
    /// The view's hook: called with whatever should now be on screen, `nil` to take it away.
    public var onPresentationChange: (@MainActor (Presentation?) -> Void)?

    /// - Parameters:
    ///   - timeout: 30 seconds. Long enough to notice mid-sentence, short enough that an offer
    ///     nobody answered is not still sitting over the lecture ten minutes later.
    ///   - diskSpace: a closure rather than a value so free space is read at the moment the user
    ///     clicks Record, not at launch.
    public init(
        timeout: TimeInterval = 30,
        diskSpace: @escaping @MainActor () -> DiskSpaceGuard = { .forMeetings() }
    ) {
        self.timeout = timeout
        self.diskSpace = diskSpace
    }

    // MARK: - Being offered a meeting

    /// The watcher noticed a call. Offer to record it — and do nothing else.
    ///
    /// - Returns: whether the offer went on screen. False means something that must be read is
    ///   already there; the watcher keeps the offer for its next tick rather than spending it.
    @discardableResult
    public func offer(bundleID: String) -> Bool {
        // Already recording this class: a second offer would be noise, and its "Record" button
        // would be a second `start` on a recorder that is already running.
        guard !isRecording() else { return false }

        // **Never over the top of something that does not expire.** A message with no timeout is
        // one of exactly two things: a warning about a recording that is failing right now, or the
        // explanation of why the last attempt did not start — a missing Screen Recording
        // permission, most often. Both are things the user has to read and act on, and the watcher
        // polls every five seconds, so without this guard the only explanation they are ever given
        // is replaced by a fresh "Record it?" before they can finish reading it. The offer is not
        // lost: the watcher re-offers on its next tick after the message is dismissed.
        guard presentation == nil || currentExpires else { return false }

        offeredBundleID = bundleID
        present(
            Presentation(
                title: MeetingPromptText.title(for: bundleID),
                body: MeetingPromptText.body,
                actions: [.record, .notNow, .never(bundleID: bundleID)],
                kind: .offer
            ),
            expiresAfter: timeout
        )
        return true
    }

    /// A recording is underway and its writes are failing. Say so now, while there is still a
    /// lecture to save.
    public func showWriteFailure(_ detail: String) {
        present(
            Presentation(
                title: MeetingPromptText.writeFailureTitle,
                body: MeetingPromptText.writeFailureBody(detail),
                actions: [.stopRecording, .dismiss]
            ),
            // No timeout. An offer that expires costs one dismissal; a warning that expires costs
            // the rest of the lecture, and the user is looking at the class, not at the corner of
            // the screen.
            expiresAfter: nil
        )
    }

    /// Something went wrong starting or finishing a recording — no system audio permission, a
    /// device that would not open. Silence here is what leaves a user believing they pressed
    /// Record and got a lecture.
    public func showProblem(title: String, detail: String) {
        present(
            Presentation(title: title, body: detail, actions: [.dismiss]),
            expiresAfter: nil
        )
    }

    /// Recording a class needs Screen Recording and this Mac has not granted it.
    ///
    /// Its own method rather than `showProblem`, because it is the one problem with somewhere to
    /// send the user: "Take me there" opens the exact pane. The panel stays up afterwards, since
    /// its last sentence is the instruction to quit and reopen Murmur.
    public func showScreenRecordingNeeded() {
        present(
            Presentation(
                title: MeetingPromptText.noScreenRecordingTitle,
                body: MeetingPromptText.noScreenRecordingBody,
                actions: [.openScreenRecordingSettings, .dismiss]
            ),
            expiresAfter: nil
        )
    }

    // MARK: - The manual start

    /// The popover's "Start recording" (user decision: the detector misses some calls).
    ///
    /// **A click, like the offer's Record, and through the same door**: the disk check, then
    /// `onStartRecording`. Nothing automatic may call this. With an offer on screen it answers
    /// that offer, so the class keeps the app's name; otherwise there is no app to name.
    public func startManually() {
        guard !isRecording() else { return }
        // Something that must be read is on screen (a failing recording, a missing permission).
        // A second Start must not sweep it away.
        guard presentation == nil || currentExpires else { return }
        recordIfThereIsRoom()
    }

    // MARK: - The click

    /// A click from a copy of the prompt drawn earlier (the menu-bar popover): answered only if
    /// what is on screen is still the very presentation that copy was drawn from.
    ///
    /// By generation, not by value. A second offer for the same app is an *equal* `Presentation`,
    /// and comparing values let a click meant for the first answer the second.
    public func perform(_ action: Action, ifCurrent drawnGeneration: Int) {
        guard drawnGeneration == generation else {
            murmurLog(.debug, Log.ui, "ui", "ignored a click on a prompt that has since been replaced")
            return
        }
        perform(action)
    }

    /// Another full timeout for the offer on screen, for someone answering it from the keyboard or
    /// with VoiceOver. A message that does not expire is left alone.
    ///
    /// Re-presents, so the floating panel's countdown restarts too and the timer armed for the old
    /// deadline recognises itself as stale by its generation.
    public func extendDeadline() {
        guard currentExpires, let presentation else { return }
        present(presentation, expiresAfter: timeout)
    }

    public func perform(_ action: Action) {
        // A click with nothing on screen is a stale panel or a double press. It must not be able
        // to start recording whatever is happening now.
        guard presentation != nil else { return }

        switch action {
        case .record:
            recordIfThereIsRoom()
        case .recordAnyway:
            // Read before `dismiss`, which clears it.
            let app = offeredBundleID
            dismiss()
            onStartRecording?(app)
        case .notNow:
            dismiss()
        case .never(let bundleID):
            dismiss()
            onSuppress?(bundleID)
        case .stopRecording:
            dismiss()
            onStopRecording?()
        case .openScreenRecordingSettings:
            onOpenScreenRecordingSettings?()
        case .dismiss:
            dismiss()
        }
    }

    public func dismiss() {
        timer?.invalidate()
        timer = nil
        currentExpires = false
        deadline = nil
        offeredBundleID = nil
        guard presentation != nil else { return }
        presentation = nil
        onPresentationChange?(nil)
    }

    // MARK: - Disk

    /// A class is about 90 minutes, and at 64 kB/s that is roughly 346 MB. Checking against the
    /// whole lecture rather than against "some room" is the difference between finding out now
    /// and finding out at minute 13.
    static let lectureSeconds = 5400

    /// Below this there is nothing worth overriding for — a recording that dies in the first few
    /// minutes is not a lecture.
    static let worthStartingSeconds = 300

    private func recordIfThereIsRoom() {
        let guardian = diskSpace()
        // Read before `dismiss`, which clears it. The "not enough room" branch below keeps the
        // panel up and so keeps `offeredBundleID` with it, which is what lets a later
        // `.recordAnyway` still name the app.
        let app = offeredBundleID
        guard !guardian.canRecord(forSeconds: Self.lectureSeconds) else {
            dismiss()
            onStartRecording?(app)
            return
        }

        let minutes = guardian.maximumRecordableSeconds / 60
        murmurLog(.error, Log.audio, "audio",
                  "refused to start a meeting recording: room for about \(minutes) min")
        present(
            Presentation(
                title: MeetingPromptText.noRoomTitle,
                body: MeetingPromptText.noRoomBody(minutes: minutes),
                // Starting anyway is a second deliberate click, offered only when there is enough
                // room for the result to be worth having.
                actions: guardian.maximumRecordableSeconds >= Self.worthStartingSeconds
                    ? [.recordAnyway, .notNow]
                    : [.dismiss]
            ),
            expiresAfter: nil
        )
    }

    // MARK: - Presentation and the timeout

    private func present(_ presentation: Presentation, expiresAfter seconds: TimeInterval?) {
        timer?.invalidate()
        timer = nil
        generation += 1
        var presentation = presentation
        presentation.expiresAfter = seconds
        self.presentation = presentation
        currentExpires = seconds != nil
        deadline = seconds.map { Date().addingTimeInterval($0) }
        onPresentationChange?(presentation)

        guard let seconds else { return }
        let armed = generation
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.timeoutFired(generation: armed) }
        }
    }

    /// The offer expired. Internal so tests can drive it without waiting half a minute.
    ///
    /// The generation check is what stops a timer that has already been through `invalidate` —
    /// or one whose `Task` hop was already in flight when the user clicked — from dismissing
    /// whatever is on screen by then. Invalidation alone cannot promise that: the hop off the
    /// timer's callback and onto the main actor is a window in which the user can answer.
    func timeoutFired(generation firedGeneration: Int) {
        guard firedGeneration == generation, currentExpires, presentation != nil else { return }
        murmurLog(.debug, Log.ui, "ui", "meeting offer expired without an answer")
        // Dismiss, and only dismiss. This is the path where the user was never at the keyboard.
        dismiss()
    }
}

extension DiskSpaceGuard {

    /// 16 kHz mono **float32** — 4 bytes a sample, 64,000 a second.
    ///
    /// Twice `lpcmBytesPerSecond`, which describes the iPhone's 16-bit recordings. The Mac writes
    /// `AVLinearPCMBitDepthKey: 32` with `AVLinearPCMIsFloatKey: true` (see
    /// `MeetingAudioFile.Writer`), so a 90-minute class is ~346 MB, not the ~173 MB the 16-bit
    /// number would predict. Using the smaller figure here would have this guard promising room
    /// for a whole lecture with only half of one available — a wrong number the user acts on,
    /// which is worse than no number at all.
    public static let meetingBytesPerSecond: Int64 = 64_000

    /// The guard for meeting recordings, reading the volume the recordings actually land on.
    public static func forMeetings() -> DiskSpaceGuard {
        DiskSpaceGuard(
            directory: MeetingAudioFile.directory(),
            bytesPerSecond: meetingBytesPerSecond
        )
    }
}
