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

    /// The tint the user picked, or **nil for "derive it"**.
    ///
    /// Nil is not "no colour" and it is not a decoding failure — it is the instruction that puts
    /// `FolderTint.derived(from:)` in charge, which is why Physics is sage today without anybody
    /// having chosen anything. A non-nil value is a choice and is honoured verbatim. Read
    /// `displayTint` rather than this: a view that reaches for the optional has to remember the
    /// fallback, and the one that forgets paints a coloured folder as unfiled.
    public let tint: FolderTint?

    /// What is taught here, or nil for "no subject" — which is what every folder said until a user
    /// picked one. Decoding tolerates the key being absent for exactly that reason.
    public let subject: FolderSubject?

    public let captureCount: Int
    public let createdAt: Date
    public let updatedAt: Date

    /// The colour to actually draw this folder, and everything filed in it.
    ///
    /// `derived(from: id)` and not `forFolder(id:)`, and the difference is `.none`: `forFolder`
    /// answers `.none` for a nil or empty id because it is asked about *captures*, which may be
    /// unfiled. A `Folder` is never unfiled — it is the folder — so `.none` is not one of the
    /// answers here, and it must not be: `folderNone` measures 1.57:1 on the ground and is
    /// invisible as a swatch.
    public var displayTint: FolderTint { tint ?? FolderTint.derived(from: id) }

    /// Whether this folder's colour was chosen rather than derived. What the edit sheet ticks.
    public var hasChosenTint: Bool { tint != nil }

    public init(
        id: String,
        name: String,
        tint: FolderTint? = nil,
        subject: FolderSubject? = nil,
        captureCount: Int,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.name = name
        self.tint = tint
        self.subject = subject
        self.captureCount = captureCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    // MARK: - Coding

    private enum CodingKeys: String, CodingKey {
        case id, name, tint, subject, captureCount, createdAt, updatedAt
    }

    /// Hand-written for two fields, and only because the synthesised version would throw.
    ///
    /// Synthesis decodes `tint` as `FolderTint?` through `RawRepresentable`, which means a value
    /// this build has never heard of — a seventh tint added to the backend's enum after this app
    /// shipped — fails the decode of the whole `Folder`, and `listFolders` turns that into
    /// `unreadable folder list`. One unknown colour would empty the folder list, take the chip
    /// row and the move sheet with it, and leave the user unable to file anything. Falling back
    /// to the derived colour loses a colour; throwing loses the folders.
    ///
    /// `none` is treated the same way. The database refuses it and the server never sends it, so
    /// this is a value that cannot arrive — but if it ever did, honouring it would draw a folder
    /// in `folderNone`, which is the "unfiled" neutral at 1.57:1 against the ground: an invisible
    /// swatch and a card that lies about being filed. Derived is the safe answer to both.
    ///
    /// `subject` has the same tolerance. An unknown subject added to the backend after this app
    /// shipped should answer nil rather than throwing, so the folder list does not vanish.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        captureCount = try container.decode(Int.self, forKey: .captureCount)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)

        // `try?` rather than `try`: a `tint` that is neither a string nor null is as unusable as
        // one naming a colour we do not have, and both mean "derive it" rather than "lose the
        // folder". Absent and null land here identically and that is correct — on a *response*
        // they mean the same thing. It is only on `PATCH` that they differ; see `FolderUpdate`.
        let raw = try? container.decodeIfPresent(String.self, forKey: .tint)
        tint = raw.flatMap(FolderTint.assignableNamed)

        let rawSubject = try? container.decodeIfPresent(String.self, forKey: .subject)
        subject = rawSubject.flatMap { (optionalString: String?) -> FolderSubject? in
            optionalString.flatMap(FolderSubject.init(rawValue:))
        }
    }

    /// Present, because `Folder` is `Codable` and half a conformance is a trap of its own.
    ///
    /// Nothing sends a `Folder` to the server — the wire format for an edit is `FolderUpdate`,
    /// whose encoder is the one that has to be careful about absent versus null. This one writes
    /// `tint` and `subject` only when they are present, which makes them round-trip with the
    /// decoder above.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(tint?.rawValue, forKey: .tint)
        try container.encodeIfPresent(subject?.rawValue, forKey: .subject)
        try container.encode(captureCount, forKey: .captureCount)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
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
