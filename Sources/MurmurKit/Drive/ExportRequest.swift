import Foundation

/// The body of `POST /api/exports`: export everything, or one lecture.
///
/// Built through `bulk(...)` and `single(...)` rather than a memberwise initialiser, because the
/// two bodies carry different fields and a struct with every field optional would let a caller
/// send `unmapped` on a single export or forget `captureId`. The encoder writes only the fields
/// that belong to the kind, and omits an absent `destination` rather than sending null: the
/// server reads absent as "the default folder" (or, for a single lecture, its folder's pairing).
public struct ExportRequest: Encodable, Equatable, Sendable {

    public enum BulkMode: String, Encodable, Equatable, Sendable {
        /// "Match my folders".
        case mirror
        /// "Choose a folder for each".
        case map
    }

    /// Where an unpaired Murmur folder's lectures go in map mode.
    public enum Unmapped: String, Encodable, Equatable, Sendable {
        /// Into the destination (the default folder unless one was chosen).
        case `default`
        /// A new Drive folder named after the Murmur folder, saved as its pairing.
        case create
        /// Not exported; its lectures are listed as skipped.
        case skip
    }

    public enum Kind: Equatable, Sendable {
        case bulk(mode: BulkMode, unmapped: Unmapped?)
        case single(captureId: String)
    }

    public let kind: Kind
    /// A `drive_folders.id`, or nil for the server's default.
    public let destination: String?
    /// Off by default (the user's decision on the spec's item 5).
    public let includeTranscript: Bool
    /// IANA identifier. Sets the date in each Doc's name, so a lecture at 23:30 is named for the
    /// day it happened where the person is, not in UTC.
    public let timeZone: String

    public static func bulk(
        mode: BulkMode,
        destination: String? = nil,
        unmapped: Unmapped? = nil,
        includeTranscript: Bool = false,
        timeZone: String = TimeZone.current.identifier
    ) -> ExportRequest {
        ExportRequest(
            kind: .bulk(mode: mode, unmapped: unmapped), destination: destination,
            includeTranscript: includeTranscript, timeZone: timeZone
        )
    }

    public static func single(
        captureId: String,
        destination: String? = nil,
        includeTranscript: Bool = false,
        timeZone: String = TimeZone.current.identifier
    ) -> ExportRequest {
        ExportRequest(
            kind: .single(captureId: captureId), destination: destination,
            includeTranscript: includeTranscript, timeZone: timeZone
        )
    }

    private enum CodingKeys: String, CodingKey {
        case kind, mode, unmapped, captureId, destination, includeTranscript, timeZone
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch kind {
        case let .bulk(mode, unmapped):
            try c.encode("bulk", forKey: .kind)
            try c.encode(mode, forKey: .mode)
            // Meaningless in mirror mode, where every folder gets its own Drive folder.
            if mode == .map { try c.encodeIfPresent(unmapped, forKey: .unmapped) }
        case let .single(captureId):
            try c.encode("single", forKey: .kind)
            try c.encode(captureId, forKey: .captureId)
        }
        try c.encodeIfPresent(destination, forKey: .destination)
        try c.encode(includeTranscript, forKey: .includeTranscript)
        try c.encode(timeZone, forKey: .timeZone)
    }
}

/// What a Picker trip is for, sent as `target` to `POST /api/google/picker/start`.
public enum PickTarget: Encodable, Equatable, Sendable {
    /// The picked folder becomes the default.
    case defaultFolder
    /// The picked folder becomes this Murmur folder's pairing.
    case mapping(folderId: String)
    /// The picks are only recorded: a mirror root or a single lecture's override.
    case destination

    private enum CodingKeys: String, CodingKey { case kind, folderId }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .defaultFolder:
            try c.encode("default", forKey: .kind)
        case let .mapping(folderId):
            try c.encode("mapping", forKey: .kind)
            try c.encode(folderId, forKey: .folderId)
        case .destination:
            try c.encode("destination", forKey: .kind)
        }
    }
}
