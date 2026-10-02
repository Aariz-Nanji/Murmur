import Foundation

/// What a `PATCH /api/folders/{id}` asks the server to change about a folder.
///
/// **This is `CaptureUpdate` again, for the other endpoint, and for the same reason.** `tint`
/// absent and `tint: null` are two different requests: absent means "I am not saying anything about
/// the colour", null means "go back to the derived colour". The backend documents the trap from its
/// side (`backend/src/api/folders.ts`, `FolderUpdate`) and answers it with `in` rather than `??`;
/// this is the client half of the same contract.
///
/// **And `subject` is the same distinction a second time, at a higher price.** Absent leaves the
/// folder's subject alone; null returns it to the general note template, so the next lecture comes
/// back shaped wrong rather than merely wearing the wrong colour — and a colour is visible on the
/// screen the moment it changes, where a subject is not. Everything below about `tint` reads the
/// same way for `subject`; `Subjecting` carries the detail.
///
/// ### Where the `null` actually comes from
///
/// Worth being exact, because the usual telling of this is wrong and the wrong version sends people
/// looking in the wrong place. Swift's *synthesised* `Encodable` emits `encodeIfPresent` for an
/// `Optional` stored property, so a plain `struct { var tint: FolderTint? }` **omits** the key. It
/// is not the hazard. Measured, not assumed — `FolderEditingTests` pins it, because it is also the
/// reason `FolderCreation` below may hold a plain optional.
///
/// The two shapes that do write a null are both a line of code away:
///
///  * `container.encode(tint, forKey: .tint)` — `encode` where `encodeIfPresent` was meant.
///    `Optional` is itself `Encodable` and its conformance calls `encodeNil`. One character, no
///    warning, and it is the natural thing to type inside a hand-written encoder like this one.
///  * `JSONEncoder().encode(["name": name, "tint": tint])` — a dictionary literal, which types as
///    `[String: String?]` and nulls every absent value. **This client used to send folder names
///    exactly that way**, so "add the colour to that line" is a one-line change that would have
///    shipped the bug.
///
/// Either would make **every rename reset the colour**, silently, with nothing on screen to say
/// that the folder the user made rose is sage again. And a rename is the common case: an edit sheet
/// holds a name, a colour **and a subject**, all three bound to controls, and the natural ending is
/// to send what it is holding — which for a folder nobody has recoloured or assigned is a `nil`
/// that means "automatic" and "no subject chosen" to the sheet, and "throw the colour away" and
/// "forget what is taught here" on the wire.
///
/// So tinting is an enum with three cases rather than an optional with two, `encode(to:)` is
/// written by hand, and `FolderEditingTests` asserts **on the bytes** that a rename carries no
/// `tint` key at all — not that it decodes to something reasonable, which it would either way —
/// with both wrong encoders put through the identical assertion to prove it can fail.
///
/// `name` has no such problem, for the reason the server gives: there is no "no name", so absent is
/// the only way to leave it alone and an explicit null is simply invalid. It is still encoded by
/// hand below, because `encodeIfPresent` versus `encode` on an optional is the one-character
/// difference that would send `"name": null` and turn a pure recolour into a 400.
public struct FolderUpdate: Equatable, Sendable, Encodable {

    /// What should happen to the folder's colour — including the option of saying nothing.
    ///
    /// Three cases, and the third is the one an optional cannot hold. `unchanged` and `derived`
    /// both look like "there is no colour here" to a `FolderTint?`, and they are opposite
    /// instructions: one preserves a choice, the other throws it away.
    public enum Tinting: Equatable, Hashable, Sendable {
        /// Leave the colour alone. **No `tint` key is written.** What a rename sends.
        case unchanged
        /// `tint: null` — forget the chosen colour and go back to deriving it from the id. This is
        /// what the picker's "Automatic" row means, and it is a real edit rather than an empty one.
        case derived
        /// `tint: "sage"` — wear this colour. Never `.none`; see `CaptureEditError.unassignableTint`.
        case tint(FolderTint)
    }

    /// What should happen to the folder's subject — including the option of saying nothing.
    ///
    /// Three cases for the same reason `Tinting` has three: `unchanged` and `cleared` both look
    /// like "there is no subject here" to a `FolderSubject?`, and they are opposite instructions.
    /// A rename that sent `subject: null` would silently return a chemistry folder to generic
    /// notes, and nothing on screen would say so until the next lecture came back shaped wrong.
    public enum Subjecting: Equatable, Hashable, Sendable {
        /// Leave it alone. **No `subject` key is written.** What a rename sends.
        case unchanged
        /// `subject: null` — no subject, so the general note template. A real edit.
        case cleared
        /// `subject: "science"` — this is what is taught here.
        case subject(FolderSubject)

        /// What a picker's answer means as a request, given the subject the folder **already
        /// stores**. Equal means say nothing; nil means clear; anything else is a new subject.
        ///
        /// Compared against the stored value so that opening the edit sheet and pressing Save
        /// without touching the picker writes no `subject` key. There is no derived subject to
        /// confuse this the way `displayTint` can confuse a colour. Lives here and not in the iOS
        /// target so `swift test` can reach it; `FolderEditIntent.subjecting(was:)` forwards.
        public static func choosing(_ picked: FolderSubject?, was stored: FolderSubject?) -> Subjecting {
            guard picked != stored else { return .unchanged }
            guard let picked else { return .cleared }
            return .subject(picked)
        }
    }

    /// The new name, already trimmed, or nil to leave it alone. Never blank — see `rename(to:)`.
    public let name: String?
    public let tinting: Tinting
    public let subjecting: Subjecting

    public init(name: String? = nil, tinting: Tinting = .unchanged, subjecting: Subjecting = .unchanged) {
        self.name = name
        self.tinting = tinting
        self.subjecting = subjecting
    }

    /// A rename, and nothing else — **the request the absent/null distinction exists for.**
    ///
    /// Trimmed before sending, matching what the server stores, for the same reason a capture's
    /// title is: `" Physics "` and `"Physics"` must not become two differently-sorting rows for one
    /// folder. Throws on a whitespace-only name rather than sending it, because a folder whose name
    /// renders as blank is unpickable in the move sheet and indistinguishable from a rendering bug.
    public static func rename(to name: String) throws -> FolderUpdate {
        FolderUpdate(name: try validated(name), tinting: .unchanged)
    }

    /// A colour, and nothing else. The mirror of `rename(to:)`: it never sets `name`, so
    /// recolouring a folder cannot rewrite what it is called.
    ///
    /// Throws on `.unchanged` rather than returning an update that says nothing. The server answers
    /// such a body `400`; refusing here says the specific thing without the trip and — more
    /// usefully — turns "the sheet was dismissed without a choice" into a compile-time obligation
    /// rather than an empty `PATCH`.
    public static func recolour(_ tinting: Tinting) throws -> FolderUpdate {
        guard tinting != .unchanged else { throw CaptureEditError.nothingToChange }
        try refuseUnassignable(tinting)
        return FolderUpdate(name: nil, tinting: tinting)
    }

    /// What the edit sheet's Save means, as one decision: nil when nothing changed (not an error,
    /// and not a request — the server answers an empty patch `400`).
    ///
    /// Every arm goes through a validating factory or the same checks, and none can write a key
    /// for something the user did not touch: a rename-only save writes only `name`; a save that
    /// changed only the subject or colour writes no `name`.
    public static func forEdit(
        name: String,
        renamed: Bool,
        tinting: Tinting,
        subjecting: Subjecting
    ) throws -> FolderUpdate? {
        switch (renamed, tinting, subjecting) {
        case (true, .unchanged, .unchanged):
            return try rename(to: name)
        case (true, _, _):
            return try edit(name: name, tinting: tinting, subjecting: subjecting)
        case (false, .unchanged, .unchanged):
            return nil
        case (false, _, _):
            try refuseUnassignable(tinting)
            return FolderUpdate(name: nil, tinting: tinting, subjecting: subjecting)
        }
    }

    /// Both at once, which is what the edit sheet's Save actually means.
    ///
    /// One request rather than two, for the reason the backend gives on `updateFolder`: two
    /// requests invent a state where the rename landed and the recolour did not. `tinting` may be
    /// `.unchanged` here — a user who edited only the name is the common case — and that is exactly
    /// when no `tint` key is written.
    ///
    /// `subjecting` defaults to `.unchanged` so a caller that knows nothing about subjects writes no
    /// `subject` key, rather than one that would reset it.
    public static func edit(
        name: String,
        tinting: Tinting,
        subjecting: Subjecting = .unchanged
    ) throws -> FolderUpdate {
        try refuseUnassignable(tinting)
        return FolderUpdate(name: try validated(name), tinting: tinting, subjecting: subjecting)
    }

    /// False when the body would say nothing at all, which the server answers `400` to.
    ///
    /// Note that `.derived` counts as something. "Go back to the automatic colour" is an edit, and
    /// treating it as an empty body would leave a user no way to undo a colour they had picked.
    public var changesSomething: Bool {
        name != nil || tinting != .unchanged || subjecting != .unchanged
    }

    private static func validated(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CaptureEditError.blankFolderName }
        return trimmed
    }

    /// `FolderTint.none` is the unfiled neutral, not a colour a folder may wear.
    ///
    /// Refused at every factory *and* in `encode(to:)` below. Twice, because `Tinting.tint(_:)` is
    /// a public case and nothing stops a call site constructing one directly — and a value that
    /// can be constructed but not encoded is a failure the compiler cannot catch, so the encoder
    /// has to be the backstop rather than the only check.
    private static func refuseUnassignable(_ tinting: Tinting) throws {
        if case .tint(.none) = tinting { throw CaptureEditError.unassignableTint }
    }

    // MARK: - Coding

    private enum CodingKeys: String, CodingKey {
        case name, tint, subject
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        // `if let` + `encode`, never `encodeIfPresent` on an optional the compiler chose for us.
        // The behaviour is identical today; writing it out is what stops a later refactor from
        // reaching for the synthesised conformance and reintroducing `null`s.
        if let name {
            try container.encode(name, forKey: .name)
        }

        switch tinting {
        case .unchanged:
            // Nothing. Not `encodeNil` — this is the whole distinction, and the one line in this
            // file that a plausible "tidy-up" would delete.
            break
        case .derived:
            try container.encodeNil(forKey: .tint)
        case .tint(.none):
            // Unreachable through the factories. Here anyway: see `refuseUnassignable`.
            throw CaptureEditError.unassignableTint
        case .tint(let tint):
            try container.encode(tint.rawValue, forKey: .tint)
        }

        switch subjecting {
        case .unchanged:
            // Nothing. The distinction this type exists for; see `Tinting.unchanged` above.
            break
        case .cleared:
            try container.encodeNil(forKey: .subject)
        case .subject(let subject):
            try container.encode(subject.rawValue, forKey: .subject)
        }
    }
}

/// What a `POST /api/folders` body says.
///
/// Separate from `FolderUpdate` because the endpoints genuinely differ: on a create, absent `tint`
/// and `tint: null` **are** the same request — "I did not choose a colour" — since there is no
/// existing colour for absence to preserve. The backend says so explicitly in `parseFolderCreate`.
///
/// So this one may hold a plain optional, and it writes the key only when there is a colour. Sharing
/// `FolderUpdate` here would have been the tidier-looking choice and would have put a three-case
/// enum in front of a two-case decision, which is how the next person comes to believe the two
/// endpoints have the same contract.
public struct FolderCreation: Equatable, Sendable, Encodable {

    public let name: String
    /// The colour the user picked at creation time, or nil to let the phone derive one.
    public let tint: FolderTint?
    /// What is taught here, or nil for none. A plain optional for the same reason `tint` is: on a
    /// create there is no stored subject for absence to preserve, so absent and null are one
    /// request. Deliberately not a `Subjecting`.
    public let subject: FolderSubject?

    /// Throws on a blank name or on `FolderTint.none`, the same two refusals as `FolderUpdate`.
    public init(name: String, tint: FolderTint? = nil, subject: FolderSubject? = nil) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CaptureEditError.blankFolderName }
        guard tint != FolderTint.none else { throw CaptureEditError.unassignableTint }
        self.name = trimmed
        self.tint = tint
        self.subject = subject
    }

    private enum CodingKeys: String, CodingKey {
        case name, tint, subject
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        // Omitted rather than nulled when there is no choice. Both are accepted here — see above —
        // and the absent form is what every build before colours sent, so a server that predates
        // this field sees exactly the body it has always seen.
        if let tint {
            try container.encode(tint.rawValue, forKey: .tint)
        }
        // Omitted when nil, like `tint`: the body is exactly what an older build sent.
        if let subject {
            try container.encode(subject.rawValue, forKey: .subject)
        }
    }
}
