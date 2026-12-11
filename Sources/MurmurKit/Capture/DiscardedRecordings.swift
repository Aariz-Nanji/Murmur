import Foundation

/// Recordings the student discarded, written down before the discard is acknowledged.
///
/// **Why it exists.** Discarding deletes the audio, and orphan adoption picks up any audio with no
/// outbox entry. The delete ran after the screen had closed, and a failed unlink was ignored, so
/// a crash in between, or a file that could not be removed, left audio that the next launch
/// adopted: a discarded recording came back. A marker is written first; adoption never adopts a
/// marked recording and retries its deletion; the marker goes only once the audio really is gone.
///
/// Its own directory, beside the outbox, so nothing that lists recordings mistakes a marker for
/// audio.
public struct DiscardedRecordings: Sendable {

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private func url(for clientId: UUID) -> URL {
        directory.appendingPathComponent("\(clientId.uuidString.lowercased()).discarded")
    }

    /// Write the marker. Throws when it cannot be written, and then the discard must not go ahead:
    /// without the marker a crash could bring the recording back.
    public func mark(_ clientId: UUID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: url(for: clientId), options: .atomic)
    }

    public func isMarked(_ clientId: UUID) -> Bool {
        FileManager.default.fileExists(atPath: url(for: clientId).path)
    }

    /// Every marked recording.
    public func marked() -> Set<UUID> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names.compactMap { name in
            guard name.hasSuffix(".discarded") else { return nil }
            return UUID(uuidString: String(name.dropLast(".discarded".count)))
        })
    }

    /// Delete the audio, and drop the marker only if no file of it is left. True when the discard
    /// is complete.
    @discardableResult
    public func finish(_ clientId: UUID, recordingsDirectory: URL) -> Bool {
        RecordingFile.removeAll(for: clientId, in: recordingsDirectory)
        guard RecordingFile.existingURL(for: clientId, in: recordingsDirectory) == nil else {
            return false
        }
        try? FileManager.default.removeItem(at: url(for: clientId))
        return true
    }
}
