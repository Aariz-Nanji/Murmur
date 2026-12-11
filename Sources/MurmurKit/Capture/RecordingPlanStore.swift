import Foundation

/// The latest plan (name and folder) for each recording still being made, by client id: in memory
/// for this process, and on disk for the next one.
///
/// **Why it exists.** A recording's plan used to live only in the screen that started it. The
/// student can rename it or switch its folder mid-lecture, and Stop can come from the Lock Screen,
/// the Action Button or Control Center after iOS has torn that screen down, or after the process
/// has died (orphan recovery). Each of those paths saved the lecture under the plan from the start,
/// or with no folder. Every change is recorded here, keyed by the recording's id, so every stop and
/// recovery path gets the same answer.
///
/// **The newest choice always wins in the process that made it.** It is held in memory before the
/// disk write is attempted, and `plan(for:)` reads memory first, so a failed write can never let
/// an older plan on disk override it during a normal Stop. A failed write throws, so the caller
/// knows the choice will not survive the process; the store also tries to remove the older file,
/// so a later process falls back to the suggested name rather than to a superseded folder.
///
/// Lives beside the outbox, not inside the recordings directory, so nothing that lists recordings
/// can mistake a plan for audio. A plan is removed once `CaptureFinisher` has written the outbox
/// entry, which carries the name and filing from then on, when the recording is discarded, and by
/// `prune` when it has no audio left to describe (a plan alone never creates a capture).
public final class RecordingPlanStore: @unchecked Sendable {

    public let directory: URL

    /// This process's newest plan per recording. Guarded by `lock`.
    private var latest: [UUID: CapturePlan] = [:]
    private let lock = NSLock()

    public init(directory: URL) {
        self.directory = directory
    }

    private struct Stored: Codable {
        let title: String
        let filing: CaptureUpdate.Filing
    }

    private static let suffix = ".plan.json"

    private func url(for clientId: UUID) -> URL {
        directory.appendingPathComponent("\(clientId.uuidString.lowercased())\(Self.suffix)")
    }

    /// Record the latest plan for a recording. In memory first, then on disk.
    ///
    /// Throws when the disk write fails. The plan still wins in this process; it will not survive
    /// the process, and any older plan on disk is removed where possible.
    public func save(_ plan: CapturePlan, for clientId: UUID) throws {
        lock.withLock { latest[clientId] = plan }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Stored(title: plan.title, filing: plan.filing))
            try data.write(to: url(for: clientId), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: url(for: clientId))
            throw error
        }
    }

    /// The latest plan for this recording: this process's newest choice, else the one saved on
    /// disk, else nil (a recording started before this store existed, or one whose plan has
    /// already gone into the outbox).
    public func plan(for clientId: UUID) -> CapturePlan? {
        if let inMemory = lock.withLock({ latest[clientId] }) { return inMemory }
        guard let data = try? Data(contentsOf: url(for: clientId)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              !stored.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return CapturePlan(title: stored.title, filing: stored.filing)
    }

    /// The latest plan if there is one, else `fallback`: the one rule every stop path uses.
    public func plan(for clientId: UUID, otherwise fallback: @autoclosure () -> CapturePlan) -> CapturePlan {
        plan(for: clientId) ?? fallback()
    }

    public func remove(for clientId: UUID) {
        lock.withLock { _ = latest.removeValue(forKey: clientId) }
        try? FileManager.default.removeItem(at: url(for: clientId))
    }

    /// Remove every plan whose recording is not in `keep`: the ones with audio still waiting for
    /// an outbox entry, and any live recording.
    public func prune(keeping keep: Set<UUID>) {
        lock.withLock { latest = latest.filter { keep.contains($0.key) } }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(Self.suffix) {
            guard let id = UUID(uuidString: String(name.dropLast(Self.suffix.count))),
                  !keep.contains(id) else { continue }
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
