import Foundation
import MurmurKit
import UIKit

/// The app's one way of asking the server to get on with generating notes.
///
/// `NoteJobDriver` owns the loop and the bounds; this owns the two things that are specifically
/// an iPhone's problem:
///
///  * **Backgrounding.** The loop can legitimately run for minutes, and the user will lock the
///    phone or switch apps in the middle of it. A background task assertion buys the in-flight
///    request time to land instead of being cut off mid-connection, and its expiration handler
///    cancels the loop so it stops cleanly between calls. Nothing is lost either way — the job is
///    durable server-side and the next refresh resumes it — but a cancelled loop beats a stalled
///    one holding an assertion the system will kill the app for.
///  * **Fire and forget.** Every call site is a UI action, and none of them want to wait. Nothing
///    here is awaited, nothing here throws, and nothing here can put an error on screen.
@MainActor
final class NoteQueueNudger {

    static let shared = NoteQueueNudger()

    private var task: Task<Void, Never>?
    private var assertion: UIBackgroundTaskIdentifier = .invalid

    private init() {}

    /// Start pushing the note queue, unless a push is already running.
    ///
    /// The guard is not just an optimisation. `NoteJobDriver` already folds a concurrent nudge
    /// into the running one, so a second call would be a no-op anyway — but it would still take
    /// out a background assertion that nothing ever ends.
    func nudge() {
        guard task == nil, let key = DeviceEnrolment.deviceKey else { return }
        let client = MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)

        assertion = UIApplication.shared.beginBackgroundTask(withName: "murmur.note-queue") { [weak self] in
            // UIKit calls this on the main thread when the system's grace period runs out, so the
            // isolation is real rather than assumed — but the closure is not typed as isolated,
            // which is exactly what `assumeIsolated` is for.
            MainActor.assumeIsolated { self?.task?.cancel() }
        }

        task = Task {
            await NoteJobDriver.shared.nudge(using: client)
            finish()
        }
    }

    private func finish() {
        task = nil
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }
}
