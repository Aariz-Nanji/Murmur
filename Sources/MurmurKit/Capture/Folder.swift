import Foundation

/// A folder the user made, with how many recordings are in it.
///
/// The count comes from the server rather than being derived from the captures the phone happens
/// to be holding, and that matters for two separate reasons. The library fetches captures a page
/// at a time, so counting rows on screen would report a folder of 500 lectures as holding however
/// many made this page. And the count is what the confirmation before deleting a folder is built
/// on — "3 recordings will move to Unfiled" has to be true *before* anything happens, which rules
/// out learning it from the response.
///
/// Two folders may share a name. The backend allows it on purpose (no unique index), so nothing
/// here may treat the name as an identity — `id` is the identity, and `Identifiable` uses it.
public struct Folder: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let captureCount: Int
    public let createdAt: Date
    public let updatedAt: Date

    public init(id: String, name: String, captureCount: Int, createdAt: Date, updatedAt: Date) {
        self.id = id
        self.name = name
        self.captureCount = captureCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Which slice of the library to list.
///
/// Three cases because the server offers three, and the third is the one a client is most likely
/// to get wrong: "everything" and "the unfiled ones" are genuinely different views, and the
/// difference on the wire is between leaving the query parameter off and sending the reserved
/// word `none`. An empty `?folderId=` is neither — it is `400 invalid_folder_id` — which is what
/// makes a bare `String?` the wrong type here: the natural `"\(id ?? "")"` produces exactly that.
public enum FolderFilter: Equatable, Hashable, Sendable {
    /// Every recording, filed or not. The parameter is left off entirely.
    case all
    /// Only the recordings that are in no folder.
    case unfiled
    /// One folder's contents. An id no folder has answers `200` with nothing in it, not `404`.
    case folder(String)

    /// The value for `?folderId=`, or nil when the parameter must not be sent at all.
    ///
    /// Nil is not the empty string, and the distinction is the reason this is a computed property
    /// rather than something a call site works out for itself.
    public var queryValue: String? {
        switch self {
        case .all: return nil
        // The server's reserved word for the unfiled view. Spelled out here rather than at the
        // call site so there is one place to change if the backend ever picks a different word;
        // no uuid can collide with it.
        case .unfiled: return "none"
        case .folder(let id): return id
        }
    }

    /// The folder this filter names, if it names one. Nil for both `.all` and `.unfiled`, which is
    /// why it is not enough on its own to decide what to send.
    public var folderId: String? {
        if case .folder(let id) = self { return id }
        return nil
    }
}

/// What `DELETE /api/folders/{id}` answers with.
///
/// `unfiled` is the count of recordings that **survived** and are now in no folder. Naming it for
/// where they went rather than for what happened to the folder is deliberate: this is the one
/// endpoint whose obvious reading ("deleted the folder and its contents") is the opposite of what
/// it does, and the phone has to be able to say so.
public struct FolderDeletion: Codable, Equatable, Sendable {
    public let id: String
    public let unfiled: Int

    public init(id: String, unfiled: Int) {
        self.id = id
        self.unfiled = unfiled
    }
}
