import Foundation
import MurmurKit
import Observation
import UIKit

/// The one place the app remembers that the note queue is blocked on something a person has to
/// fix, so the screens can say so.
///
/// Deliberately almost empty. Every rule about what to show and — the harder half — when to stop
/// showing it lives in `NoteQueueHealth` in MurmurKit, because the iOS app target is in neither
/// Swift test runner and a decision made here could not be covered at all. What is left is the
/// `@Observable` box: a reference SwiftUI can track, holding a value type that was tested
/// elsewhere.
@MainActor
@Observable
final class NoteQueueStatus {

    static let shared = NoteQueueStatus()

    private(set) var health = NoteQueueHealth()

    /// What to tell the user, or nil when there is nothing they can act on.
    var alert: NoteQueueAlert? { health.alert }

    private init() {}

    func record(_ nudge: NoteQueueNudge) {
        health.record(nudge)
        // The Lock Screen's after-Stop card moves from "Writing notes" to "Notes ready" on this.
        RecordingRemote.shared.noteQueueReported(nudge)
    }
}

/// The app's one way of asking the server to get on with generating notes.
///
/// `NoteJobDriver` owns the loop and the bounds; this owns the two things that are specifically
/// an iPhone's problem:
///
///  * **Backgrounding.** The loop can legitimately run for minutes, and the user will lock the
///    phone or switch apps in the middle of it. A background task assertion buys the in-flight
///    request time to land instead of being cut off mid-connection, and its expiration handler
///    cancels the loop so it stops cleanly between calls. Nothing is lost either way — the job is
///    durable server-side and the next refresh resumes it.
///  * **Fire and forget.** Every call site is a UI action, and none of them want to wait. Nothing
///    here is awaited, nothing here throws, and nothing here can put an error on screen.
///
/// That second rule is unchanged, and it is worth being precise about what it now means. The
/// result of a nudge used to be discarded outright, which meant a deployment that answered
/// `503 not_configured` to every request for a whole session produced exactly nothing on screen —
/// a capture stuck on "Notes pending" and no way to find out why short of reading server logs.
/// The result is now handed to `NoteQueueStatus`, which is *state a screen may render*, not an
/// error thrown at a caller. Nothing here presents anything, and a transient failure still leaves
/// no trace at all; see `NoteQueueHealth`.
@MainActor
final class NoteQueueNudger {

    static let shared = NoteQueueNudger()

    private var task: Task<Void, Never>?
    private var assertion: UIBackgroundTaskIdentifier = .invalid

    private init() {}

    /// Start pushing the note queue, or — if a push is already running — make sure it takes one
    /// more look before it stops.
    ///
    /// The second half matters more than it looks. A running loop has already decided what the
    /// queue contained, so a caller arriving afterwards has news it does not: `finishRecording`
    /// nudges from `CaptureCoordinator.finish` and then again from `load()`, and `regenerate()`
    /// queues a premium job under a loop that may be one answer away from stopping. Silently
    /// dropping those leaves a job nobody ever pushes.
    func nudge() {
        guard let key = DeviceEnrolment.deviceKey else { return }

        guard task == nil else {
            // A single actor hop, so no assertion is warranted — and taking one here would be a
            // second assertion nothing ever ends.
            Task { await NoteJobDriver.shared.requestRerun() }
            return
        }
        // Not from the background once its time has run out. A pass paused by that expiry ends by
        // nudging, and an assertion taken then is never told to expire: iOS terminated the app
        // for it five seconds later. Nothing is lost by waiting; the next refresh nudges.
        guard BackgroundTranscription.shared.mayBeginBackgroundWork else { return }
        let client = MurmurAPIClient(baseURL: DeviceEnrolment.baseURL, deviceKey: key)

        assertion = UIApplication.shared.beginBackgroundTask(withName: "murmur.note-queue") { [weak self] in
            // UIKit calls this on the main thread when the system's grace period runs out, so the
            // isolation is real rather than assumed — but the closure is not typed as isolated,
            // which is exactly what `assumeIsolated` is for.
            //
            // The assertion is ended *here*, not left to the loop's own exit. Apple's contract is
            // that the handler ends it, and the app is terminated if it does not — within seconds.
            // Waiting for cancellation to travel through URLSession, into an `APIError`, out of
            // the driver and back to `finish()` makes a watchdog depend on someone else's latency,
            // and URLSession being usually prompt is not a good enough reason to bet the process
            // on it. Cancelling the loop is still right, it just is not what satisfies the system.
            MainActor.assumeIsolated {
                self?.task?.cancel()
                self?.endAssertion()
            }
        }

        task = Task {
            // The one line of new wiring. `nudge` still never throws, and this still never
            // presents anything — it files the outcome where a screen can read it.
            NoteQueueStatus.shared.record(await NoteJobDriver.shared.nudge(using: client))
            task = nil
            endAssertion()
        }
    }

    /// Idempotent, because the expiration handler and the loop's own exit both call it and either
    /// one can come first.
    private func endAssertion() {
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }
}
