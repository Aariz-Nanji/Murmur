import Foundation

/// The latest plan (name and folder) for each recording still being made, on disk, by client id.
///
/// **Why it exists.** A recording's plan used to live only in the screen that started it. The
/// student can rename it or switch its folder mid-lecture, and Stop can come from the Lock Screen,
/// the Action Button or Control Center after iOS has torn that screen down, or after the process
/// has died (orphan recovery). Each of those paths saved the lecture under the plan from the start,
/// or with no folder. Writing every change here, keyed by the recording's id, gives every stop and
/// recovery path the same answer.
///
/// Lives beside the outbox, not inside the recordings directory, so nothing that lists recordings
/// can mistake a plan for audio. A plan is removed once `CaptureFinisher` has written the outbox
/// entry, which carries the name and filing from then on; and when a recording is discarded.
///
/// Synchronous, small atomic writes: a plan is a title and an id, and the moment it matters most
/// is a process that is about to be suspended.
public struct RecordingPlanStore: Sendable {

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private struct Stored: Codable {
        let title: String
        let filing: CaptureUpdate.Filing
    }

    private func url(for clientId: UUID) -> URL {
        directory.appendingPathComponent("\(clientId.uuidString.lowercased()).plan.json")
    }

    /// Record the latest plan for a recording. Never throws: a failed write leaves the caller's
    /// in-memory plan as the answer, which is exactly the behaviour before this store existed.
    public func save(_ plan: CapturePlan, for clientId: UUID) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Stored(title: plan.title, filing: plan.filing))
            try data.write(to: url(for: clientId), options: .atomic)
        } catch {
            murmurLog(.error, Log.app, "app",
                      "could not save the plan for a recording: \(error.localizedDescription)")
        }
    }

    /// The latest plan saved for this recording, or nil (a recording started before this store
    /// existed, or one whose plan has already gone into the outbox).
    public func plan(for clientId: UUID) -> CapturePlan? {
        guard let data = try? Data(contentsOf: url(for: clientId)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              !stored.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return CapturePlan(title: stored.title, filing: stored.filing)
    }

    /// The stored plan if there is one, else `fallback` — the one rule every stop path uses.
    public func plan(for clientId: UUID, otherwise fallback: @autoclosure () -> CapturePlan) -> CapturePlan {
        plan(for: clientId) ?? fallback()
    }

    public func remove(for clientId: UUID) {
        try? FileManager.default.removeItem(at: url(for: clientId))
    }
}
