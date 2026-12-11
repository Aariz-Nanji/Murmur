import Darwin
import Foundation

/// Recordings the student discarded, written down before the discard is acknowledged.
///
/// **Why it exists.** Discarding deletes the audio, and orphan adoption picks up any audio with no
/// outbox entry. A crash between the two, or a file that could not be removed, left audio that the
/// next launch adopted: a discarded recording came back.
///
/// **The whole design, in four rules.**
///
/// 1. A marker is an empty file, `<id>.discarded`, **in the recordings directory itself**, beside
///    the audio it condemns. Adoption decides from one listing of that directory, which shows the
///    audio and the markers together or shows neither. There is no state in which audio can be
///    seen and its marker cannot, so "markers unreadable: adopt or not?" never has to be answered.
///    (The name is not one `RecordingFile.clientId(forFileName:)` accepts, so nothing mistakes a
///    marker for audio.)
/// 2. The marker is the commit point. It is written only after the student confirmed a discard,
///    and before anything is deleted. If it cannot be written the discard does not happen and the
///    recording stays (never losing a recording wins over finishing a discard).
/// 3. Once written, a marker is absolute, and the outbox is where it is enforced: `SyncQueue`
///    asks for it inside its own actor before it writes an entry, before it sends one, and it is
///    the only thing that clears one. Every pass retries removing the entry and the audio. Ordinary starts use a fresh UUID, so an id is never
///    reused for a later recording.
/// 4. The marker is removed only after the audio is confirmed gone: each `unlink` either succeeded
///    or reported that there was no such file. Any other answer (no permission, an I/O error)
///    means "may still exist" and the marker stays.
public struct DiscardedRecordings: Sendable {

    public let recordingsDirectory: URL

    public init(recordingsDirectory: URL) {
        self.recordingsDirectory = recordingsDirectory
    }

    private static let suffix = ".discarded"

    private func markerURL(for clientId: UUID) -> URL {
        recordingsDirectory.appendingPathComponent("\(clientId.uuidString.lowercased())\(Self.suffix)")
    }

    /// The recordings marked in one listing of the recordings directory. Pure: the caller lists
    /// once and reads audio and markers from the same answer.
    public static func marked(in fileNames: [String]) -> Set<UUID> {
        Set(fileNames.compactMap { name in
            guard name.hasSuffix(suffix) else { return nil }
            return UUID(uuidString: String(name.dropLast(suffix.count)))
        })
    }

    /// Write the marker. **Returns normally exactly when the marker exists; throws exactly when it
    /// is confirmed not to.** A throw means the discard must not go ahead: without the marker a
    /// crash could bring the recording back.
    ///
    /// An empty file, so there is no partial write: it exists or it does not. Synced before
    /// returning. If the sync fails the marker is taken back and the call throws; if it cannot be
    /// taken back it stands, and a marker that stands is a committed discard, so the call returns.
    /// (Throwing there would tell the caller "not discarded" about a recording every later pass
    /// would go on to delete.)
    public func mark(_ clientId: UUID) throws {
        try mark(clientId, sync: { fsync($0) }, takeBack: ConfirmedAbsence.unlink)
    }

    /// The seam for the two steps a test cannot otherwise make fail.
    func mark(_ clientId: UUID, sync: (Int32) -> Int32, takeBack: (URL) -> Bool) throws {
        let url = markerURL(for: clientId)
        let descriptor = open(url.path, O_WRONLY | O_CREAT, 0o644)
        guard descriptor >= 0 else { throw Self.posixError() }
        let synced = sync(descriptor) == 0
        let syncError = Self.posixError()
        close(descriptor)
        if synced { return }
        if takeBack(url) { throw syncError }
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    /// Whether a recording is marked, asked of the file itself.
    public enum State: Equatable, Sendable {
        case marked
        /// Reported as not existing.
        case unmarked
        /// Could not be looked at. Not the same as unmarked.
        case unknown
    }

    public func state(of clientId: UUID) -> State {
        let url = markerURL(for: clientId)
        if ConfirmedAbsence.isPresent(url) { return .marked }
        return ConfirmedAbsence.isConfirmed(of: url) ? .unmarked : .unknown
    }

    /// Every marked recording, or nil when the recordings directory cannot be listed.
    public func markedNow() -> Set<UUID>? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: recordingsDirectory.path)
        else { return nil }
        return Self.marked(in: names)
    }

    /// How far a discard got.
    public enum Completion: Equatable, Sendable {
        /// The audio is confirmed gone and the marker has been removed.
        case complete
        /// The outbox entry (or its checkpoint) could not be removed. Reported by `SyncQueue`,
        /// which removes those first; the audio and the marker have not been touched.
        case entryRemains
        /// Some audio may still exist. The marker stays, so it is never adopted and is retried.
        case audioRemains
        /// The audio is confirmed gone but the marker could not be removed. Harmless (there is
        /// nothing left to adopt) and retried on the next pass.
        case markerRemains
    }

    /// Delete the audio, then the marker, and say truthfully how far that got.
    ///
    /// On a phone with an outbox this is called only by `SyncQueue`, inside the queue, after the
    /// entry has gone: that is what keeps a marker from being cleared while something could
    /// still write or send an entry for the recording.
    ///
    /// Safe to repeat and safe to be killed in: a pass that died after the audio went finds no
    /// such file next time, which is confirmation, and removes the marker.
    @discardableResult
    public func finish(_ clientId: UUID) -> Completion {
        var audioGone = true
        for url in RecordingFile.possibleURLs(for: clientId, in: recordingsDirectory)
        where !ConfirmedAbsence.unlink(url) {
            audioGone = false
        }
        guard audioGone else { return .audioRemains }
        return ConfirmedAbsence.unlink(markerURL(for: clientId)) ? .complete : .markerRemains
    }
}

/// "This file is not there", as a fact rather than a failed lookup.
///
/// `FileManager.fileExists` answers false for a file it was not allowed to look at, and the two
/// stores beside the outbox used to read that as "gone". These answer true only when the system
/// call itself reports that there is no such file.
enum ConfirmedAbsence {

    /// Remove the file. True when it is gone: removed now, or reported as not existing.
    static func unlink(_ url: URL) -> Bool {
        Darwin.unlink(url.path) == 0 || errno == ENOENT
    }

    /// True only when the file was looked at and is there.
    static func isPresent(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// True only when the file is reported as not existing. False when it exists and when it
    /// could not be looked at.
    static func isConfirmed(of url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) != 0 && errno == ENOENT
    }
}
