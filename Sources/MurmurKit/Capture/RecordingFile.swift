import Foundation

/// What a capture's audio is called on disk, and every name it might already be called.
///
/// ### Why this is a type and not two lines in the recorder
///
/// The naming rule has exactly one job — turn a `clientId` into a path — and it is read by code
/// that writes recordings and by code that *deletes* them. It used to live inline in the iOS
/// recorder, where nothing that runs on either test runner could reach it, which is precisely
/// where a rule with a migration in it should not live: the interesting case is the one that only
/// shows up on a phone that has been updated rather than freshly installed, and that case is
/// unreachable in a simulator, let alone in a unit test.
///
/// ### The migration
///
/// Recordings were AAC in an `.m4a` until the format changed to LPCM in a `.caf` — see
/// `AudioRecorderService`. **Changing the extension without carrying the old one would make every
/// recording already on a user's phone permanently unreachable**, because deletion works by
/// rebuilding the path from the `clientId`: a rule that only knew `.caf` would walk past a `.m4a`
/// and leave it there for the life of the install. At ~22 MB a lecture that is a real leak, and
/// its end is a phone that refuses to record because `DiskSpaceGuard` says there is no room.
///
/// It is a **lookup**, not a rename pass, and the difference is what happens when it is
/// interrupted. A rename pass is a loop that moves files at launch; kill the app half way — the
/// user swipes it away, iOS reclaims it — and a lecture can be in neither place, or in both. A
/// lookup has no steps and no state. It is correct on the first launch after the update and on
/// the ten-thousandth, and there is no instant at which a recording does not exist.
///
/// New files are always `current`. `legacy` only ever grows, and only at the back: the order of
/// `known` is the search order, so a file in the current format always wins over an older one with
/// the same id — which is what makes a half-finished anything resolve to the newer file.
public enum RecordingFile {

    /// What new recordings are written as. CAF, because it is the only container tried that can
    /// be read back after the writing process was killed — see `AudioRecorderService`.
    public static let currentExtension = "caf"

    /// Formats this app has written before. Never read from any more; still deleted.
    public static let legacyExtensions = ["m4a"]

    /// Every extension a recording might carry, newest first.
    public static var knownExtensions: [String] { [currentExtension] + legacyExtensions }

    /// The file name a *new* recording gets.
    ///
    /// Lowercased, which is the rule as it has always been: `UUID.uuidString` is upper-case, the
    /// filesystem on a phone is case-insensitive but case-preserving, and a rule that produced
    /// `ABC.caf` in one place and `abc.caf` in another would work on a phone and fail the moment
    /// anything compared two paths as strings.
    public static func name(for clientId: UUID) -> String {
        "\(clientId.uuidString.lowercased()).\(currentExtension)"
    }

    /// Every name this capture's audio could have, newest format first.
    public static func possibleNames(for clientId: UUID) -> [String] {
        knownExtensions.map { "\(clientId.uuidString.lowercased()).\($0)" }
    }

    /// The naming rule read backwards: which capture, if any, this file belongs to.
    ///
    /// The inverse is needed because of orphan adoption — finding audio on disk that no queue
    /// entry knows about — and it is here, beside `name(for:)`, so that the two can only be
    /// changed together. Written separately it would be a second, quietly divergent opinion about
    /// what a recording is called.
    ///
    /// Answers nil for anything that is not one of this app's recordings: the extension has to be
    /// one this app has ever written, and the stem has to parse as a UUID. That is what keeps a
    /// stray `.json`, a `.DS_Store` or a half-downloaded model out of the adoption path, where the
    /// consequence of a false positive is a lecture-shaped row in the user's library with no
    /// lecture behind it.
    public static func clientId(forFileName name: String) -> UUID? {
        let path = URL(fileURLWithPath: name)
        guard knownExtensions.contains(path.pathExtension.lowercased()) else { return nil }
        return UUID(uuidString: path.deletingPathExtension().lastPathComponent)
    }

    public static func url(for clientId: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(name(for: clientId))
    }

    /// Every path to try. What the delete path iterates: removing a path that is not there costs
    /// one failed syscall, which is cheaper than being clever about which one is real.
    public static func possibleURLs(for clientId: UUID, in directory: URL) -> [URL] {
        possibleNames(for: clientId).map { directory.appendingPathComponent($0) }
    }

    /// Delete this capture's audio, whichever format it is in. Returns what actually went.
    ///
    /// The deletion itself used to be two lines inside `CaptureCoordinator.discardAudio`, which was
    /// fine while the only caller was the post-sync sweep and is not fine now that a user-facing,
    /// irreversible button goes through it. The interesting half of "did the delete work?" is the
    /// migration — a phone updated from the `.m4a` build holds a file the `.caf` rule would walk
    /// straight past — and that half lived in the one target neither test runner compiles.
    ///
    /// **Returns the URLs removed rather than a `Bool`, because the useful assertion is not "did it
    /// succeed" but "what did it touch".** A discard that deleted the right recording *and* its
    /// neighbour would report success either way; a test that reads the returned list can say the
    /// list is exactly the two names this `clientId` can have.
    ///
    /// Iterates `possibleURLs` rather than rebuilding a path, which is the rule the whole type
    /// exists to state once. Removing something that is not there is one failed syscall and is not
    /// an error: only one of the two extensions is ever present for a given recording.
    @discardableResult
    public static func removeAll(
        for clientId: UUID,
        in directory: URL,
        fileManager: FileManager = .default
    ) -> [URL] {
        possibleURLs(for: clientId, in: directory).filter { url in
            (try? fileManager.removeItem(at: url)) != nil
        }
    }

    /// The capture's audio as it actually exists, or nil.
    ///
    /// `exists` is injected so the search order — the part that can be wrong — is testable without
    /// a filesystem, the same way `DiskSpaceGuard` takes its free-space reading as a closure. The
    /// default is the real answer, so no caller has to know that.
    public static func existingURL(
        for clientId: UUID,
        in directory: URL,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL? {
        possibleURLs(for: clientId, in: directory).first(where: exists)
    }
}
