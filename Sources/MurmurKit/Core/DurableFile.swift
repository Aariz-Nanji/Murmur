import Foundation

/// Which iOS Data Protection class a file Murmur keeps is allowed to have.
///
/// ### Why this is decided here rather than left to the default
///
/// Transcription now runs **with the phone locked in a pocket** — that is the whole point of
/// continued processing after Stop. A file in `NSFileProtectionComplete` is unreadable from the
/// moment the screen locks plus ten seconds, so a pass that has to open the recording, read the
/// model or write a checkpoint while locked would fail with `EPERM` and look, from the outside,
/// exactly like a corrupt file.
///
/// Today the app has no Data Protection entitlement, so iOS gives new files
/// `completeUntilFirstUserAuthentication` by default and everything works. That is a default, not
/// a decision: turning the entitlement on for some unrelated reason later would silently move every
/// new file to `complete` and break locked transcription without a single line here changing. So
/// the class is stated, per kind of file, and applied explicitly.
public enum DataProtectionClass: String, Equatable, Sendable {
    /// Readable and writable at any time after the first unlock since boot. The class for every
    /// file transcription touches.
    case completeUntilFirstUserAuthentication
    /// Can be created while locked; an open handle stays usable after locking; **cannot be
    /// re-opened while locked.** Named so the reason it is not used is on record: a recording is
    /// re-opened for decoding after Stop, typically with the screen already off.
    case completeUnlessOpen
    /// Unreadable while locked. Never correct for anything here.
    case complete
}

/// Every kind of file locked transcription has to touch, and the class each one gets.
public enum MurmurFileKind: CaseIterable, Sendable {
    /// `Documents/Recordings/<clientId>.caf`: written by `AVAudioRecorder` with the phone
    /// typically locked, then re-opened for decoding, also locked.
    case recording
    /// `Documents/SyncQueue/<clientId>.json`: the outbox entry, rewritten when the transcript lands.
    case outboxEntry
    /// `Documents/SyncQueue/Checkpoints/<clientId>.json`: chunk-level progress, rewritten every
    /// thirty seconds of audio.
    case checkpoint
    /// `Application Support/Murmur/…`: the ~600 MB of compiled CoreML models, read at `prepare()`.
    case speechModel

    /// The class this kind of file must have. One answer for all of them, and deliberately so:
    /// `completeUnlessOpen` would let the recorder keep writing but would stop the decoder
    /// re-opening the file after Stop, which is the step this feature exists to make work.
    public var requiredProtection: DataProtectionClass { .completeUntilFirstUserAuthentication }
}

/// Applies a protection class to a path. A protocol so a test can see what was applied — on macOS
/// (where the tests run) Data Protection classes do not exist and the real applier does nothing.
public protocol FileProtecting: Sendable {
    func protect(_ url: URL, as protection: DataProtectionClass)
}

/// The real one: `FileManager` attributes on iOS, nothing elsewhere.
public struct PlatformFileProtection: FileProtecting {
    public init() {}

    public func protect(_ url: URL, as protection: DataProtectionClass) {
        #if os(iOS)
        let type: FileProtectionType
        switch protection {
        case .completeUntilFirstUserAuthentication: type = .completeUntilFirstUserAuthentication
        case .completeUnlessOpen: type = .completeUnlessOpen
        case .complete: type = .complete
        }
        // `try?`: a file that cannot have its class changed still has the class it had, which for
        // this app (no entitlement) is the right one already. Failing a transcript over an
        // attribute would be the wrong trade.
        try? FileManager.default.setAttributes([.protectionKey: type], ofItemAtPath: url.path)
        #endif
    }

    /// Protect a directory and everything already inside it.
    ///
    /// Directories matter as well as files: on iOS a new file inherits its directory's class, so
    /// the recorder's next `.caf` and the next checkpoint come out right without anyone having to
    /// remember. Existing files are walked because the models were downloaded before this existed.
    public func protectTree(_ directory: URL, as protection: DataProtectionClass) {
        protect(directory, as: protection)
        guard let walker = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }
        for case let url as URL in walker { protect(url, as: protection) }
    }
}

/// A crash-safe write: the bytes go to a temporary file beside the target, are flushed, and are
/// then renamed over it. `rename(2)` within one directory is atomic, so after a crash, a kill or a
/// power cut the target is either the old file or the new one — never half of each.
///
/// That is what `Data.write(options: .atomic)` already promises, and it is used for the outbox. It
/// exists as its own function for two things `.atomic` does not do: an explicit `fsync` before the
/// rename (so a checkpoint the app reports as saved is on the flash, not in a page cache that a
/// jetsam can drop), and setting the Data Protection class on the *new* inode, which a rename
/// carries with it.
public enum DurableFile {

    public static func write(
        _ data: Data,
        to url: URL,
        protection: DataProtectionClass,
        protector: any FileProtecting = PlatformFileProtection()
    ) throws {
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(
            ".\(url.lastPathComponent).\(UUID().uuidString).tmp"
        )
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary.path])
        }
        do {
            // Before the bytes, so the file never exists with content in the wrong class.
            protector.protect(temporary, as: protection)
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            try handle.synchronize()
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        guard Foundation.rename(temporary.path, url.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temporary)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// Whether a name is one of this type's temporary files — so a directory listing can ignore a
    /// leftover from a write that was killed between create and rename.
    public static func isTemporary(_ name: String) -> Bool {
        name.hasPrefix(".") && name.hasSuffix(".tmp")
    }
}
