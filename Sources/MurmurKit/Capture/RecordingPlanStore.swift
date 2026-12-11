import Darwin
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
/// suggested name rather than filing under a superseded folder.
///
/// **An older plan that cannot be touched is marked superseded.** When the file can be neither
/// replaced, removed nor emptied, an empty `<id>.plan.superseded` file is written beside it (or,
/// if the plans directory refuses that too, one level up), and a plan with such a record is read
/// as no plan. Recovery then files the recording with no folder, which is what happened before
/// plans were stored at all. `SaveFailure.olderPlanRemains` is what is left: nothing could be
/// written in either place.
///
/// Lives beside the outbox, not inside the recordings directory. A plan is removed once
/// `CaptureFinisher` has written the outbox entry, which carries the name and filing from then on,
/// and when the recording is discarded. `prune` clears what an earlier process left behind for
/// recordings that no longer have audio (a plan alone never creates a capture).
public final class RecordingPlanStore: @unchecked Sendable {

    public let directory: URL
    /// The account boundary plans are read against; nil in stores that have none (tests of the
    /// rest of the store).
    private let epoch: RecordingPlanEpoch?

    /// This process's newest plan per recording. Guarded by `lock`.
    private var latest: [UUID: CapturePlan] = [:]
    private let lock = NSLock()

    public init(directory: URL, epoch: RecordingPlanEpoch? = nil) {
        self.directory = directory
        self.epoch = epoch
    }

    private struct Stored: Codable {
        let title: String
        let filing: CaptureUpdate.Filing
        /// The `RecordingPlanEpoch` the plan was saved in. Nil in plans written before epochs.
        var epoch: Int?
    }

    private static let suffix = ".plan.json"

    private func url(for clientId: UUID) -> URL {
        directory.appendingPathComponent("\(clientId.uuidString.lowercased())\(Self.suffix)")
    }

    private static let supersededSuffix = ".plan.superseded"

    /// Where a supersession record may be: beside the plan, else beside the plans directory.
    private func supersededURLs(for clientId: UUID) -> [URL] {
        let name = "\(clientId.uuidString.lowercased())\(Self.supersededSuffix)"
        return [directory, directory.deletingLastPathComponent()].map {
            $0.appendingPathComponent(name)
        }
    }

    /// Write down that the plan file for this recording must not be used. True when the record
    /// exists in at least one place.
    private func recordSuperseded(_ clientId: UUID) -> Bool {
        for url in supersededURLs(for: clientId) {
            if ConfirmedAbsence.isPresent(url) { return true }
            let descriptor = open(url.path, O_WRONLY | O_CREAT, 0o644)
            if descriptor >= 0 { close(descriptor) }
            if ConfirmedAbsence.isPresent(url) { return true }
        }
        return false
    }

    /// A plan is usable only when both places are confirmed to hold no such record. "Could not
    /// look" counts as superseded: the recording is then filed with no folder, as it was before
    /// plans were stored, which is never the wrong folder.
    private func isSuperseded(_ clientId: UUID) -> Bool {
        !supersededURLs(for: clientId).allSatisfy(ConfirmedAbsence.isConfirmed(of:))
    }

    private func clearSuperseded(_ clientId: UUID) {
        for url in supersededURLs(for: clientId) { _ = ConfirmedAbsence.unlink(url) }
    }

    /// A save that did not reach the disk. The plan still wins in this process.
    public struct SaveFailure: LocalizedError {
        public let underlying: any Error
        /// True when the older plan could be neither removed, emptied nor marked superseded, so
        /// a later process would still read it. False when a later process will find no plan.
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
            let data = try JSONEncoder().encode(
                // While a boundary is unconfirmed the stamp is one no epoch has, so a later
                // process never reads this plan: no folder rather than a doubtful one.
                Stored(title: plan.title, filing: plan.filing, epoch: epoch.map { $0.current ?? -1 })
            )
            try data.write(to: url(for: clientId), options: .atomic)
        } catch {
            throw SaveFailure(underlying: error, olderPlanRemains: !retire(clientId))
        }
        // The plan on disk is the newest again. Done after the write: killed in between, the new
        // plan reads as superseded and the recording is filed with no folder, never a wrong one.
        clearSuperseded(clientId)
    }

    /// Make sure no later process uses the plan file for this recording: invalidate it, or, when
    /// it cannot be touched at all, write down that it is superseded. True unless every one of
    /// those was refused.
    private func retire(_ clientId: UUID) -> Bool {
        if invalidate(url(for: clientId)) {
            clearSuperseded(clientId)
            return true
        }
        return recordSuperseded(clientId)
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
        guard !isSuperseded(clientId),
              let data = try? Data(contentsOf: url(for: clientId)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              !stored.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              isCurrentEnrolment(stored)
        else { return nil }
        return CapturePlan(title: stored.title, filing: stored.filing)
    }

    /// Whether a plan on disk was saved since the last account boundary. A plan with no stamp
    /// (written before epochs) counts as epoch 0, so it is read only while no boundary has been
    /// crossed. A store with no epoch reads every plan, as before.
    private func isCurrentEnrolment(_ stored: Stored) -> Bool {
        guard let epoch else { return true }
        guard let current = epoch.current else { return false }
        return (stored.epoch ?? 0) == current
    }

    /// The latest plan if there is one, else `fallback`: the one rule every stop path uses.
    public func plan(for clientId: UUID, otherwise fallback: @autoclosure () -> CapturePlan) -> CapturePlan {
        plan(for: clientId) ?? fallback()
    }

    /// Forget the plan. False when the file could be neither removed, emptied nor marked
    /// superseded.
    @discardableResult
    public func remove(for clientId: UUID) -> Bool {
        lock.withLock { _ = latest.removeValue(forKey: clientId) }
        return retire(clientId)
    }

    /// Forget every plan, in memory and on disk: the phone signed out or enrolled, and a name or
    /// folder chosen under one enrolment must not be applied to a recording under another.
    ///
    /// Plans only; audio and the outbox are not touched, so a recording from before is still
    /// adopted, under the suggested name and no folder (never lost, never filed into the previous
    /// account's folder). A plan file that cannot be removed or emptied is marked superseded,
    /// which reads as no plan.
    public func removeAll() {
        lock.withLock {
            let inMemory = Set(latest.keys)
            latest = [:]
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            let onDisk = names.compactMap { name -> UUID? in
                guard name.hasSuffix(Self.suffix) else { return nil }
                return UUID(uuidString: String(name.dropLast(Self.suffix.count)))
            }
            for id in inMemory.union(onDisk) { _ = retire(id) }
        }
    }

    /// The phone signed out or enrolled: plans saved before now are not read again, and are
    /// removed as far as the disk allows. Reading is what guarantees it (see
    /// `RecordingPlanEpoch`); `removeAll` is cleanup.
    public func accountChanged() {
        epoch?.advance()
        removeAll()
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
                // The supersession record goes only with its plan; while the plan file is still
                // there the record stays, so the plan stays unusable.
                if ConfirmedAbsence.unlink(directory.appendingPathComponent(name)) {
                    clearSuperseded(id)
                }
            }
        }
    }
}

/// A durable count of account boundaries (sign-outs and enrolments), kept outside the plans
/// folder. Each plan is stamped with it when saved, and a plan whose stamp is not the current
/// count is never read, so a name or folder chosen under one enrolment cannot be applied under
/// another even when the boundary could not list or remove the plan files.
public final class RecordingPlanEpoch: @unchecked Sendable {
    public static let key = "murmur.recordingPlans.epoch"

    private let defaults: UserDefaults
    private let lock = NSLock()

    /// This process's count, read once and then kept in step with every `advance`.
    private var cached: Int?
    /// An `advance` this process could not confirm was stored. Until one is, no plan is read
    /// at all: what fails here fails towards no plan (the suggested name and no folder), never
    /// towards the previous account's.
    private var unconfirmed = false

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The count now, or nil when a boundary could not be stored and no plan may be read.
    /// Zero until the first boundary, which is also the stamp a plan written before epochs is
    /// read as: such a plan is read until a boundary has been crossed, and never after.
    public var current: Int? {
        lock.withLock {
            if unconfirmed { return nil }
            return currentLocked()
        }
    }

    /// Cross a boundary: every plan stamped before is no longer read.
    public func advance() {
        lock.withLock {
            let next = (cached ?? defaults.integer(forKey: Self.key)) + 1
            cached = next
            defaults.set(next, forKey: Self.key)
            unconfirmed = defaults.integer(forKey: Self.key) != next
        }
    }

    private func currentLocked() -> Int {
        if let cached { return cached }
        let stored = defaults.integer(forKey: Self.key)
        cached = stored
        return stored
    }
}
