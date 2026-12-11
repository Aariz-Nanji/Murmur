import ActivityKit
import Foundation
import MurmurKit
import Observation
import os
import UIKit

/// Keeps one Lock Screen / Dynamic Island Live Activity in step with the recorder.
///
/// It follows the recorder rather than the buttons, so a recording started from the app's own
/// Record button gets the same Live Activity as one started by the Action Button, and a recording
/// that ends any way at all — Stop, Discard, an intent — takes it down.
///
/// Two callers:
/// - observation of `AudioRecorderService.session`, for everything the UI does;
/// - `RecordingRemote`, synchronously, inside an intent's `perform()`. That is the only moment a
///   background app is allowed to *request* a Live Activity: the intents are `LiveActivityIntent`s,
///   and the system grants the request only while one is performing. An observation callback
///   lands a run-loop turn later — too late to count, and refused with "Requester is not
///   foreground".
///
/// Updated only when the status or the mark count changes. The timer is drawn by the system from
/// a start date, so it needs no updates while it runs.
@MainActor
final class RecordingLiveActivity {

    private static let log = Logger(subsystem: "com.aariznanji.murmurnotes", category: "LiveActivity")

    private weak var recorder: AudioRecorderService?
    private var activity: Activity<RecordingActivityAttributes>?
    private var lastState: RecordingActivityAttributes.ContentState?

    /// Ids of activities left by a process that died mid-recording, found at launch.
    ///
    /// Read once, synchronously, *before* this process can request an activity of its own — so a
    /// new activity can never be mistaken for a leftover. (The first version of this class ended
    /// leftovers from a detached task that matched every activity; it raced the intent's own
    /// request and could take down the activity it had just put up, which on iOS 18 lets the
    /// system stop the recording.)
    private(set) var leftoverIds: [String] = []

    /// Whether a recording from a dead process is still showing on the Lock Screen.
    var hasLeftover: Bool { !leftoverIds.isEmpty }

    /// The recording this activity is following after Stop, if it is in that phase.
    ///
    /// **One activity for the whole lecture, Record to Notes ready.** Stop does not end it; it turns
    /// it into the after-Stop card ("Your recording · Saved · Transcribing on this iPhone"). That is
    /// also the only way it can exist at all: a backgrounded app cannot *request* a Live Activity
    /// outside an intent, but it can update one it already has.
    private(set) var afterStopClientId: UUID?
    private var afterStopPhase: AfterStopPhase?
    /// Whether the note queue has been seen empty since this recording reached the server.
    private var notesSettled: Bool?

    func follow(_ recorder: AudioRecorderService) {
        guard self.recorder !== recorder else { return }
        self.recorder = recorder
        if !recorder.isCapturing {
            let all = Activity<RecordingActivityAttributes>.activities
            // An after-Stop card left by a dead process is not a recording: counting it as one
            // would make the next Stop "recover" a recording that was already saved. It is taken down;
            // the recording it described is in the outbox and resumes from its checkpoint.
            let afterStop = Set(all.filter { $0.content.state.status == .afterStop }.map(\.id))
            if !afterStop.isEmpty {
                Task.detached { await Self.end(where: { afterStop.contains($0) }) }
            }
            leftoverIds = all.map(\.id).filter { !afterStop.contains($0) }
            if hasLeftover {
                Self.log.notice("found \(self.leftoverIds.count, privacy: .public) Live Activity left by a previous process")
            }
        }
        observe()
        sync()
        observeBecomingActive()
    }

    private var activeObserver: (any NSObjectProtocol)?

    /// Opening Murmur also settles a leftover: the library adopts the dead process's audio from
    /// disk on its refresh, so the Lock Screen should stop claiming a recording. Only on becoming
    /// active — a background launch by an explicit Stop Recording must still see the leftover,
    /// because that command means "save it".
    private func observeBecomingActive() {
        guard activeObserver == nil else { return }
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.recorder?.isCapturing != true, self.hasLeftover else { return }
                Self.log.notice("app opened with a leftover Live Activity; taking it down")
                self.endLeftovers()
            }
        }
    }

    /// Bring the Live Activity in line with the recorder, now.
    func sync() {
        guard let recorder, let session = recorder.session, session.isLive else {
            // Stopped (not discarded) with an activity up: follow the recording instead of ending.
            if let session = recorder?.session, session.state == .finished, activity != nil {
                if afterStopClientId != session.clientId { enterAfterStop(session.clientId) }
                return
            }
            // A discard, or nothing to follow: down it comes, after-Stop card or not.
            if recorder?.session?.state == .discarded || afterStopClientId == nil {
                afterStopClientId = nil
                afterStopPhase = nil
                end()
            }
            return
        }
        // A new recording takes the activity back from an after-Stop card.
        afterStopClientId = nil
        afterStopPhase = nil
        let state = Self.content(for: session)
        if activity == nil {
            start(state)
        } else if state.status != lastState?.status || state.marks != lastState?.marks {
            lastState = state
            let content = ActivityContent(state: state, staleDate: nil)
            if let id = activity?.id {
                Task.detached { await Self.update(id: id, to: content) }
            }
        }
    }

    /// Put the Live Activity up at 0:00, ahead of the recorder starting. Called from inside an
    /// intent's `perform()`; see `RecordingRemote.beginRecording` for why it must come first.
    @discardableResult
    func prepareForStart() -> Bool {
        guard activity == nil else { return true }
        start(.init(status: .recording, elapsedSeconds: 0, capturedAt: Date(), marks: 0))
        return activity != nil
    }

    /// Take down whatever a dead process left on the Lock Screen. Only the ids collected at
    /// launch, never "every activity", so this cannot end one this process just started.
    func endLeftovers() {
        let ids = Set(leftoverIds)
        leftoverIds = []
        guard !ids.isEmpty else { return }
        Task.detached { await Self.end(where: { ids.contains($0) }) }
    }

    // MARK: - After Stop

    private func enterAfterStop(_ clientId: UUID) {
        afterStopClientId = clientId
        afterStopPhase = nil
        notesSettled = nil
        show(.transcribing)
    }

    /// The note queue reported in. Only `queueEmpty` with nothing outstanding means this
    /// recording's notes exist; anything else leaves the card on "Writing notes".
    func noteQueueSettled(_ settled: Bool) {
        guard afterStopClientId != nil, afterStopPhase == .writingNotes else { return }
        notesSettled = settled
    }

    /// Show what has become of the stopped recording, from the outbox and whether a pass is going.
    func showAfterStop(entry: QueuedCapture?, isTranscribing: Bool) {
        guard afterStopClientId != nil else { return }
        show(AfterStopPhase.of(entry: entry, isTranscribing: isTranscribing, notesSettled: notesSettled))
    }

    private func show(_ phase: AfterStopPhase) {
        guard phase != afterStopPhase, let id = activity?.id else { return }
        afterStopPhase = phase
        let state = RecordingActivityAttributes.ContentState(
            status: .afterStop,
            elapsedSeconds: lastState?.elapsedSeconds ?? 0,
            capturedAt: Date(),
            marks: lastState?.marks,
            headline: AfterStopPhase.privateTitle,
            detail: phase.words
        )
        lastState = state
        let content = ActivityContent(state: state, staleDate: nil)
        Self.log.info("after Stop: \(phase.rawValue, privacy: .public)")
        if phase == .notesReady {
            // Done. Left on the Lock Screen for a while so it is seen, then gone by itself.
            activity = nil
            afterStopClientId = nil
            Task.detached {
                await Self.end(id: id, with: content, dismissal: .after(Date().addingTimeInterval(30 * 60)))
            }
        } else {
            Task.detached { await Self.update(id: id, to: content) }
        }
    }

    // MARK: -

    private func observe() {
        guard let recorder else { return }
        withObservationTracking {
            _ = recorder.session
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.sync()
                self?.observe()
            }
        }
    }

    private func start(_ state: RecordingActivityAttributes.ContentState) {
        // A new recording replaces whatever a dead process left up; its audio is adopted from
        // disk by `CaptureCoordinator` either way.
        endLeftovers()
        // Switched off in Settings › Murmur › Live Activities, or by the system. Recording goes on
        // regardless — in the foreground nothing depends on it; on iOS 18 a background
        // `AudioRecordingIntent` start may be held to it, and the Action Button report says so.
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            Self.log.notice("Live Activities are switched off; recording without one")
            return
        }
        do {
            activity = try Activity.request(
                attributes: RecordingActivityAttributes(),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            lastState = state
            Self.log.info("Live Activity started")
        } catch {
            // Outside an intent with the app in the background this is "not foreground". The
            // observation tries again on the next state change; nothing else depends on it.
            activity = nil
            Self.log.error("Live Activity request refused: \(String(describing: error), privacy: .public)")
        }
    }

    private func end() {
        lastState = nil
        guard let id = activity?.id else { return }
        activity = nil
        Task.detached { await Self.end(where: { $0 == id }) }
    }

    // `Activity` is not `Sendable`, so it is never carried across an `await` from the main actor;
    // these look it up by id where they run instead.

    private nonisolated static func update(
        id: String, to content: ActivityContent<RecordingActivityAttributes.ContentState>
    ) async {
        for activity in Activity<RecordingActivityAttributes>.activities where activity.id == id {
            await activity.update(content)
        }
    }

    private nonisolated static func end(
        id: String,
        with content: ActivityContent<RecordingActivityAttributes.ContentState>,
        dismissal: ActivityUIDismissalPolicy
    ) async {
        for activity in Activity<RecordingActivityAttributes>.activities where activity.id == id {
            await activity.end(content, dismissalPolicy: dismissal)
        }
    }

    private nonisolated static func end(where matches: @Sendable (String) -> Bool) async {
        for activity in Activity<RecordingActivityAttributes>.activities where matches(activity.id) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private static func content(for session: RecordingSession) -> RecordingActivityAttributes.ContentState {
        let status: RecordingActivityAttributes.ContentState.Status
        switch session.state {
        case .paused: status = .paused
        case .interrupted: status = .interrupted
        default: status = .recording
        }
        return .init(
            status: status,
            elapsedSeconds: session.elapsed(at: ProcessInfo.processInfo.systemUptime),
            capturedAt: Date(),
            marks: session.bookmarks.count
        )
    }
}
