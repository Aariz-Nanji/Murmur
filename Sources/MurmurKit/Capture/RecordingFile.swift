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

    public static func url(for clientId: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(name(for: clientId))
    }

    /// Every path to try. What the delete path iterates: removing a path that is not there costs
    /// one failed syscall, which is cheaper than being clever about which one is real.
    public static func possibleURLs(for clientId: UUID, in directory: URL) -> [URL] {
        possibleNames(for: clientId).map { directory.appendingPathComponent($0) }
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
