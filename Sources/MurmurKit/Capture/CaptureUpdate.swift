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

    public var errorDescription: String? {
        switch self {
        case .blankTitle:
            return "A recording needs a name. Type one, or leave the name it already has."
        case .blankFolderName:
            return "A folder needs a name. Type one, or cancel."
        case .nothingToChange:
            return "Nothing was changed."
        }
    }
}

/// What a `PATCH /api/captures/{id}` asks the server to change.
///
/// **Absent and `null` are different requests, and an `Optional` field cannot express the
/// difference.** Omitting `folderId` means "I am not saying anything about the filing"; sending
/// `folderId: null` means "take this out of its folder". `Encodable` synthesis collapses the two:
/// a `var folderId: String?` encodes `nil` as JSON `null`, so a plain struct with an optional
/// field turns *every rename into an unfiling* — silently, with nothing on screen to say a term's
/// worth of lectures just left their folder. The backend spells this out on its own `CaptureUpdate`
/// and tests both directions; this is the client half of the same contract.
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
