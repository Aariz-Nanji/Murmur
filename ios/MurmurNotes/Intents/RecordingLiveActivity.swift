import ActivityKit
import Foundation
import MurmurKit
import Observation

/// Keeps one Lock Screen / Dynamic Island Live Activity in step with the recorder.
///
/// It follows the recorder rather than the buttons, so a recording started from the app's own
/// Record button gets the same Live Activity as one started by the Action Button, and a recording
/// that ends any way at all — Stop, Discard, an intent — takes it down.
///
/// Two callers:
/// - observation of `AudioRecorderService.session`, for everything the UI does;
/// - `RecordingRemote`, synchronously, right after an intent starts the recorder. iOS 18's
///   `AudioRecordingIntent` requires a Live Activity to be started *during* the intent, and an
///   observation callback lands a run-loop turn later — too late to count.
///
/// Updated only when the status changes (recording ↔ paused ↔ interrupted). The timer is drawn by
/// the system from a start date, so it needs no updates while it runs.
@MainActor
final class RecordingLiveActivity {

    private weak var recorder: AudioRecorderService?
    private var activity: Activity<RecordingActivityAttributes>?
    private var lastStatus: RecordingActivityAttributes.ContentState.Status?

    func follow(_ recorder: AudioRecorderService) {
        guard self.recorder !== recorder else { return }
        self.recorder = recorder
        endLeftovers()
        observe()
        sync()
    }

    /// Bring the Live Activity in line with the recorder, now.
    func sync() {
        guard let recorder, let session = recorder.session, session.isLive else {
            end()
            return
        }
        let state = Self.content(for: session)
        if activity == nil {
            start(state)
        } else if state.status != lastStatus {
            lastStatus = state.status
            let content = ActivityContent(state: state, staleDate: nil)
            if let id = activity?.id {
                Task.detached { await Self.update(id: id, to: content) }
            }
        }
    }

    /// Put the Live Activity up at 0:00, ahead of the recorder starting. See
    /// `RecordingRemote.beginRecording` for why it must come first.
    func prepareForStart() {
        guard activity == nil else { return }
        start(.init(status: .recording, elapsedSeconds: 0, capturedAt: Date()))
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
        // Switched off in Settings › Murmur › Live Activities, or by the system. Recording goes on
        // regardless; on iOS 18 the system may hold the intent's background recording to this,
        // which is documented in the Action Button report rather than worked around.
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            activity = try Activity.request(
                attributes: RecordingActivityAttributes(),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            lastStatus = state.status
        } catch {
            // Most often: the app is in the background and this was not an intent start. The
            // observation will try again on the next state change; nothing else depends on it.
            activity = nil
        }
    }

    private func end() {
        lastStatus = nil
        guard let id = activity?.id else { return }
        activity = nil
        Task.detached { await Self.end(where: { $0 == id }) }
    }

    /// A Live Activity left over from a process that died mid-lecture. The recording itself is
    /// adopted from disk by `CaptureCoordinator`; the activity just needs taking down.
    private func endLeftovers() {
        guard recorder?.isCapturing != true else { return }
        Task.detached { await Self.end(where: { _ in true }) }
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
            capturedAt: Date()
        )
    }
}
