import Foundation

/// A change the user asked for that the phone refuses to send.
///
/// Every one of these is also enforced by the server, and that is the point rather than a reason
/// to skip them. A round trip to be told "title must be a non-empty string" costs a spinner and a
/// generic alert; refusing here costs nothing and can say the specific thing. The server stays the
/// authority — these are not a substitute for it, and none of them is the only check.
public enum CaptureEditError: LocalizedError, Equatable, Sendable {
    /// The title was empty, or nothing but whitespace.
    case blankTitle
    /// A folder name was empty, or nothing but whitespace.
    case blankFolderName
    /// A `PATCH` that asks for neither a title nor a filing. The server answers `400`; this is
    /// the same refusal without the trip.
    case nothingToChange
    /// A folder was asked to wear `FolderTint.none`, which is the unfiled neutral rather than a
    /// colour. The Postgres enum has no such member, so the server answers `400 invalid_payload`;
    /// this is that refusal made unreachable instead. See `FolderUpdate.Tinting`.
    case unassignableTint

    public var errorDescription: String? {
        switch self {
        case .blankTitle:
            return "A recording needs a name. Type one, or leave the name it already has."
        case .blankFolderName:
            return "A folder needs a name. Type one, or cancel."
        case .nothingToChange:
            return "Nothing was changed."
        case .unassignableTint:
            return "That is not a colour a folder can be given."
        }
    }
}

/// What a `PATCH /api/captures/{id}` asks the server to change.
///
/// **Absent and `null` are different requests, and an `Optional` field is the wrong shape for the
/// difference.** Omitting `folderId` means "I am not saying anything about the filing"; sending
/// `folderId: null` means "take this out of its folder". An optional has two states for three
/// meanings, so one of them has to be lost — and the one that gets lost is "say nothing", which
/// turns *every rename into an unfiling*: silently, with nothing on screen to say a term's worth of
/// lectures just left their folder. The backend spells this out on its own `CaptureUpdate` and
/// tests both directions; this is the client half of the same contract.
///
/// This comment used to say that `Encodable` synthesis is what writes the `null`. **It is not**, and
/// the correction is worth keeping because the wrong version sends people looking in the wrong
/// place: synthesis emits `encodeIfPresent` for an `Optional` stored property, so a plain struct
/// *omits* the key. Measured rather than assumed — `FolderEditingTests` pins it. What does write a
/// null is `container.encode(optional, forKey:)`, one character away from the `encodeIfPresent`
/// below, and a `[String: String?]` dictionary literal. See `FolderUpdate`, which lists both.
///
/// So filing is an enum with three cases rather than an optional with two, `encode(to:)` is
/// written by hand, and `Tests/MurmurTests/CaptureEditingTests.swift` asserts on the actual bytes
/// that a rename carries no `folderId` key at all.
///
/// `title` has no such problem, for the reason the server gives: there is no "no title", so absent
/// is the only way to leave it alone and an explicit `null` is simply invalid. It is still encoded
/// by hand below, because `encodeIfPresent` versus `encode` on an optional is exactly the
/// one-character difference that would send `"title": null` and turn a pure refile into a 400.
public struct CaptureUpdate: Equatable, Sendable, Encodable {

    /// Where the recording should be filed — including the option of saying nothing.
    public enum Filing: Equatable, Hashable, Sendable {
        /// Leave the filing alone. No `folderId` key is written.
        case unchanged
        /// `folderId: null` — take it out of whatever folder it is in.
        case unfiled
        /// `folderId: "<uuid>"` — put it in this folder.
        case folder(String)
    }

    /// The new title, already trimmed, or nil to leave it alone. Never blank — see `rename(to:)`.
    public let title: String?
    public let filing: Filing

    public init(title: String? = nil, filing: Filing = .unchanged) {
        self.title = title
        self.filing = filing
    }

    /// A rename, and nothing else.
    ///
    /// Trimmed before sending, matching what the server stores: `" Lecture 4 "` and `"Lecture 4"`
    /// must not end up as two different-looking rows. Throws rather than quietly sending the
    /// untrimmed string, because a whitespace-only title is the case that actually happens — a
    /// name typed and then deleted, with the space left behind — and it produces a row the user
    /// cannot tell from its neighbours or repair.
    public static func rename(to title: String) throws -> CaptureUpdate {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CaptureEditError.blankTitle }
        return CaptureUpdate(title: trimmed, filing: .unchanged)
    }

    /// A filing, and nothing else. `nil` means unfile.
    ///
    /// Note what this does *not* do: it never sets `title`, so moving a recording between folders
    /// cannot rewrite its name. That is the mirror of the bug the `Filing` enum exists to prevent.
    public static func file(into folderId: String?) -> CaptureUpdate {
        CaptureUpdate(title: nil, filing: folderId.map(Filing.folder) ?? .unfiled)
    }

    /// A filing the user picked, carried as the three-case enum the whole way.
    ///
    /// The sibling of `file(into:)`, and the one a screen should reach for. `file(into:)` takes a
    /// `String?`, which means every caller has to *build* that optional from whatever the user
    /// chose — and the moment a screen holds "where should this go?" as a `String?`, the third
    /// case has already been lost: `nil` has to mean unfile, so there is no longer any way for the
    /// value to say "the user closed the sheet without choosing". This takes the enum, so the
    /// distinction survives from the tap to the wire.
    ///
    /// Throws on `.unchanged` rather than returning a `CaptureUpdate` that would say nothing. The
    /// server answers such a body `400`; refusing here says the specific thing without the trip,
    /// and — more usefully — turns "the sheet returned no choice" into a compile-time obligation to
    /// handle it rather than an empty `PATCH`.
    public static func file(_ filing: Filing) throws -> CaptureUpdate {
        guard filing != .unchanged else { throw CaptureEditError.nothingToChange }
        return CaptureUpdate(title: nil, filing: filing)
    }

    /// False when the body would say nothing at all, which the server answers `400` to.
    public var changesSomething: Bool {
        title != nil || filing != .unchanged
    }

    // MARK: - Coding

    private enum CodingKeys: String, CodingKey {
        case title, folderId
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        // `if let` + `encode`, never `encodeIfPresent` on an optional the compiler chose for us.
        // The behaviour is the same today; writing it out is what stops a later refactor from
        // reaching for the synthesised conformance and reintroducing `null`s.
        if let title {
            try container.encode(title, forKey: .title)
        }

        switch filing {
        case .unchanged:
            // Nothing. Not `encodeNil` — this is the whole distinction.
            break
        case .unfiled:
            try container.encodeNil(forKey: .folderId)
        case .folder(let id):
            try container.encode(id, forKey: .folderId)
        }
    }
}

/// How a filing is written **to disk**, which is not how it is written to the server.
///
/// Two different jobs, and giving them one representation is how the absent-versus-null bug gets
/// back in. The wire format above is defined by the API: the *presence* of the `folderId` key is
/// the instruction, so "unchanged" is spelled by writing nothing, which is only expressible from
/// inside a `CaptureUpdate` that is choosing what to write. On disk there is no such thing as an
/// absent key with a meaning — a `QueuedCapture` either records a filing or it does not, and the
/// thing being recorded is which of three cases the user chose.
///
/// So this is a discriminated shape, `{"kind": "folder", "folderId": "…"}`, and the discriminator
/// is there precisely so that nobody can mistake this for the PATCH body: it is a different set of
/// keys, and anything that tried to send it would be rejected by the server rather than quietly
/// unfiling something. `CaptureUpdate.encode(to:)` remains the only encoding that ever leaves the
/// phone.
///
/// Written out by hand rather than synthesised for the same reason as everything else in this
/// file. Synthesis for an enum with an associated value produces `{"folder": {"_0": "…"}}`, whose
/// key is the *case's* name and whose payload key is a compiler-generated positional label —
/// both of which change if the case is renamed or gains a second value, and neither of which is
/// anywhere in this source file. That is a format that silently stops decoding lectures already
/// queued on a user's phone.
extension CaptureUpdate.Filing: Codable {

    private enum CodingKeys: String, CodingKey {
        case kind, folderId
    }

    private enum Kind: String, Codable {
        case unchanged, unfiled, folder
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .unchanged:
            try container.encode(Kind.unchanged, forKey: .kind)
        case .unfiled:
            try container.encode(Kind.unfiled, forKey: .kind)
        case .folder(let id):
            try container.encode(Kind.folder, forKey: .kind)
            try container.encode(id, forKey: .folderId)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .unchanged:
            self = .unchanged
        case .unfiled:
            self = .unfiled
        case .folder:
            // A `folder` with no id is not a filing anyone can act on. Decoded as "say nothing"
            // rather than thrown, because throwing here fails the decode of the whole
            // `QueuedCapture` and takes a lecture's transcript with it — and the queue's reader
            // treats an undecodable file as an item that does not exist. Losing the folder is a
            // tap to repair; losing the lecture is not.
            guard let id = try container.decodeIfPresent(String.self, forKey: .folderId),
                  !id.isEmpty
            else {
                self = .unchanged
                return
            }
            self = .folder(id)
        }
    }
}

/// What `PATCH /api/captures/{id}` answers with: the fields that can have changed, not the whole
/// capture.
///
/// Deliberately not a `CaptureDetail`. A rename must not drag a 90-minute lecture's transcript back
/// across the wire to confirm itself, and the caller is already holding everything else.
public struct CaptureEdited: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    /// Nil when the recording is unfiled.
    public let folderId: String?

    public init(id: String, title: String, folderId: String?) {
        self.id = id
        self.title = title
        self.folderId = folderId
    }
}
