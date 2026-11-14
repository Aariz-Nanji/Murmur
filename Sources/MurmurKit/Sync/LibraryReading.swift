import Foundation

/// The reads a library screen makes, behind a protocol so its model's tests need no network.
///
/// **Not `CaptureSyncing`.** That is the *write* seam — `sync` and `updateCapture`, the two calls
/// `SyncQueue` owns — and a conformer of it is a thing that uploads lectures. Nothing on this
/// protocol writes a byte, and bolting these four onto that one would make `SyncQueue`'s three
/// existing test doubles implement four methods they have no use for.
///
/// Split along the same line `CaptureSyncing` itself was drawn on, and for the same reason given
/// there: the seam exists so that the assertions which matter can be made without a server, and a
/// protocol wide enough to cover both directions is a protocol every double has to lie about.
///
/// **Deliberately no default implementations.** A default would let a double silently answer
/// "here are no folders" without having been asked, and "which call did the model make, with which
/// filter" is the assertion this seam exists for — see `LibraryModelTests`.
///
/// `MurmurAPIClient` conforms with no new code: every signature below is copied from it.
public protocol LibraryReading: Sendable {

    /// The sidebar. `Folder` carries `name`, `displayTint` and the server-computed `captureCount`.
    func listFolders() async throws -> [Folder]

    /// The middle pane. The filter carries the absent-versus-null rule in
    /// `FolderFilter.queryValue`, which is the only thing that knows "everything" means omitting
    /// the parameter rather than sending it empty — `?folderId=` is `400 invalid_folder_id`.
    func listCaptures(in filter: FolderFilter) async throws -> [CaptureSummary]

    /// The right pane: notes, transcript and bookmarks in one response, so the Transcript control
    /// has real data behind it rather than a second round trip.
    func fetchCapture(id: String) async throws -> CaptureDetail

    /// The Regenerate button. The answer's `alreadyRunning` is what stops the window claiming
    /// credit for a job it did not queue.
    @discardableResult
    func regenerateNotes(captureId: String) async throws -> RegenerationRequest
}

/// Already satisfied, in full, by the client the Mac has linked since the meeting-capture work.
///
/// An empty extension is the whole point of this task: **no endpoint, no request, no new network
/// code**. If implementing this window ever appears to need a server change, something has gone
/// wrong — read the spec's "Why this is a small job" again.
extension MurmurAPIClient: LibraryReading {}
