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
/// an older plan on disk override it during a normal Stop.
///
/// **One small file per recording, replaced atomically.** A later process therefore reads either
/// the last plan that was saved or nothing; it never reads half a plan (a file that does not
/// decode is read as nothing). When a replace fails, the older file is invalidated (removed, or
/// emptied in place when the directory refuses a removal), so a later process falls back to the
/// suggested name rather than filing under a superseded folder. `SaveFailure.olderPlanRemains`
/// is the one case no store can close: the volume refused the replace, the removal and the
/// emptying, so nothing on disk could be changed at all.
///
/// Lives beside the outbox, not inside the recordings directory. A plan is removed once
/// `CaptureFinisher` has written the outbox entry, which carries the name and filing from then on,
/// and when the recording is discarded. `prune` clears what an earlier process left behind for
/// recordings that no longer have audio (a plan alone never creates a capture).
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

    /// A save that did not reach the disk. The plan still wins in this process.
    public struct SaveFailure: LocalizedError {
        public let underlying: any Error
        /// True when the older plan could be neither removed nor emptied, so a later process
        /// would still read it. False when a later process will find no plan.
        public let olderPlanRemains: Bool

        public var errorDescription: String? {
            olderPlanRemains
                ? "\(underlying.localizedDescription) (an older plan is still on disk)"
                : underlying.localizedDescription
        }
    }

    /// Record the latest plan for a recording. In memory first, then on disk.
    ///
    /// Throws `SaveFailure` when the disk write fails. The plan still wins in this process; it
    /// will not survive the process, and any older plan on disk is invalidated.
    public func save(_ plan: CapturePlan, for clientId: UUID) throws {
        lock.withLock { latest[clientId] = plan }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Stored(title: plan.title, filing: plan.filing))
            try data.write(to: url(for: clientId), options: .atomic)
        } catch {
            throw SaveFailure(underlying: error, olderPlanRemains: !invalidate(url(for: clientId)))
        }
    }

    /// Make sure no later process reads a plan from this file: remove it, or, when the directory
    /// refuses a removal but the file can still be written, empty it (an empty file does not
    /// decode, so it reads as no plan). True unless both were refused.
    private func invalidate(_ url: URL) -> Bool {
        ConfirmedAbsence.unlink(url) || truncate(url.path, 0) == 0
    }

    /// The latest plan for this recording: this process's newest choice, else the one saved on
    /// disk, else nil (a recording started before this store existed, one whose plan has already
    /// gone into the outbox, or a file that cannot be read or does not decode).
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

    /// Forget the plan. False when the file could be neither removed nor emptied.
    @discardableResult
    public func remove(for clientId: UUID) -> Bool {
        lock.withLock { _ = latest.removeValue(forKey: clientId) }
        return invalidate(url(for: clientId))
    }

    /// Remove plans an earlier process left for recordings that have no audio.
    ///
    /// Decides nothing from a snapshot. For each plan file, under the lock `save` takes:
    ///
    /// - a plan this process saved is never touched, so a plan written while a caller was
    ///   suspended (a recording that has just started) cannot be removed here;
    /// - any other plan goes only when `audioIsConfirmedAbsent` says so now, immediately before
    ///   the removal. "Could not look" is not absence, so an unreadable recordings directory
    ///   removes nothing.
    ///
    /// If the plans cannot be listed, nothing is removed.
    public func prune(whereAudioIsConfirmedAbsent audioIsConfirmedAbsent: (UUID) -> Bool) {
        lock.withLock {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
            else { return }
            for name in names where name.hasSuffix(Self.suffix) {
                guard let id = UUID(uuidString: String(name.dropLast(Self.suffix.count))),
                      latest[id] == nil, audioIsConfirmedAbsent(id) else { continue }
                _ = ConfirmedAbsence.unlink(directory.appendingPathComponent(name))
            }
        }
    }
}
