import Foundation

/// The rules behind "Stop export", kept free of SwiftUI and MurmurKit so `MurmurNotesTests` (no
/// host app) compiles this file directly.
///
/// Statuses arrive as the server's wire strings (`ExportRunStatus.rawValue`), so a status this
/// build has never seen falls through to "whatever the server says about being active".
///
/// ### Why there is a reconcile step at all
///
/// The server's cancel marks the run `cancelled` and its *pending* items skipped, but an item that
/// is already being written finishes its Drive call and is recorded as done afterwards (see the
/// backend's `cancelRun` / `advanceItem`). So the summary the cancel answers with can still say
/// "1 running", and the counts move after it. The app re-reads the run until nothing is running
/// before it shows a result, and says plainly that what is already in Drive stays there.
enum DriveStopLogic {

    /// Whether Stop is offered. Every status that holds the run open on the server can be
    /// cancelled, including a run paused for a reconnect: it still holds the one bulk slot.
    static func isCancellable(status: String, isActive: Bool) -> Bool {
        switch status {
        case "pending", "preparing", "running", "paused_reconnect": return true
        case "finished", "failed", "cancelled": return false
        default: return isActive
        }
    }

    /// The parts of a run summary the stop decision needs.
    struct Snapshot: Equatable, Sendable {
        var status: String
        var isActive: Bool
        var running: Int
    }

    enum Settlement: Equatable, Sendable {
        /// Cancelled, and nothing is being written any more: the counts are final.
        case stopped
        /// Cancelled, but the server still lists items being written.
        case stillWriting(Int)
        /// The run ended on its own (finished or failed) before the cancel reached it.
        case endedFirst
        /// The server still reports the run as going. Shown as "Stop didn't take".
        case notStopped
    }

    static func settlement(of run: Snapshot) -> Settlement {
        if run.status == "cancelled" {
            return run.running > 0 ? .stillWriting(run.running) : .stopped
        }
        return run.isActive ? .notStopped : .endedFirst
    }

    static func isFinal(_ settlement: Settlement) -> Bool {
        if case .stillWriting = settlement { return false }
        return true
    }

    /// Thrown by `reconcile` when `holds` says no: the phone signed out or enrolled again while
    /// the stop was settling. There is no result, and the caller must publish nothing.
    struct Abandoned: Error, Equatable {}

    /// Read the run again until the stop has settled, or `maxReads` re-reads have been spent.
    /// Answers the last run read and how it settled. A read that throws ends the loop with the
    /// error; `wait` throwing (cancellation) ends it quietly with what is known.
    ///
    /// `holds` is asked after every suspension — before each read is sent and before its answer
    /// is used. Once it is false no further request is made and `Abandoned` is thrown, so a
    /// stop begun under one enrolment cannot read, or answer, under the next.
    @MainActor
    static func reconcile<Run>(
        first: Run,
        snapshot: (Run) -> Snapshot,
        maxReads: Int,
        holds: () -> Bool = { true },
        read: () async throws -> Run,
        wait: () async throws -> Void
    ) async throws -> (run: Run, settlement: Settlement) {
        guard holds() else { throw Abandoned() }
        var run = first
        var settled = settlement(of: snapshot(run))
        var reads = 0
        while !isFinal(settled), reads < maxReads {
            do { try await wait() } catch { break }
            guard holds() else { throw Abandoned() }
            let next = try await read()
            guard holds() else { throw Abandoned() }
            run = next
            settled = settlement(of: snapshot(run))
            reads += 1
        }
        guard holds() else { throw Abandoned() }
        return (run, settled)
    }

    /// Whether a summary from the progress loop may replace what is shown. A poll that left
    /// before the cancel can come back after it still saying "running"; once this phone has seen
    /// the run cancelled, an active summary is stale unless it came from a retry.
    static func accepts(incomingIsActive: Bool, stoppedHere: Bool) -> Bool {
        !(stoppedHere && incomingIsActive)
    }

    /// Whether this phone knows the run is stopped: a Stop in flight, or one the server confirmed
    /// as cancelled. A Stop that failed or didn't take (`notStopped`), or a run that ended on its
    /// own, proves nothing, so later polls showing it still going are believed.
    static func suppressesActivePolls(isStopping: Bool, outcome: Settlement?) -> Bool {
        if isStopping { return true }
        switch outcome {
        case .stopped, .stillWriting: return true
        case .notStopped, .endedFirst, nil: return false
        }
    }

    // MARK: - Words

    static let stopping = "Stopping…"

    /// Said under every stopped run: nothing in Drive is deleted.
    static let keptInDrive = "Lectures already exported stay in Drive. Stopping doesn’t delete anything there."

    static func line(for settlement: Settlement) -> String? {
        switch settlement {
        case .stopped:
            return "Stopped. The rest weren’t exported."
        case .stillWriting(let count):
            let lectures = count == 1 ? "1 lecture was" : "\(count) lectures were"
            return "Stopped. \(lectures) being written when you stopped and may still appear in Drive."
        case .endedFirst:
            return "The export ended before it could be stopped."
        case .notStopped:
            return "The export didn’t stop. Try Stop again."
        }
    }
}

/// Whether "Export to Google Drive" can do anything for one lecture.
///
/// Mirrors the server (backend `advanceItem`): a lecture with notes always exports; one with
/// only a transcript exports its transcript, except while it is transcribing, syncing or
/// generating, when the server skips it as "notes not ready". `status` is the capture's wire
/// string.
enum LectureExportRule {
    static let notesInProgress: Set<String> = ["transcribing", "syncing", "generating"]

    static func canExport(hasNotes: Bool, hasTranscript: Bool, status: String) -> Bool {
        if hasNotes { return true }
        return hasTranscript && !notesInProgress.contains(status)
    }
}
